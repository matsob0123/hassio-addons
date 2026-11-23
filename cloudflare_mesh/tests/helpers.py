"""Shared helpers for the add-on tests (static + stubbed runtime)."""
import json, os, shutil, stat, subprocess, textwrap
from pathlib import Path

ADDON = Path(__file__).resolve().parent.parent
LIB = ADDON / "rootfs/opt/ha/lib"
RUN = ADDON / "rootfs/opt/ha/run.sh"
DIAG = ADDON / "rootfs/opt/ha/bin/mesh-diag"
TOKEN = "UNITTESTTOKEN" + "a1B2c3D4e5F6g7H8i9J0" * 3  # fake, 73 chars


def jq_path():
    p = shutil.which("jq") or "/tmp/jq"
    return p


def sh(script, env=None, timeout=20):
    e = dict(os.environ, **(env or {}))
    return subprocess.run(["sh", "-c", script], capture_output=True, text=True, env=e, timeout=timeout)


def lib(snippet, env=None):
    """Run a snippet with common.sh sourced."""
    return sh(f'HA_LIB="{LIB}"; . "{LIB}/common.sh"; {snippet}', env)


WARP_SVC = """#!/bin/sh
echo "warp-svc started"
trap 'echo svc-terminated >> "$STUB/events"; exit 0' TERM
echo $$ > "$STUB/svc.pid"
while :; do sleep 0.2; done
"""
WARP_SVC_DIES = "#!/bin/sh\necho boom >&2\nexit 1\n"
WARP_CLI = """#!/bin/sh
# stub of warp-cli; records calls WITHOUT the token argument
case "$*" in
  *"connector new"*) echo "connector new" >> "$STUB/events"
     if [ -f "$STUB/reject" ]; then echo "Error: invalid token $4" >&2; exit 1; fi
     echo "Success $4"; touch "$STUB/registered"; exit 0;;
  *connect*) echo connect >> "$STUB/events"; touch "$STUB/connected"; exit 0;;
  *status*) if [ -f "$STUB/connected" ]; then echo "Status update: Connected"; else echo "Status update: Disconnected. Reason: Manual Disconnection"; fi; exit 0;;
esac
exit 0
"""
IP = """#!/bin/sh
case "$*" in
  "-4 -o addr show") echo "2: eth0    inet 192.168.1.5/24 brd 192.168.1.255 scope global eth0"
     [ -f "$STUB/connected" ] && echo "3: CloudflareWARP    inet 100.96.0.7/32 scope global CloudflareWARP";;
  "-o route show default") echo "default via 192.168.1.1 dev eth0 metric 100";;
  "-4 route show") echo "default via 192.168.1.1 dev eth0"; [ -f "$STUB/hijack" ] && [ -f "$STUB/connected" ] && echo "0.0.0.0/1 dev CloudflareWARP scope link";;
esac
exit 0
"""


def make_env(tmp, options, svc=WARP_SVC):
    stub = tmp / "stub"; bindir = tmp / "bin"; data = tmp / "data"
    for d in (stub, bindir, data):
        d.mkdir(exist_ok=True)
    for name, body in (("warp-svc", svc), ("warp-cli", WARP_CLI), ("ip", IP)):
        f = bindir / name; f.write_text(body); f.chmod(f.stat().st_mode | stat.S_IEXEC)
    shutil.copy(jq_path(), bindir / "jq"); (bindir / "jq").chmod(0o755)
    (data / "options.json").write_text(json.dumps(options))
    env = dict(os.environ, PATH=f"{bindir}:{os.environ['PATH']}", STUB=str(stub), DATA_DIR=str(data),
               HA_LIB=str(LIB), TUN_DEV="/dev/null", WARP_STATE_DIR=str(tmp / "varlib/cloudflare-warp"),
               SVC_LOG=str(tmp / "svc.log"), POLL="1")
    return env, stub, data


def base_options(**over):
    o = dict(enabled=True, mesh_node_token=TOKEN, reset_registration_generation=0, log_level="debug",
             startup_timeout=10, health_check_interval=1, retry_initial_delay=1, retry_max_delay=2,
             max_restarts=2, protect_default_route=True, expected_mesh_cidr="100.96.0.0/12",
             diagnostics_on_start=False)
    o.update(over)
    return o


def run_script(env, timeout=30):
    return subprocess.run(["sh", str(RUN)], capture_output=True, text=True, env=env, timeout=timeout)
