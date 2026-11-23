#!/opt/ha/bin/sh
# shellcheck shell=sh
# Cloudflare Mesh Client add-on supervisor.
#
# Uses ONLY commands documented by Cloudflare for the Linux/container client:
#   warp-svc ; warp-cli --accept-tos connector new <token> ; ... connect ; ... status
# Exit codes: 0 clean stop/disabled, 1 configuration/fatal error, 2 gave up.

PATH="$PATH:/opt/ha/bin"
export PATH
HA_LIB="${HA_LIB:-/opt/ha/lib}"
# shellcheck source=/dev/null
. "$HA_LIB/common.sh"

TUN_DEV="${TUN_DEV:-/dev/net/tun}"
WARP_STATE_DIR="${WARP_STATE_DIR:-/var/lib/cloudflare-warp}"
PERSIST_DIR="${PERSIST_DIR:-$DATA_DIR/warp}"
SVC_LOG="${SVC_LOG:-/tmp/warp-svc.log}"
POLL="${POLL:-2}"

SHUTDOWN=0
SVC_PID=""
TAIL_PID=""
SLEEP_PID=""
# Globals below are consumed by common.sh (write_status), hence SC2034.
# shellcheck disable=SC2034
START_TS=$(date -u +%s)
# shellcheck disable=SC2034
STATE=starting
# shellcheck disable=SC2034
DETAIL=""
MESH_IP=""
# shellcheck disable=SC2034
LAST_OK=""
# shellcheck disable=SC2034
LAST_ERR=""
BASE_DEVS=""

wcli() { warp-cli --accept-tos "$@"; }

# shellcheck disable=SC2329  # invoked via trap
on_term() {
  SHUTDOWN=1
  [ -n "$SLEEP_PID" ] && kill "$SLEEP_PID" 2>/dev/null
}
trap on_term TERM INT HUP

# Interruptible sleep so SIGTERM is handled immediately.
isleep() {
  sleep "$1" &
  SLEEP_PID=$!
  wait "$SLEEP_PID" 2>/dev/null
  SLEEP_PID=""
}

fatal_config() {
  log error "$1"
  set_state config_error "$1"
  exit 1
}

# ---------------------------------------------------------------- options
load_options() {
  [ -f "$OPTIONS_FILE" ] || fatal_config "options file missing: $OPTIONS_FILE"
  LOG_LEVEL=$(opt log_level)
  [ -n "$LOG_LEVEL" ] || LOG_LEVEL=info
  ENABLED=$(opt enabled)
  STARTUP_TIMEOUT=$(opt startup_timeout)
  HEALTH_INTERVAL=$(opt health_check_interval)
  RETRY_INITIAL=$(opt retry_initial_delay)
  RETRY_MAX=$(opt retry_max_delay)
  MAX_RESTARTS=$(opt max_restarts)
  PROTECT_ROUTE=$(opt protect_default_route)
  MESH_CIDR=$(opt expected_mesh_cidr)
  DIAG_ON_START=$(opt diagnostics_on_start)
  RESET_GEN=$(opt reset_registration_generation)
  for v in "$STARTUP_TIMEOUT" "$HEALTH_INTERVAL" "$RETRY_INITIAL" "$RETRY_MAX" "$MAX_RESTARTS" "$RESET_GEN"; do
    is_uint "$v" || fatal_config "numeric option is missing or invalid"
  done
  valid_cidr "$MESH_CIDR" || fatal_config "expected_mesh_cidr is not a valid IPv4 CIDR"
  [ "$RETRY_MAX" -ge "$RETRY_INITIAL" ] || fatal_config "retry_max_delay must be >= retry_initial_delay"
  token=$(opt mesh_node_token)
  [ -n "$token" ] && set_token "$token"
  unset token
}

# ------------------------------------------------------------- preflight
preflight() {
  if [ "$ENABLED" != true ]; then
    set_state disabled "enabled=false"
    log info "Mesh is disabled in the configuration; nothing to do."
    exit 0
  fi
  [ -n "$MESH_TOKEN" ] || fatal_config "mesh_node_token is empty. Create a Mesh node in the Cloudflare dashboard and paste its token."
  [ -c "$TUN_DEV" ] || fatal_config "$TUN_DEV is missing. The host kernel must provide the TUN device (HAOS does by default)."
  command -v warp-svc >/dev/null 2>&1 || fatal_config "warp-svc not found: the base image is not the official cloudflare/mesh image."
  command -v warp-cli >/dev/null 2>&1 || fatal_config "warp-cli not found: the base image is not the official cloudflare/mesh image."
  setup_persistence
  check_token_and_reset
  if command -v ip >/dev/null 2>&1; then
    BASE_DEVS=$(ip -o route show default 2>/dev/null | awk '{ for (i=1;i<NF;i++) if ($i=="dev") print $(i+1) }' | sort -u | tr '\n' ' ')
    for a in $(ip -4 -o addr show 2>/dev/null | awk '{ sub(/\/.*/, "", $4); print $4 }'); do
      if in_cidr "$a" "$MESH_CIDR"; then
        log warn "Local address $a already lies in $MESH_CIDR: possible overlap with the Mesh range."
      fi
    done
  else
    log warn "'ip' not available: route protection and IP detection are disabled."
  fi
}

# Registration state lives in /data/warp (survives restarts, updates, backups);
# the client's fixed state path is a symlink to it.
setup_persistence() {
  mkdir -p "$PERSIST_DIR" || fatal_config "cannot create $PERSIST_DIR"
  if [ ! -L "$WARP_STATE_DIR" ]; then
    if [ -d "$WARP_STATE_DIR" ] && [ -z "$(ls -A "$PERSIST_DIR" 2>/dev/null)" ]; then
      cp -a "$WARP_STATE_DIR/." "$PERSIST_DIR/" 2>/dev/null
    fi
    rm -rf "$WARP_STATE_DIR"
    mkdir -p "$(dirname "$WARP_STATE_DIR")"
    ln -s "$PERSIST_DIR" "$WARP_STATE_DIR" || fatal_config "cannot link $WARP_STATE_DIR"
  fi
}

# Existing registration state takes precedence over a new token (Cloudflare docs),
# so a changed token or a bumped reset generation wipes the local state first.
check_token_and_reset() {
  want="$(printf '%s' "$MESH_TOKEN" | sha256sum | awk '{print $1}')-$RESET_GEN"
  have=$(cat "$DATA_DIR/.identity" 2>/dev/null)
  if [ -n "$have" ] && [ "$have" != "$want" ]; then
    log warn "Token or reset generation changed: clearing local registration state."
    rm -rf "${PERSIST_DIR:?}"/* "${PERSIST_DIR:?}"/.[!.]* 2>/dev/null
    rm -f "$DATA_DIR/.registered"
  fi
  printf '%s' "$want" >"$DATA_DIR/.identity"
  chmod 600 "$DATA_DIR/.identity"
}

# ------------------------------------------------------------ svc control
start_svc() {
  : >"$SVC_LOG"
  warp-svc >>"$SVC_LOG" 2>&1 &
  SVC_PID=$!
  tail -n 0 -F "$SVC_LOG" 2>/dev/null | while read -r l; do
    [ "$(lvl_num debug)" -le "$(lvl_num "$LOG_LEVEL")" ] && printf 'warp-svc: %s\n' "$l" | redact
  done &
  TAIL_PID=$!
  i=0
  while [ "$i" -lt 30 ] && [ "$SHUTDOWN" -eq 0 ]; do
    kill -0 "$SVC_PID" 2>/dev/null || {
      log error "warp-svc exited during startup: $(tail -n 3 "$SVC_LOG" 2>/dev/null | redact | tr '\n' ' ')"
      return 1
    }
    wcli status >/dev/null 2>&1 && return 0
    isleep 1
    i=$((i + 1))
  done
  log error "warp-svc did not become ready within 30s"
  return 1
}

stop_svc() {
  if [ -n "$SVC_PID" ] && kill -0 "$SVC_PID" 2>/dev/null; then
    kill -TERM "$SVC_PID" 2>/dev/null
    i=0
    while kill -0 "$SVC_PID" 2>/dev/null && [ "$i" -lt 10 ]; do
      sleep 1
      i=$((i + 1))
    done
    kill -KILL "$SVC_PID" 2>/dev/null
  fi
  [ -n "$TAIL_PID" ] && kill "$TAIL_PID" 2>/dev/null
  SVC_PID=""
  TAIL_PID=""
}

# register: 0 ok, 2 authentication problem (do not retry), 1 other failure
register() {
  [ -f "$DATA_DIR/.registered" ] && return 0
  log info "Registering this host as a Mesh node (warp-cli connector new <token>)."
  out=$(wcli connector new "$MESH_TOKEN" 2>&1)
  rc=$?
  safe=$(printf '%s' "$out" | redact)
  if [ "$rc" -eq 0 ] || printf '%s' "$out" | grep -qi 'already'; then
    : >"$DATA_DIR/.registered"
    log info "Registration succeeded."
    return 0
  fi
  log error "Registration failed: $safe"
  case "$(printf '%s' "$out" | tr '[:upper:]' '[:lower:]')" in
    *token* | *unauthor* | *forbidden* | *invalid* | *denied*) return 2 ;;
  esac
  return 1
}

# classify output of `warp-cli status` -> connected|connecting|disconnected|auth_error|network_error
classify() {
  t=$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')
  case "$t" in
    *disconnected* | *connecting*)
      case "$t" in
        *unauthor* | *forbidden* | *"invalid token"* | *"registration missing"* | *"not registered"*) echo auth_error ;;
        *"no network"* | *unreachable* | *"timed out"* | *dns*) echo network_error ;;
        *disconnected*) echo disconnected ;;
        *) echo connecting ;;
      esac
      ;;
    *connected*) echo connected ;;
    *) echo disconnected ;;
  esac
}

# Detect a changed default route / split-default routes (traffic hijack).
route_hijacked() {
  [ "$PROTECT_ROUTE" = true ] || return 1
  command -v ip >/dev/null 2>&1 || return 1
  if ip -4 route show 2>/dev/null | grep -Eq '^(0\.0\.0\.0/1|128\.0\.0\.0/1) '; then return 0; fi
  if ip -6 route show 2>/dev/null | grep -Eq '^(::/1|8000::/1) '; then return 0; fi
  for d in $(ip -o route show default 2>/dev/null | awk '{ for (i=1;i<NF;i++) if ($i=="dev") print $(i+1) }'); do
    case " $BASE_DEVS " in *" $d "*) ;; *) return 0 ;; esac
  done
  return 1
}

run_diag() {
  [ "$DIAG_ON_START" = true ] && [ -x /opt/ha/bin/mesh-diag ] && /opt/ha/bin/mesh-diag 2>&1 | redact
}

# ----------------------------------------------------------- one attempt
# returns: 0 clean shutdown, 1 retryable failure, 2 fatal (auth), 3 route hijack
run_once() {
  set_state starting
  start_svc || {
    stop_svc
    set_state network_error "warp-svc failed to start"
    return 1
  }
  register
  rc=$?
  if [ "$rc" -ne 0 ]; then
    stop_svc
    [ "$rc" -eq 2 ] && {
      set_state auth_error "registration rejected (check token)"
      return 2
    }
    set_state network_error "registration failed"
    return 1
  fi
  wcli connect >/dev/null 2>&1
  set_state connecting
  waited=0
  while [ "$waited" -lt "$STARTUP_TIMEOUT" ] && [ "$SHUTDOWN" -eq 0 ]; do
    out=$(wcli status 2>&1)
    s=$(classify "$out")
    [ "$s" = connected ] && break
    [ "$s" = auth_error ] && {
      stop_svc
      set_state auth_error "$(printf '%s' "$out" | head -n 2 | tr '\n' ' ')"
      return 2
    }
    kill -0 "$SVC_PID" 2>/dev/null || break
    isleep "$POLL"
    waited=$((waited + POLL))
  done
  [ "$SHUTDOWN" -eq 1 ] && return 0
  if [ "$s" != connected ]; then
    set_state "${s:-network_error}" "not connected after ${STARTUP_TIMEOUT}s"
    run_diag
    stop_svc
    return 1
  fi
  MESH_IP=$(find_mesh_ip "$MESH_CIDR")
  set_state connected "mesh_ip=${MESH_IP:-unknown}"
  [ -n "$MESH_IP" ] && log info "Home Assistant should now be reachable at http://$MESH_IP:8123 (from other Mesh participants)."
  run_diag
  monitor
  rc=$?
  stop_svc
  return "$rc"
}

monitor() {
  bad=0
  while [ "$SHUTDOWN" -eq 0 ]; do
    isleep "$HEALTH_INTERVAL"
    [ "$SHUTDOWN" -eq 1 ] && return 0
    kill -0 "$SVC_PID" 2>/dev/null || {
      set_state network_error "warp-svc exited"
      return 1
    }
    if route_hijacked; then
      log error "Default route changed after connecting: the node's device profile routes host traffic through Cloudflare. Fix Split Tunnels in the dashboard."
      set_state config_error "default route hijacked (split tunnel misconfiguration)"
      return 3
    fi
    out=$(wcli status 2>&1)
    s=$(classify "$out")
    if [ "$s" = connected ]; then
      [ "$bad" -gt 0 ] && log info "Connection recovered."
      bad=0
      MESH_IP=$(find_mesh_ip "$MESH_CIDR")
      [ "$STATE" = connected ] || set_state connected "mesh_ip=${MESH_IP:-unknown}"
      write_status
      continue
    fi
    bad=$((bad + 1))
    [ "$STATE" = "$s" ] || set_state "$s" "$(printf '%s' "$out" | head -n 1)"
    [ "$s" = auth_error ] && [ "$bad" -ge 3 ] && return 2
    [ "$bad" -eq 3 ] && {
      log warn "Still $s: asking the client to reconnect (no restart)."
      wcli connect >/dev/null 2>&1
    }
    if [ $((bad * HEALTH_INTERVAL)) -ge "$STARTUP_TIMEOUT" ]; then
      log warn "Not recovered within ${STARTUP_TIMEOUT}s: restarting warp-svc."
      return 1
    fi
  done
  return 0
}

# ------------------------------------------------------------------ main
log info "Cloudflare Mesh Client add-on starting."
load_options
write_status
preflight
attempt=0
delay=$RETRY_INITIAL
while [ "$SHUTDOWN" -eq 0 ]; do
  t0=$(date -u +%s)
  run_once
  rc=$?
  [ "$SHUTDOWN" -eq 1 ] && break
  case "$rc" in
    0) break ;;
    2) log error "Authentication problem: not retrying. Check/replace the node token, then restart the add-on."; exit 1 ;;
    3) exit 1 ;;
  esac
  # A run that stayed up for 5 minutes resets the backoff.
  [ $(($(date -u +%s) - t0)) -ge 300 ] && {
    attempt=0
    delay=$RETRY_INITIAL
  }
  attempt=$((attempt + 1))
  if [ "$MAX_RESTARTS" -gt 0 ] && [ "$attempt" -gt "$MAX_RESTARTS" ]; then
    log error "Giving up after $MAX_RESTARTS consecutive failures (restart loop protection)."
    set_state network_error "gave up after $MAX_RESTARTS failures"
    exit 2
  fi
  log warn "Attempt $attempt failed; retrying in ${delay}s."
  isleep "$delay"
  delay=$((delay * 2))
  [ "$delay" -gt "$RETRY_MAX" ] && delay=$RETRY_MAX
done

log info "Shutting down gracefully."
stop_svc
set_state disabled "stopped"
exit 0
