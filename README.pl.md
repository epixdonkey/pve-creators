# pve-creators

[English](README.md) | **Polski**

Zestaw interaktywnych skryptów Bash do szybkiego tworzenia i konfiguracji instancji na hoście **Proxmox VE** — ze wspólną konfiguracją (`.env` + `ssh_keys.pub`) współdzieloną między wszystkimi skryptami w repozytorium.

Głównym narzędziem w repo jest **`ubuntu24-creator.sh`**: zunifikowany kreator **Ubuntu 24.04 LTS**, który potrafi postawić zarówno klasyczny kontener **LXC**, jak i izolowaną maszynę **microVM** (KVM / `pve-microvm`), z opcjonalną instalacją **Docker CE** oraz agenta **Hawser** (dla Dockhanda).

---

## Co robi `ubuntu24-creator.sh`?

- **Dwa tryby w jednym kreatorze**:
  - **LXC (`pct`)** — lekki, domyślnie nieuprzywilejowany kontener Ubuntu 24.04 (`nesting=1,keyctl=1`) z automatycznym wyszukiwaniem/pobieraniem szablonu `vztmpl` przez `pveam`.
  - **microVM (`qm` + `pve-microvm`)** — lekka maszyna wirtualna KVM z izolowanym kernelem budowana w locie z obrazu OCI `ubuntu:24.04` (tymczasowy szablon jest automatycznie usuwany po klonowaniu, również w razie błędu dzięki `trap cleanup EXIT`).
- **Inteligentny wybór storage i walidacja sieci**:
  - Wylistowuje aktywne storage Proxmox obsługujące wymagany typ (`rootdir` / `images`) wraz z dostępnym miejscem (bezpośrednio przez `PVE::Storage`).
  - Waliduje IPv4, CIDR (akceptuje zarówno `24`, jak i `/24`), Gateway, DNS, hostname (RFC-1123) oraz opcjonalny tag VLAN (`1–4094` albo `0`/`none` dla sieci bez VLANu).
  - Sprawdza obecność bridge'a, ostrzega przy braku `vlan_filtering` (gdy używasz VLANu) i wykonuje szybki test `ping` wykrywający potencjalny konflikt IP.
- **Konfiguracja bazowa i bezpieczeństwo SSH**:
  - Wczytuje klucze publiczne z `ssh_keys.pub` i wymusza `PermitRootLogin prohibit-password` + `PubkeyAuthentication yes` w `/etc/ssh/sshd_config.d/00-root-login.conf`.
  - W trybie microVM ustawia statyczną sieć (`systemd-networkd` + `/etc/microvm-static-net`, przetrwa restart), regeneruje `/etc/machine-id` i klucze hosta SSH oraz wyłącza `cloud-init`.
  - Instaluje pakiet podstawowy (`openssh-server`, `curl`, `git`, `nano`, `iputils-ping`, `ca-certificates`, `gnupg`, `tzdata`), ustawia strefę czasową `Europe/Warsaw` i dopisuje wygodną funkcję `upgrade` w `/root/.bashrc`.
- **Opcjonalny Docker CE + Hawser**:
  - Instaluje oficjalny **Docker CE** (repozytorium DEB822) wraz z `docker-compose-plugin` i `docker-buildx-plugin`.
  - Opcjonalnie uruchamia agenta **[Hawser](https://github.com/Finsys/hawser)** (`ghcr.io/finsys/hawser:latest`) z odseparowanym katalogiem konfiguracji (`/opt/hawser`) i katalogiem stacków (`/opt/hawser-stacks`) oraz weryfikacją healthchecka `/_hawser/health`.
- **Weryfikacja końcowa**:
  - Po zakończeniu konfiguracji sprawdza kernel, wersję OS, adresację IP, usługę `ssh`, liczbę kluczy w `authorized_keys`, wersję i `Storage Driver` Dockera oraz status/healthcheck kontenera `hawser`.

---

## LXC vs microVM — który tryb wybrać?

| Cecha | LXC (`pct`) | microVM (`pve-microvm`) |
|---|---|---|
| Kernel | Współdzielony z hostem PVE | Izolowany kernel KVM |
| Izolacja dla Dockera | Wymaga `nesting=1` oraz poluzowania AppArmor | Pełna izolacja VM / sandboxing |
| Źródło obrazu | Szablon LXC (`pveam`, `vztmpl`) | Obraz OCI `ubuntu:24.04` (budowany w locie) |
| Zależności na hoście | Wbudowane narzędzia PVE | Wymaga `pve-microvm` + `python3` |
| Konsola | `pct enter <ID>` | `qm terminal <ID>` |

---

## Wymagania

Skrypty uruchamia się jako **`root` bezpośrednio na hoście Proxmox VE**.

- **Wspólne**: `pvesh`, `ip`, `ping`, `awk`, `sort`, `base64`, `perl` (z modułem `PVE::Storage` — standard w PVE).
- **Tryb LXC**: `pct`, `pveam` oraz storage obsługujący `vztmpl` i `rootdir`.
- **Tryb microVM**: `qm`, `python3`, storage obsługujący `images` oraz zainstalowany projekt **[pve-microvm](https://github.com/rcarmo/pve-microvm)** (`pve-microvm-template`).

---

## Struktura repozytorium

```text
pve-creators/
├── .gitignore
├── README.md             # dokumentacja po angielsku
├── README.pl.md          # dokumentacja po polsku
├── env.example           # wzór konfiguracji (commitowany)
├── .env                  # lokalne tokeny i nadpisania (w .gitignore, chmod 600)
├── ssh_keys.pub.example  # wzór pliku z kluczami SSH (commitowany)
├── ssh_keys.pub          # lokalne klucze publiczne SSH (w .gitignore, chmod 600)
├── lib/
│   └── config.sh         # wspólny loader konfiguracji dla wszystkich skryptów w repo
└── ubuntu24-creator.sh   # zunifikowany kreator Ubuntu 24.04 (LXC + microVM)
```

---

## Szybki start

1. Sklonuj repozytorium na hoście Proxmox VE i przejdź do jego katalogu:

```bash
git clone https://github.com/epixdonkey/pve-creators.git
cd pve-creators
```

2. Przygotuj pliki lokalnej konfiguracji (oba są automatycznie ignorowane przez `.gitignore`):

```bash
chmod +x ubuntu24-creator.sh
cp env.example .env && chmod 600 .env
cp ssh_keys.pub.example ssh_keys.pub && chmod 600 ssh_keys.pub
```

3. Uzupełnij `.env` i `ssh_keys.pub`:
   - Wygeneruj mocny token dla Hawsera (jeśli planujesz go instalować):
     ```bash
     openssl rand -hex 32
     ```
     i wklej go jako `HAWSER_TOKEN` w `.env`.
   - Dostosuj domyślne ustawienia sieci i storage w `.env` (`DEFAULT_BRIDGE`, `DEFAULT_NET_BASE`, `DEFAULT_GATEWAY`, `DEFAULT_VLAN`, `DEFAULT_STORAGE`, `TEMPLATE_STORAGE`).
   - Wklej swoje klucze publiczne SSH (po jednym w linii) do `ssh_keys.pub`.

4. Uruchom kreator jako `root`:

```bash
./ubuntu24-creator.sh
```

---

## Najważniejsze zmienne w `.env`

Pełna lista z komentarzami znajduje się w [env.example](env.example).

| Zmienna | Domyślnie | Opis |
|---|---|---|
| `DEFAULT_INSTANCE_TYPE` | `lxc` | Domyślny tryb w menu (`lxc` lub `microvm`) |
| `DEFAULT_BRIDGE` | `vmbr0` | Domyślny bridge sieciowy |
| `DEFAULT_NET_BASE` | `172.16.0` | Prefiks do podpowiedzi IP (`<BASE>.<CTID>`) |
| `DEFAULT_GATEWAY` | `172.16.0.1` | Domyślna brama |
| `DEFAULT_VLAN` | `16` | Domyślny VLAN tag (ustaw `""` lub `none`, jeśli nie używasz VLANu) |
| `DEFAULT_CIDR` | `24` | Domyślna maska CIDR |
| `DEFAULT_DNS` | `172.16.0.1` | Domyślny serwer DNS |
| `DEFAULT_STORAGE` | `local-btrfs` | Domyślny storage dla dysku/rootfs |
| `TEMPLATE_STORAGE` | `local-btrfs` | Storage dla szablonów LXC (`vztmpl`) |
| `DEFAULT_CORES` / `DEFAULT_RAM` / `DEFAULT_SWAP` | `4` / `4096` / `512` | Zasoby (RAM i Swap w MB; Swap dotyczy tylko LXC) |
| `DEFAULT_DISK_SIZE` | `12` | Domyślny rozmiar dysku w GiB |
| `HAWSER_TOKEN` | — | Wymagany przy instalacji Hawsera (wygeneruj przez `openssl rand -hex 32`) |
| `HAWSER_PORT` | `2376` | Port nasłuchu Hawsera (przekazywany jako `PORT` do kontenera) |
| `HAWSER_CONFIG_DIR` | `/opt/hawser` | Katalog z `compose.yml` i `.env` samego agenta Hawser |
| `HAWSER_STACKS_DIR` | `/opt/hawser-stacks` | Katalog stacków montowany do Hawsera |
| `SSH_KEYS_FILE` | `ssh_keys.pub` | Opcjonalna ścieżka do pliku z kluczami publicznymi SSH |

---

## Uwagi bezpieczeństwa i eksploatacji

- **Uprawnienia konfiguracji**: pliki `.env` i `ssh_keys.pub` są objęte `.gitignore`. Loader `lib/config.sh` ostrzega, jeśli `.env` ma uprawnienia szersze niż `600`/`400`.
- **Hawser bez TLS**: agent działa w trybie Standard po HTTP (`network_mode: host`, domyślnie port `2376`). Ogranicz dostęp do tego portu wyłącznie do zaufanej sieci/VLANu lub reguł firewalla.
- **Docker w LXC (`AppArmor`)**: przy wyborze `LXC + Docker CE` skrypt dopisuje `lxc.apparmor.profile: unconfined` do konfiguracji kontenera, aby uniknąć problemów z uruchamianiem kontenerów zagnieżdżonych. Jeśli zależy Ci na silniejszej izolacji workloadów Dockera, użyj trybu **`microVM`**.
- **Docker na `local-btrfs` w nieuprzywilejowanym LXC**: po utworzeniu LXC zwróć uwagę na pole `Storage Driver` w raporcie końcowym — jeśli Docker spadnie do `vfs` zamiast `overlay2`, rozważ ręczną konfigurację `/etc/docker/daemon.json`.

---

## Dodawanie kolejnych skryptów (`lib/config.sh`)

Repozytorium jest przygotowane na kolejne kreatory (np. Debian, Fedora, klasyczne VM Q35). Każdy nowy skrypt wystarczy podpiąć do wspólnego loadera dwiema liniami:

```bash
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/lib/config.sh"
load_repo_config "$SCRIPT_DIR"
```

Dzięki temu automatycznie zyskuje obsługę `.env`, walidację uprawnień oraz tablicę `DEFAULT_SSH_KEYS`.

---

## Projekty zewnętrzne

- **pve-microvm**: [github.com/rcarmo/pve-microvm](https://github.com/rcarmo/pve-microvm) · [dokumentacja](https://rcarmo.github.io/projects/pve-microvm/)
- **Hawser**: [github.com/Finsys/hawser](https://github.com/Finsys/hawser)
