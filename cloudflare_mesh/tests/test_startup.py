import json, os, signal, subprocess, time
import pytest
from helpers import *


def status(data):
    return json.loads((data / "status.json").read_text())


def test_missing_token_is_config_error(tmp_path):
    env, stub, data = make_env(tmp_path, base_options(mesh_node_token=""))
    r = run_script(env)
    assert r.returncode == 1 and status(data)["state"] == "config_error"
    assert "mesh_node_token is empty" in r.stdout


def test_disabled_exits_cleanly(tmp_path):
    env, stub, data = make_env(tmp_path, base_options(enabled=False))
    r = run_script(env)
    assert r.returncode == 0 and status(data)["state"] == "disabled"
    assert not (stub / "events").exists()


def test_missing_tun(tmp_path):
    env, stub, data = make_env(tmp_path, base_options())
    env["TUN_DEV"] = str(tmp_path / "nope")
    r = run_script(env)
    assert r.returncode == 1 and "TUN" in r.stdout


def test_invalid_option_values(tmp_path):
    env, *_ = make_env(tmp_path, base_options(expected_mesh_cidr="bogus"))
    assert run_script(env).returncode == 1


def test_auth_failure_stops_without_retry_and_hides_token(tmp_path):
    env, stub, data = make_env(tmp_path, base_options())
    (stub / "reject").touch()
    r = run_script(env)
    assert r.returncode == 1 and status(data)["state"] == "auth_error"
    assert TOKEN not in r.stdout + r.stderr + (data / "status.json").read_text()
    assert (stub / "events").read_text().count("connector new") == 1


def start(env):
    return subprocess.Popen(["sh", str(RUN)], env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)


def wait_state(data, want, t=15):
    end = time.time() + t
    while time.time() < end:
        try:
            if status(data)["state"] == want:
                return True
        except Exception:
            pass
        time.sleep(0.2)
    return False


def test_connect_persist_and_graceful_stop(tmp_path):
    env, stub, data = make_env(tmp_path, base_options())
    p = start(env)
    assert wait_state(data, "connected")
    s = status(data)
    assert s["mesh_ip"] == "100.96.0.7" and s["last_successful_connection"]
    assert (data / ".registered").exists()
    assert (tmp_path / "varlib/cloudflare-warp").is_symlink()
    p.send_signal(signal.SIGTERM)
    out, _ = p.communicate(timeout=20)
    assert p.returncode == 0
    assert "svc-terminated" in (stub / "events").read_text()
    assert TOKEN not in out and TOKEN not in (data / "status.json").read_text()
    assert (data / ".identity").stat().st_mode & 0o777 == 0o600


def test_restart_keeps_registration_and_token_change_clears(tmp_path):
    env, stub, data = make_env(tmp_path, base_options())
    for _ in range(2):
        p = start(env); assert wait_state(data, "connected"); p.send_signal(signal.SIGTERM); p.communicate(timeout=20)
        (stub / "connected").unlink(missing_ok=True)
        (data / "status.json").unlink()
    assert (stub / "events").read_text().count("connector new") == 1  # no duplicate registration
    (data / "options.json").write_text(json.dumps(base_options(mesh_node_token=TOKEN + "X")))
    p = start(env); assert wait_state(data, "connected"); p.send_signal(signal.SIGTERM); p.communicate(timeout=20)
    assert (stub / "events").read_text().count("connector new") == 2


def test_reset_generation_reregisters(tmp_path):
    env, stub, data = make_env(tmp_path, base_options())
    p = start(env); assert wait_state(data, "connected"); p.send_signal(signal.SIGTERM); p.communicate(timeout=20)
    (stub / "connected").unlink(); (data / "status.json").unlink()
    (data / "options.json").write_text(json.dumps(base_options(reset_registration_generation=1)))
    p = start(env); assert wait_state(data, "connected"); p.send_signal(signal.SIGTERM); p.communicate(timeout=20)
    assert (stub / "events").read_text().count("connector new") == 2


def test_default_route_hijack_stops_client(tmp_path):
    env, stub, data = make_env(tmp_path, base_options())
    (stub / "hijack").touch()
    r = run_script(env, timeout=40)
    assert r.returncode == 1 and status(data)["state"] == "config_error"
    assert "svc-terminated" in (stub / "events").read_text()


def test_restart_loop_protection(tmp_path):
    env, stub, data = make_env(tmp_path, base_options(max_restarts=2), svc=WARP_SVC_DIES)
    r = run_script(env, timeout=60)
    assert r.returncode == 2 and "restart loop protection" in r.stdout


def test_diag_redacts_and_reports(tmp_path):
    env, stub, data = make_env(tmp_path, base_options())
    (stub / "connected").touch()
    (data / "status.json").write_text(json.dumps({"state": "connected", "detail": TOKEN}))
    r = subprocess.run(["sh", str(DIAG)], env=env, capture_output=True, text=True, timeout=30)
    assert "Mesh IP" in r.stdout and "100.96.0.7" in r.stdout and "Connected" in r.stdout
    assert TOKEN not in r.stdout
