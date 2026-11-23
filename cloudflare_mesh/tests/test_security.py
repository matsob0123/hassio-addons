import re, yaml
from helpers import ADDON, TOKEN, lib

AA = (ADDON / "apparmor.txt").read_text()
CFG = yaml.safe_load((ADDON / "config.yaml").read_text())


def test_redact_known_token_and_long_strings():
    r = lib(f'set_token "{TOKEN}"; echo "x {TOKEN} y" | redact; echo "{TOKEN[:40]}zzzz" | redact')
    assert TOKEN not in r.stdout and TOKEN[:40] not in r.stdout
    assert r.stdout.count("[REDACTED]") == 2


def test_redact_special_characters_in_token():
    tok = "ab+cd/ef=gh.ij|kl&mn[o]p*q$r^s"
    r = lib(f"set_token '{tok}'; echo 'leak {tok} end' | redact")
    assert tok not in r.stdout and "[REDACTED]" in r.stdout


def test_log_never_prints_token():
    r = lib(f'set_token "{TOKEN}"; LOG_LEVEL=debug; log info "token is {TOKEN}"')
    assert TOKEN not in r.stdout


def test_apparmor_enabled_and_custom():
    assert CFG["apparmor"] is True


def test_apparmor_structure():
    assert re.search(r"^profile cloudflare_mesh flags=\(attach_disconnected,mediate_deleted\) \{", AA, re.M)
    assert AA.count("{") == AA.count("}")
    assert AA.strip().endswith("}")
    assert "#include <abstractions/base>" in AA
    for line in AA.splitlines():
        s = line.split("#")[0].strip()
        if s and not s.startswith(("profile", "}", "include")):
            assert s.endswith(","), line


def test_apparmor_least_privilege():
    caps = set(re.findall(r"^\s*capability (\w+),", AA, re.M))
    assert {"net_admin", "net_raw"} <= caps
    assert not caps & {"sys_admin", "sys_module", "sys_ptrace", "sys_rawio", "mknod", "sys_boot"}
    active = [l.split("#")[0].strip() for l in AA.splitlines()]
    assert "file," not in active
    for blanket in ("/** rw,", "/** rwix,", "/** rwmix,", "/etc/** rw,", "/proc/** rw,", "/sys/** rw,"):
        assert blanket not in active
    assert "/dev/net/tun rw," in active and "deny mount," in active


def test_no_secrets_in_repo():
    for p in ADDON.parent.rglob("*"):
        if p.is_file() and p.suffix in {".sh", ".yaml", ".md", ".txt", ".py", ""} and "tests" not in p.parts:
            txt = p.read_text(errors="ignore")
            assert not re.search(r"eyJ[A-Za-z0-9_-]{20,}", txt), p
            assert not re.search(r"MESH_NODE_TOKEN\s*[:=]\s*[\"']?[A-Za-z0-9_-]{30,}", txt), p
