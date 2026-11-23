import re, yaml
from helpers import ADDON

CFG = yaml.safe_load((ADDON / "config.yaml").read_text())
# Keys documented at developers.home-assistant.io/docs/apps/configuration
ALLOWED = set("""name version slug description arch machine url startup webui boot ports ports_description
host_network host_ipc host_dbus host_pid host_uts devices homeassistant hassio_role hassio_api homeassistant_api
docker_api privileged full_access apparmor map environment audio video gpio usb uart udev devicetree kernel_modules
stdin legacy options schema image timeout tmpfs discovery services auth_api ingress ingress_port ingress_entry
ingress_stream panel_icon panel_title panel_admin backup backup_pre backup_post backup_exclude stage init watchdog
realtime journald breaking_versions ulimits""".split())
TYPE = re.compile(r"^(str|bool|int|float|email|url|password|port|match|list)(\(.*\))?\??$")


def test_yaml_files_parse():
    for p in [ADDON / "config.yaml", ADDON.parent / "repository.yaml", *(ADDON / "translations").glob("*.yaml")]:
        assert yaml.safe_load(p.read_text()), p


def test_only_documented_keys():
    assert set(CFG) <= ALLOWED, set(CFG) - ALLOWED
    for k in ("name", "version", "slug", "description", "arch"):
        assert k in CFG


def test_slug_version_arch():
    assert CFG["slug"] == "cloudflare_mesh"
    assert re.fullmatch(r"\d+\.\d+\.\d+", CFG["version"])
    assert set(CFG["arch"]) == {"amd64", "aarch64"}


def test_schema_matches_options_and_types():
    opts, schema = CFG["options"], CFG["schema"]
    assert set(opts) == set(schema) - {"mesh_node_token"}
    assert "mesh_node_token" not in opts  # optional => no default value
    assert schema["mesh_node_token"] == "password?"
    for k, t in schema.items():
        assert TYPE.match(t), (k, t)


def test_option_defaults_valid():
    o = CFG["options"]
    assert o["enabled"] is True and 30 <= o["startup_timeout"] <= 600
    assert o["retry_initial_delay"] <= o["retry_max_delay"]
    assert o["expected_mesh_cidr"] == "100.96.0.0/12"


def test_translations_cover_all_options():
    for lang in ("en", "pl"):
        t = yaml.safe_load((ADDON / f"translations/{lang}.yaml").read_text())["configuration"]
        assert set(t) == set(CFG["schema"]), lang
        for v in t.values():
            assert v["name"] and v["description"]


def test_dockerfile_uses_official_image_and_no_build_from_dependency():
    d = (ADDON / "Dockerfile").read_text()
    assert "cloudflare/mesh" in d and "BUILD_FROM" not in d
    assert not (ADDON / "build.yaml").exists()
    assert "io.hass.type" in d


def test_required_files_present():
    for f in ("config.yaml apparmor.txt Dockerfile CHANGELOG.md LICENSE icon.png logo.png DOCS.md README.md "
              "translations/en.yaml translations/pl.yaml rootfs/opt/ha/run.sh").split():
        assert (ADDON / f).exists(), f
