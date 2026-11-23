import re, yaml
from helpers import ADDON, lib

CFG = yaml.safe_load((ADDON / "config.yaml").read_text())
SCRIPTS = "".join(p.read_text() for p in (ADDON / "rootfs/opt/ha").rglob("*") if p.is_file())


def test_host_network_tun_caps():
    assert CFG["host_network"] is True
    assert CFG["devices"] == ["/dev/net/tun"]
    assert sorted(CFG["privileged"]) == ["NET_ADMIN", "NET_RAW"]
    assert not CFG.get("full_access") and "ports" not in CFG


def test_no_lan_subnet_advertised_by_default():
    assert not re.search(r"192\.168\.|10\.\d+\.\d+\.\d+/|172\.(1[6-9]|2\d|3[01])\.", yaml.dump(CFG["options"]))


def test_scripts_never_touch_host_network_state():
    for bad in ("sysctl -w", "ip route add", "ip route del", "ip addr add", "iptables", "nft ", "ip rule",
                "ip link set", "echo 1 >", "resolvconf"):
        assert bad not in SCRIPTS, bad


def test_in_cidr():
    assert lib("in_cidr 100.96.0.7 100.96.0.0/12").returncode == 0
    assert lib("in_cidr 100.111.255.255 100.96.0.0/12").returncode == 0
    assert lib("in_cidr 100.112.0.1 100.96.0.0/12").returncode == 1
    assert lib("in_cidr 192.168.1.5 100.96.0.0/12").returncode == 1


def test_valid_cidr():
    assert lib("valid_cidr 100.96.0.0/12").returncode == 0
    for bad in ("100.96.0.0", "300.1.1.1/8", "a.b.c.d/8", "10.0.0.0/33", "10.0.0.0/0"):
        assert lib(f"valid_cidr {bad}").returncode == 1, bad


def test_options_parse_false_and_numbers(tmp_path):
    (tmp_path / "options.json").write_text('{"enabled": false, "n": 5}')
    env = {"DATA_DIR": str(tmp_path)}
    assert lib("opt enabled", env).stdout.strip() == "false"
    assert lib("opt n", env).stdout.strip() == "5"
    assert lib("opt missing", env).stdout.strip() == ""
