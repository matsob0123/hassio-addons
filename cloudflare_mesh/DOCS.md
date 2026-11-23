# Technical documentation / Dokumentacja techniczna

Sources: Cloudflare — [Run Mesh in containers](https://developers.cloudflare.com/mesh/guides/run-mesh-in-containers/), [Concepts](https://developers.cloudflare.com/mesh/concepts/), [Run Mesh on Linux](https://developers.cloudflare.com/mesh/guides/run-mesh-on-linux/); Home Assistant — [App configuration](https://developers.home-assistant.io/docs/apps/configuration/), [App security](https://developers.home-assistant.io/docs/apps/security), [Presenting your app (AppArmor)](https://developers.home-assistant.io/docs/apps/presentation).

## 1. Architecture (EN)

```
 Other Mesh participant ──► Cloudflare edge ──► [HAOS host network namespace]
   http://100.96.x.x:8123                         ├─ CloudflareWARP TUN iface (Mesh IP 100.96.x.x)  ◄─ warp-svc (this add-on)
                                                  └─ Home Assistant Core listening on 0.0.0.0:8123
```
**How packets reach HA:** a Mesh node is directly reachable on its own Mesh IP (Concepts). Because the add-on uses `host_network: true`, the TUN interface carrying that IP lives in the *host* namespace, where HA Core listens on 8123. A packet to `100.96.x.x:8123` arrives on the TUN interface and is delivered locally – **no forwarding, no NAT, no routing change is involved.**
**Return traffic:** the reply is locally generated with the Mesh IP as source and the kernel routes it back via the Mesh range route on the TUN interface. Source NAT (`SRCNAT_ENABLED`) only matters for traffic *forwarded* to other hosts (Cloudflare docs, "Source NAT"), so it is not exposed. IP forwarding sysctls are required only for routed subnets; they are **never changed** by this add-on and are only reported by `mesh-diag`.

**Why not an isolated container?** In bridge mode the Mesh IP would live inside the container; reaching HA would need a CIDR route in Cloudflare to `172.30.32.1/32`, source NAT and forwarding — and the Supervisor offers no `sysctls` option to enable forwarding. The user would then browse to `172.30.32.1:8123`, not to the Mesh IP. Rejected: it cannot meet the goal and needs routes.
**Alternative if host mode is unacceptable:** run the Mesh client on a different machine and add a CIDR route for the HA IP (needs source NAT there). Not provided here.

**Why a wrapper image?** The official image's entrypoint/contents could not be inspected at build time (no registry access in the build environment), and HA only passes options through `/data/options.json`. The wrapper (`FROM cloudflare/mesh`) copies static `busybox` and `jq` to `/opt/ha`, and runs only commands documented by Cloudflare: `warp-svc`, `warp-cli --accept-tos connector new <token>`, `connect`, `status`. The upstream image is not modified.

## 2. Configuration options

| Option | Default | Controlled by | Notes |
|---|---|---|---|
| `mesh_node_token` | – | Cloudflare | Optional in schema, required to run. Password field; never logged. Change ⇒ local registration wiped, re-registered. |
| `enabled` | true | add-on | false ⇒ exit 0 without starting the client. |
| `reset_registration_generation` | 0 | add-on | Increase to wipe stored registration. |
| `log_level` | info | add-on | error/warn/info/debug. Redaction always on. |
| `startup_timeout` | 120 | add-on | Seconds to reach Connected. |
| `health_check_interval` | 30 | add-on | Seconds. |
| `retry_initial_delay` / `retry_max_delay` | 5 / 300 | add-on | Exponential backoff. |
| `max_restarts` | 10 | add-on | Consecutive failures before stopping (0 = unlimited). Counter resets after 5 min of stable run. |
| `protect_default_route` | true | add-on + Linux | Stops client if default route device changes or `0.0.0.0/1`,`128.0.0.0/1`,`::/1` routes appear. May false-trigger on legitimate WAN failover. |
| `expected_mesh_cidr` | 100.96.0.0/12 | diagnostics only | Real range is set by Cloudflare. |
| `diagnostics_on_start` | true | add-on | Prints redacted report to log. |

**Deliberately not offered** (not supported by the client / Supervisor, so they would be fake controls): node name (set in dashboard), Source NAT, MTU, DNS, IPv4/IPv6 forwarding, custom routes, subnet advertisement (dashboard only), TUN path, persistent-registration switch (always persistent). Ownership of network behaviour: Mesh range/policies/routes = **Cloudflare**; container namespace, caps, device = **Supervisor/Docker**; TUN, routes, nftables, forwarding sysctls = **Linux host kernel** (client acts inside host namespace).

## 3. Status model
`starting → connecting → connected`; `disconnected`, `auth_error`, `network_error`, `config_error`, `disabled`. Written to `/data/status.json` (uptime, mesh IP, last success, last error). Classification parses `warp-cli status` text; the exact wording is **not documented by Cloudflare** – see Known limitations.
Recovery: bad status ⇒ after 3 checks `warp-cli connect` (no restart) ⇒ after `startup_timeout` restart `warp-svc` with backoff. Authentication errors are never retried. SIGTERM ⇒ `warp-svc` terminated, 30 s Supervisor timeout.

## 4. Security model
- Capabilities: `NET_ADMIN`, `NET_RAW` only (Cloudflare docs list exactly these). No `full_access`, no `privileged` mode. Device: `/dev/net/tun` only.
- `host_network: true` is unavoidable for the goal and lowers HA's security rating; HA recommends against it. Compensated by AppArmor and by not touching host settings.
- AppArmor `apparmor.txt` (profile name = slug): allow-list of capabilities, `network inet/inet6/netlink/unix`, read-only `/proc/sys/net`, `/sys/class/net`; write only `/data`, `/var/lib/cloudflare-warp`, `/tmp`, `/run`, logs; `/dev/net/tun`; denies mount, ptrace trace, `/proc/sys/kernel` writes, raw disks, `/dev/mem`. **Path set for the upstream image is a best estimate** (see limitations); tune with `complain` as described in the file header.
- Token: kept in memory, passed once to `warp-cli connector new` (visible in the container's process list for that moment), scrubbed by `redact` from logs/status/diagnostics (known token + any ≥40-char opaque string). Registration state in `/data/warp` is a secret; `.identity` stores only a SHA-256 of the token (mode 600).
- Remaining risks: any permitted Mesh peer reaches all host ports; `/data/warp` is included in backups; the node can modify host routes/nftables inside the host namespace (that is how the client works); `latest` tag is a moving target.

## 5. Updates and version pinning
Cloudflare documents only the tags `latest`, `latest-amd64`, `latest-arm64`. For reproducible builds set `ARG MESH_IMAGE=cloudflare/mesh@sha256:<digest>` in the `Dockerfile`. Registration lives in `/data/warp`, independent of the image, so rebuilding keeps identity.

## 6. Diagnostics
Log tab: state transitions and (if enabled) a full report. `/opt/ha/bin/mesh-diag` prints: status.json, `warp-cli status`, TUN presence, Mesh IP, IPv4/IPv6 addresses and routes, forwarding sysctls (read-only), resolv.conf, TCP 443 to cloudflare.com, ports 8123 on loopback and Mesh IP, ICMP to own Mesh IP. Running it manually needs a shell in the container (Advanced SSH add-on with protection mode off: `docker exec addon_local_cloudflare_mesh /opt/ha/bin/mesh-diag`). Without SSH use `diagnostics_on_start` and the Log tab.

## 7. Troubleshooting
| Symptom | Check / fix |
|---|---|
| Stuck at *Connecting* | Token valid? Device profile, Gateway proxy, Split Tunnels, outbound firewall (Cloudflare docs). Read log + diagnostics. |
| Authentication failure | Log says `auth_error`; create a fresh token, paste, bump reset counter. Not retried automatically. |
| Missing TUN | `config_error: /dev/net/tun is missing`. Host kernel issue; update HAOS. |
| AppArmor denials | Host journal: `journalctl _TRANSPORT="audit" -g 'apparmor="DENIED"'`; add the path to `apparmor.txt` (smallest rule), rebuild. Do not disable AppArmor. |
| Missing capabilities | Errors like "Operation not permitted" in log: confirm `privileged: [NET_ADMIN, NET_RAW]`, protection mode on is fine. |
| Routing problems / default route hijacked | Add-on stops with `default route hijacked`: set the node's profile to Split Tunnel *Include* Mesh range. |
| No return traffic | Should not occur for local HA traffic. Check Gateway network policies and host firewall; check `ip route` for the Mesh range. |
| Mesh IP unreachable | Peer must be connected and policy-allowed; ping the Mesh IP from a client; confirm `state=connected`. |
| Port 8123 unreachable | Diagnostics: `127.0.0.1:8123 open`? If open but `MESHIP:8123 closed`, HA binds a specific address (check HA `http: server_host`). HA behind a reverse proxy needs `trusted_proxies`/`use_x_forwarded_for` only for proxies, not for Mesh. |
| IPv6 | Mesh IPv6 works only with MASQUE (Cloudflare Concepts). IPv6 forwarding is not touched here. |
| Docker conflicts | Mesh range `100.96.0.0/12` overlapping local addresses is logged as a warning; change the Mesh range in Cloudflare (device IPs) if needed. |

## 8. Known limitations (honest list)
1. **Never run against a real HAOS or the real `cloudflare/mesh` image** by the author (no Docker/registry in the build environment). See `TEST_REPORT.md`.
2. Upstream image paths/entrypoint unknown ⇒ AppArmor path rules and the "wrapper runs `warp-svc` itself" approach are unverified; the upstream entrypoint may do extra setup (e.g. DBus, nftables defaults) that this wrapper does not replicate. `SRCNAT_ENABLED` is therefore not used.
3. `warp-cli status` text parsing is heuristic. `disconnect` is deliberately not used (not in the docs reviewed).
4. No Home Assistant entities: add-on options do not create entities and the Supervisor offers no sensor API for add-ons. Status is in the log and `/data/status.json`. A future companion integration could read it.
5. HA Supervisor does not restart a stopped add-on without a `watchdog` URL; this add-on has no HTTP/TCP endpoint of its own, so recovery is internal (backoff + giving up after `max_restarts`).
6. Only IPv4 Mesh IP detection.

---

## Dokumentacja (PL) – skrót

**Architektura:** dodatek działa w przestrzeni sieciowej hosta (`host_network: true`). Interfejs TUN z adresem Mesh IP powstaje na hoście, gdzie Home Assistant nasłuchuje na 8123. Pakiet do `100.96.x.x:8123` jest dostarczany lokalnie – bez forwardingu, NAT i zmian tras; odpowiedź wraca trasą zakresu Mesh przez TUN. Source NAT i forwarding dotyczą tylko ruchu przekazywanego dalej, więc nie są oferowane; dodatek nigdy nie zmienia sysctl.
**Opcje:** patrz tabela powyżej (nazwy opcji są takie same; opisy są w zakładce Konfiguracja po polsku). Nie oferujemy opcji, których klient/Supervisor nie obsługuje (nazwa węzła, SNAT, MTU, DNS, trasy, forwarding).
**Bezpieczeństwo:** tylko `NET_ADMIN` i `NET_RAW`, tylko `/dev/net/tun`, własny AppArmor (lista dozwolonych ścieżek jest szacunkowa – dostrój w trybie `complain`), token nigdy w logach, rejestracja w `/data/warp` (sekret, trafia do kopii zapasowych).
**Diagnostyka:** zakładka Dziennik + `/opt/ha/bin/mesh-diag` + `/data/status.json`.
**Rozwiązywanie problemów:** *Connecting* – sprawdź token, profil urządzenia, split tunnel, zaporę wychodzącą; *auth_error* – nowy token i zwiększ licznik resetu; *brak TUN* – zaktualizuj HAOS; *AppArmor* – dziennik audit hosta, dopisz minimalną regułę, nie wyłączaj AppArmor; *przejęta trasa domyślna* – ustaw Split Tunnel w trybie *Include*; *8123 niedostępny* – sprawdź w diagnostyce, czy port jest otwarty na `127.0.0.1` i na Mesh IP; *IPv6* – wymaga MASQUE.
**Ograniczenia:** brak testów na prawdziwym HAOS i obrazie Cloudflare; heurystyczne parsowanie `warp-cli status`; brak encji HA; Supervisor nie restartuje zatrzymanego dodatku bez `watchdog`, więc odzyskiwanie jest wewnętrzne.
