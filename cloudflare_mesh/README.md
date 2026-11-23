# Cloudflare Mesh Client for Home Assistant

*English first, Polski poniżej.*

## English

### What is Cloudflare Mesh?
A private network in your Cloudflare account. Every participant (server, laptop, phone) gets a **Mesh IP** from `100.96.0.0/12` and can talk to the others over TCP, UDP and ICMP through Cloudflare, without public IPs ([concepts](https://developers.cloudflare.com/mesh/concepts/)).

### What this add-on does
Runs the **official `cloudflare/mesh` client** in the Home Assistant OS **host network namespace**, as a Mesh *node*. The HA host gets its own Mesh IP, so from any other Mesh participant you open `http://100.96.x.x:8123`.

### What it does NOT do
- It does **not** advertise your LAN (no CIDR/hostname routes). Routes are configured only in the Cloudflare dashboard, and nothing here enables them.
- It does **not** change HAOS firewall rules, sysctls, routes or DNS itself. (The Cloudflare client manages its own TUN interface and rules inside the host namespace – see DOCS.md.)
- It does **not** create Home Assistant entities (see DOCS.md → Limitations).

### Requirements
HAOS/Supervised with Supervisor ≥ 2026.04, architecture `amd64` or `aarch64`, `/dev/net/tun` on the host, outbound internet, a Cloudflare account with Mesh set up ([Get started](https://developers.cloudflare.com/mesh/get-started/)). Mesh is a Cloudflare **beta** product.

### Installation (no SSH needed)
1. Download and extract `cloudflare_mesh_haos.zip`.
2. Copy the `cloudflare_mesh` folder into the `addons` share (Samba/File editor/SFTP "addons" share) of HAOS. The `repository.yaml` is optional for this local method.
3. *Settings → Apps (Add-ons) → App store → ⋮ → Check for updates* (refresh).
4. Open **Cloudflare Mesh Client** under *Local apps* → **Install** (the image is built locally; the first build takes a few minutes).
5. Create the node and token (below), paste it in **Configuration → Mesh node token** → **Save**.
6. **Start**, open the **Log** tab, wait for `state=connected` and the line `Home Assistant should now be reachable at http://100.96.x.x:8123`.

### Creating a node and token
Cloudflare dashboard → **Networking → Mesh → Add participant → Add node** → name it (e.g. `home-assistant`) → **Create node** → copy the token. API alternative: [Run Mesh in containers](https://developers.cloudflare.com/mesh/guides/run-mesh-in-containers/#prerequisites). **Important:** in the node's device profile use *Include* split-tunnel mode (or the Mesh default) so only the Mesh range goes through Cloudflare. The add-on stops itself if it detects that the host default route was hijacked.

### Updating / removing / backup
- **Update:** replace the folder, refresh the store, *Update*. Registration is kept in `/data/warp`.
- **Remove:** *Uninstall* (deletes registration). Then delete the node in the Cloudflare dashboard.
- **Backup:** cold backups include the registration (`/data/warp`) – treat backups as secret. Restoring on another machine while the original still runs makes two replicas of one node (Cloudflare treats these as HA replicas).
- **Re-register:** bump *Reset registration (counter)* by 1, or change the token.

### Security considerations
Host network + `NET_ADMIN` + `NET_RAW` + `/dev/net/tun` + a custom AppArmor profile (never disabled). Anybody on your Mesh whom your Gateway policies allow can reach **every** port of the HA host, not only 8123. Restrict with Cloudflare Gateway network policies. Full model: DOCS.md.

---

## Polski

### Czym jest Cloudflare Mesh?
Prywatna sieć w Twoim koncie Cloudflare. Każdy uczestnik (serwer, laptop, telefon) dostaje **adres Mesh IP** z zakresu `100.96.0.0/12` i komunikuje się z pozostałymi przez Cloudflare (TCP, UDP, ICMP) bez publicznych adresów IP.

### Co robi dodatek
Uruchamia **oficjalnego klienta `cloudflare/mesh`** w **przestrzeni sieciowej hosta** Home Assistant OS jako *węzeł* Mesh. Host HA dostaje własny adres Mesh IP, więc z innego uczestnika Mesh otwierasz `http://100.96.x.x:8123`.

### Czego NIE robi
- **Nie** ogłasza Twojej sieci LAN (brak tras CIDR/hostname; trasy tworzy się wyłącznie w panelu Cloudflare).
- **Nie** zmienia samodzielnie reguł zapory, sysctl, tras ani DNS hosta (klient Cloudflare zarządza własnym interfejsem TUN – patrz DOCS.md).
- **Nie** tworzy encji Home Assistanta (patrz DOCS.md → Ograniczenia).

### Wymagania
HAOS/Supervised z Supervisor ≥ 2026.04, architektura `amd64` lub `aarch64`, `/dev/net/tun` na hoście, dostęp do internetu, konto Cloudflare ze skonfigurowanym Mesh. Mesh jest produktem **beta**.

### Instalacja (bez SSH)
1. Pobierz i rozpakuj `cloudflare_mesh_haos.zip`.
2. Skopiuj folder `cloudflare_mesh` do udziału `addons` w HAOS (Samba / File editor / SFTP).
3. *Ustawienia → Aplikacje (Dodatki) → Sklep → ⋮ → Sprawdź aktualizacje*.
4. Otwórz **Cloudflare Mesh Client** w sekcji *Aplikacje lokalne* → **Zainstaluj** (obraz budowany lokalnie, pierwszy raz kilka minut).
5. Utwórz węzeł i token (niżej), wklej w **Konfiguracja → Token węzła Mesh** → **Zapisz**.
6. **Uruchom**, otwórz zakładkę **Dziennik** i poczekaj na `state=connected` oraz adres `http://100.96.x.x:8123`.

### Tworzenie węzła i tokenu
Panel Cloudflare → **Networking → Mesh → Add participant → Add node** → nazwa (np. `home-assistant`) → **Create node** → skopiuj token. **Ważne:** w profilu urządzenia węzła użyj trybu *Include* dla split-tunnel (lub domyślnego dla Mesh), aby przez Cloudflare szedł tylko zakres Mesh. Dodatek sam się zatrzyma, jeśli wykryje przejęcie trasy domyślnej hosta.

### Aktualizacja / usunięcie / kopie zapasowe
- **Aktualizacja:** podmień folder, odśwież sklep, *Aktualizuj*. Rejestracja jest w `/data/warp`.
- **Usunięcie:** *Odinstaluj* (kasuje rejestrację), potem usuń węzeł w panelu Cloudflare.
- **Kopia zapasowa:** zawiera rejestrację – traktuj ją jak sekret. Przywrócenie na drugim urządzeniu przy działającym oryginale tworzy dwie repliki jednego węzła.
- **Ponowna rejestracja:** zwiększ *Reset rejestracji (licznik)* o 1 lub zmień token.

### Bezpieczeństwo
Sieć hosta + `NET_ADMIN` + `NET_RAW` + `/dev/net/tun` + własny profil AppArmor (nigdy wyłączony). Każdy uczestnik Mesh dopuszczony przez polityki Gateway ma dostęp do **wszystkich** portów hosta HA, nie tylko 8123 – ogranicz to politykami sieciowymi Cloudflare Gateway.
