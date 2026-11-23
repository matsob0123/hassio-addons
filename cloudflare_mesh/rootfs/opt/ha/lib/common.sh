#!/opt/ha/bin/sh
# shellcheck shell=sh
# Shared helpers: logging with secret redaction, options access, CIDR maths,
# status file. Sourced by run.sh and mesh-diag. Never prints the node token.

DATA_DIR="${DATA_DIR:-/data}"
OPTIONS_FILE="${OPTIONS_FILE:-$DATA_DIR/options.json}"
STATUS_FILE="${STATUS_FILE:-$DATA_DIR/status.json}"
LOG_LEVEL="${LOG_LEVEL:-info}"
# shellcheck disable=SC2034  # read by run.sh
MESH_TOKEN=""
REDACT_ESC=""

lvl_num() {
  case "$1" in error) echo 0 ;; warn) echo 1 ;; info) echo 2 ;; debug) echo 3 ;; *) echo 2 ;; esac
}

# Remember the token ONLY so it can be scrubbed from any output.
set_token() {
  # shellcheck disable=SC2034  # read by run.sh
  MESH_TOKEN="$1"
  REDACT_ESC=$(printf '%s' "$1" | sed 's/[][\\.*^$/|&]/\\&/g')
}

# Filter: removes the known token and any long opaque string.
redact() {
  if [ -n "$REDACT_ESC" ]; then
    sed -e "s|$REDACT_ESC|[REDACTED]|g" | sed -E 's/[A-Za-z0-9_+=.-]{40,}/[REDACTED]/g'
  else
    sed -E 's/[A-Za-z0-9_+=.-]{40,}/[REDACTED]/g'
  fi
}

# log LEVEL message...
log() {
  _lvl="$1"
  shift
  [ "$(lvl_num "$_lvl")" -le "$(lvl_num "$LOG_LEVEL")" ] || return 0
  printf '[%s] %s: %s\n' "$(date -u +%H:%M:%S)" "$_lvl" "$*" | redact
}

# opt KEY -> option value ("" if unset); boolean false is kept as "false".
opt() {
  [ -f "$OPTIONS_FILE" ] || return 0
  jq -r --arg k "$1" 'if .[$k] == null then "" else (.[$k] | tostring) end' "$OPTIONS_FILE" 2>/dev/null
}

is_uint() { case "$1" in '' | *[!0-9]*) return 1 ;; *) return 0 ;; esac; }

# in_cidr IP CIDR -> exit 0 when the IPv4 address lies inside the CIDR
in_cidr() {
  awk -v ip="$1" -v cidr="$2" 'BEGIN {
    split(cidr, c, "/"); p = c[2] + 0
    split(c[1], a, "."); split(ip, b, ".")
    n = (((a[1]*256+a[2])*256+a[3])*256+a[4])
    m = (((b[1]*256+b[2])*256+b[3])*256+b[4])
    d = 2 ^ (32 - p)
    exit (int(n / d) == int(m / d)) ? 0 : 1 }'
}

valid_cidr() {
  echo "$1" | awk -F'[./]' 'NF==5 && $1<=255 && $2<=255 && $3<=255 && $4<=255 && $5<=32 && $5>=1 { ok=1 } END { exit ok ? 0 : 1 }'
}

# find_mesh_ip CIDR -> first local IPv4 address inside CIDR (or nothing)
find_mesh_ip() {
  command -v ip >/dev/null 2>&1 || return 0
  ip -4 -o addr show 2>/dev/null | awk '{ sub(/\/.*/, "", $4); print $4 }' | while read -r a; do
    if in_cidr "$a" "$1"; then
      echo "$a"
      break
    fi
  done
}

# write_status: uses globals STATE DETAIL MESH_IP LAST_OK LAST_ERR START_TS
write_status() {
  _now=$(date -u +%s)
  jq -n --arg state "${STATE:-starting}" --arg detail "${DETAIL:-}" \
    --arg mesh_ip "${MESH_IP:-}" --arg last_ok "${LAST_OK:-}" \
    --arg last_err "${LAST_ERR:-}" --argjson up "$((_now - ${START_TS:-$_now}))" \
    --arg ts "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
    '{state:$state, detail:$detail, mesh_ip:$mesh_ip, last_successful_connection:$last_ok,
      last_error:$last_err, uptime_seconds:$up, updated:$ts}' 2>/dev/null |
    redact >"$STATUS_FILE.tmp" && mv "$STATUS_FILE.tmp" "$STATUS_FILE"
}

# set_state STATE [DETAIL]
set_state() {
  STATE="$1"
  DETAIL="${2:-}"
  [ "$STATE" = connected ] && LAST_OK=$(date -u +%Y-%m-%dT%H:%M:%SZ)
  case "$STATE" in auth_error | network_error | config_error | disconnected) LAST_ERR="$STATE: $DETAIL" ;; esac
  write_status
  log info "state=$STATE${DETAIL:+ ($DETAIL)}"
}
