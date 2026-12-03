# pve-creators

[English](README.md) | **Polski**

Zestaw interaktywnych skryptów Bash do szybkiego tworzenia i konfiguracji instancji na hoście **Proxmox VE** ze wspólną konfiguracją (domyślne z `env.example` nadpisywane przez `.env`, oraz `ssh_keys.pub`) współdzieloną między wszystkimi skryptami w repozytorium.

Głównym narzędziem w repo jest **`ubuntu-creator.sh`**: zunifikowany kreator **Ubuntu** (domyślnie 24.04 LTS, wersja to jedno ustawienie), który potrafi postawić zarówno klasyczny kontener **LXC**, jak i izolowaną maszynę **microVM** (KVM / `pve-microvm`), z opcjonalną instalacją **Docker CE** oraz agenta **Hawser** (dla Dockhanda).

> **Wymagania w skrócie:** tryb **LXC** działa na gołym Proxmoxie VE, bez żadnych dodatków. Tryb **microVM** wymaga wcześniejszej instalacji projektu **[pve-microvm](https://github.com/rcarmo/pve-microvm)** (autorstwa rcarmo) na hoście Proxmox. Skrypt sprawdza obecność `pve-microvm-template` i zatrzymuje się z czytelnym komunikatem, jeśli go brak.

---

## Co robi `ubuntu-creator.sh`?

- **Dwa tryby w jednym kreatorze**:
  - **LXC (`pct`)** lekki, domyślnie nieuprzywilejowany kontener Ubuntu 24.04 (`nesting=1,keyctl=1`) z automatycznym wyszukiwaniem/pobieraniem szablonu `vztmpl` przez `pveam`.
  - **microVM (`qm` + `pve-microvm`)** lekka maszyna wirtualna KVM z izolowanym kernelem budowana w locie z obrazu OCI `ubuntu:24.04` (tymczasowy szablon jest automatycznie usuwany po klonowaniu, również w razie błędu dzięki `trap cleanup EXIT`).
- **Inteligentny wybór storage i walidacja sieci**:
  - Wylistowuje aktywne storage Proxmox obsługujące wymagany typ (`rootdir` / `images`) wraz z dostępnym miejscem (bezpośrednio przez `PVE::Storage`).
  - Wartości domyślne to tylko propozycje: gdy `DEFAULT_STORAGE` lub `TEMPLATE_STORAGE` nie istnieją na hoście, skrypt zaproponuje storage, które faktycznie obsługują wymagany typ zawartości (dla szablonów LXC domyślnie `local`), zamiast się przerwać.
  - Waliduje IPv4, CIDR (akceptuje zarówno `24`, jak i `/24`), Gateway, DNS, hostname (RFC-1123) oraz opcjonalny tag VLAN (`1-4094` albo `0`/`none` dla sieci bez VLANu).
  - Sprawdza obecność bridge'a, ostrzega przy braku `vlan_filtering` (gdy używasz VLANu) i wykonuje szybki test `ping` wykrywający potencjalny konflikt IP.
- **Konfiguracja bazowa i bezpieczeństwo SSH**:
  - Wczytuje klucze publiczne z `ssh_keys.pub` i wymusza `PermitRootLogin prohibit-password` + `PubkeyAuthentication yes` w `/etc/ssh/sshd_config.d/00-root-login.conf`.
  - W trybie microVM ustawia statyczną sieć (`systemd-networkd` + `/etc/microvm-static-net`, przetrwa restart), regeneruje `/etc/machine-id` i klucze hosta SSH oraz wyłącza `cloud-init`.
  - Instaluje pakiety potrzebne samemu skryptowi (`openssh-server`, `curl`, `ca-certificates`, `gnupg`, `tzdata`) oraz `DEFAULT_EXTRA_PACKAGES` (domyślnie `nano`, `git`, `iputils-ping`), ustawia strefę czasową z `DEFAULT_TIMEZONE` (domyślnie `UTC`) i dopisuje wygodną funkcję `upgrade` w `/root/.bashrc`.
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
| Źródło obrazu | Szablon LXC `ubuntu-<wersja>` (`pveam`, `vztmpl`) | Obraz OCI `ubuntu:<wersja>` (budowany w locie) |
| Zależności na hoście | Wbudowane narzędzia PVE (bez dodatków) | Wymaga `pve-microvm` + `python3` |
| Konsola | `pct enter <ID>` | `qm terminal <ID>` |

---

## Wymagania

Skrypty uruchamia się jako **`root` bezpośrednio na hoście Proxmox VE**.

- **Wspólne**: `pvesh`, `ip`, `ping`, `awk`, `sort`, `base64`, `perl` (z modułem `PVE::Storage` standard w PVE).
- **Tryb LXC**: `pct`, `pveam` (oba w standardzie Proxmox VE) oraz storage obsługujący `vztmpl` i `rootdir`. Żadne dodatkowe oprogramowanie nie jest potrzebne.
- **Tryb microVM**: `qm`, `python3`, storage obsługujący `images` oraz zainstalowany na hoście projekt **[pve-microvm](https://github.com/rcarmo/pve-microvm)** (`pve-microvm-template`). To projekt zewnętrzny, nie część standardowej instalacji Proxmox VE.

---

## Struktura repozytorium

```text
pve-creators/
├── .gitignore
├── LICENSE               # licencja MIT
├── README.md             # dokumentacja po angielsku
├── README.pl.md          # dokumentacja po polsku
├── env.example           # wspólne domyślne wartości (commitowany, ładowany jako pierwszy)
├── .env                  # Twoje nadpisania i tokeny (w .gitignore, chmod 600)
├── ssh_keys.pub.example  # wzór pliku z kluczami SSH (commitowany)
├── ssh_keys.pub          # lokalne klucze publiczne SSH (w .gitignore, chmod 600)
├── lib/
│   └── config.sh         # wspólny loader konfiguracji dla wszystkich skryptów w repo
└── ubuntu-creator.sh     # kreator Ubuntu (LXC + microVM), wersja ustawiana w env.example
```

---

## Szybki start

1. Sklonuj repozytorium na hoście Proxmox VE i przejdź do jego katalogu:

```bash
git clone https://github.com/epixdonkey/pve-creators.git
cd pve-creators
```

2. Przygotuj pliki lokalne (oba są automatycznie ignorowane przez `.gitignore`). W `.env` wystarczą same zmieniane wartości, więc kopiowanie całego `env.example` jest wygodne, ale opcjonalne:

```bash
chmod +x ubuntu-creator.sh
cp env.example .env && chmod 600 .env
cp ssh_keys.pub.example ssh_keys.pub && chmod 600 ssh_keys.pub
```

3. Uzupełnij `.env` i `ssh_keys.pub`:
   - Wygeneruj mocny token dla Hawsera (jeśli planujesz go instalować):
     ```bash
     openssl rand -hex 32
     ```
     i wklej go jako `HAWSER_TOKEN` w `.env`.
   - Wybierz wersję Ubuntu przez `DEFAULT_UBUNTU_VERSION` (domyślnie `24.04`, np. `26.04`); można ją też wpisać, gdy kreator zapyta.
   - Wpisz własne wartości do `.env`. Commitowane domyślne są neutralne (`192.168.1.x`, bez VLAN, `local-lvm` / `local`, 2 rdzenie, 2 GB RAM), więc zazwyczaj ustawiasz `DEFAULT_BRIDGE`, `DEFAULT_NET_BASE`, `DEFAULT_GATEWAY`, `DEFAULT_VLAN`, `DEFAULT_DNS`, `DEFAULT_STORAGE`, `TEMPLATE_STORAGE`, `DEFAULT_CORES` i `DEFAULT_RAM`.
   - Domyślne storage tylko wypełniają podpowiedź w kreatorze: jeśli `DEFAULT_STORAGE` lub `TEMPLATE_STORAGE` nie istnieje na Twoim hoście, skrypt zaproponuje dostępne, więc nie musisz ich wcześniej edytować.
   - Wklej swoje klucze publiczne SSH (po jednym w linii) do `ssh_keys.pub`.

4. Uruchom kreator jako `root`:

```bash
./ubuntu-creator.sh
```

---

## Jak ładowana jest konfiguracja

Domyślne wartości są zdefiniowane w jednym miejscu, a wygrywa ostatnie źródło:

1. **`env.example`** (commitowany): wszystkie domyślne wartości, działające na każdym gołym Proxmoxie VE. Ładowany jako pierwszy przez `lib/config.sh`.
2. **`.env`** (w `.gitignore`): tylko to, co chcesz zmienić, oraz sekrety takie jak `HAWSER_TOKEN`. Ładowany zaraz po `env.example` i nadpisuje go.
3. **`ssh_keys.pub`** (w `.gitignore`): klucze publiczne roota, po jednym w linii.
4. **Pytania w kreatorze**: wszystko powyżej tylko wypełnia ich domyślne odpowiedzi.

W skryptach nie ma na sztywno żadnych domyślnych wartości: ani adresów, nazw storage i tokenów, ani wersji Ubuntu.

---

## Zmienne konfiguracyjne (`env.example` / `.env`)

Są zdefiniowane w [env.example](env.example); dowolną z nich możesz nadpisać w `.env`. Poniżej commitowane wartości domyślne.

| Zmienna | Domyślnie | Opis |
|---|---|---|
| `DEFAULT_INSTANCE_TYPE` | `lxc` | Domyślny tryb w menu (`lxc` lub `microvm`) |
| `DEFAULT_BRIDGE` | `vmbr0` | Domyślny bridge sieciowy |
| `DEFAULT_NET_BASE` | `192.168.1` | Pierwsze trzy oktety podpowiedzi IP (`<BASE>.<CTID>`) |
| `DEFAULT_GATEWAY` | `192.168.1.1` | Domyślna brama |
| `DEFAULT_VLAN` | `0` | Domyślny VLAN tag (`0`, `""` lub `none` dla sieci bez VLAN, inaczej `1`-`4094`) |
| `DEFAULT_CIDR` | `24` | Domyślna maska CIDR |
| `DEFAULT_DNS` | `192.168.1.1` | Domyślny serwer DNS |
| `DEFAULT_UBUNTU_VERSION` | `24.04` | Wersja Ubuntu w gościu (`RR.MM`, np. `26.04`); LXC szuka szablonu `ubuntu-<wersja>`, microVM buduje z obrazu OCI `ubuntu:<wersja>` |
| `DEFAULT_HOSTNAME` | `docker-host` | Domyślna nazwa hosta |
| `DEFAULT_CORES` / `DEFAULT_RAM` | `2` / `2048` | Rdzenie CPU i RAM w MB (bez pytania w kreatorze, brane wprost z konfiguracji) |
| `DEFAULT_SWAP` | `512` | Swap w MB (tylko LXC) |
| `DEFAULT_DISK_SIZE` | `12` | Domyślny rozmiar dysku w GiB |
| `DEFAULT_TIMEZONE` | `UTC` | Strefa czasowa ustawiana w gościu (nazwa z `/usr/share/zoneinfo`, np. `Europe/Warsaw`) |
| `DEFAULT_EXTRA_PACKAGES` | `nano git iputils-ping` | Dodatkowe pakiety instalowane w każdym gościu (oddzielone spacjami); pakietów potrzebnych samemu skryptowi to nie dotyczy |
| `DEFAULT_STORAGE` | `local-lvm` | Domyślny storage dla dysku/rootfs (wypełnia podpowiedź; gdy nie jest dostępny, domyślny staje się pierwszy obsługujący storage) |
| `TEMPLATE_STORAGE` | `local` | Storage dla szablonów LXC (`vztmpl`); jeśli nie istnieje na hoście lub nie obsługuje `vztmpl`, kreator zapyta o wybór (`local`, jeśli jest dostępny, inaczej pierwszy obsługujący) |
| `DEFAULT_UNPRIVILEGED` | `1` | Tworzy kontener LXC jako nieuprzywilejowany (tylko LXC) |
| `DEFAULT_ONBOOT` | `1` | Uruchamia gościa wraz ze startem hosta |
| `DEFAULT_INSTALL_HAWSER` | `y` | Domyślna odpowiedź na pytanie o instalację Hawsera przy instalacji Dockera |
| `HAWSER_TOKEN` | placeholder | Wymagany przy instalacji Hawsera; wygeneruj przez `openssl rand -hex 32` i ustaw w `.env` |
| `HAWSER_PORT` | `2376` | Port nasłuchu Hawsera (przekazywany jako `PORT` do kontenera) |
| `HAWSER_CONFIG_DIR` | `/opt/hawser` | Katalog z `compose.yml` i `.env` samego agenta Hawser |
| `HAWSER_STACKS_DIR` | `/opt/hawser-stacks` | Katalog stacków montowany do Hawsera |
| `SSH_KEYS_FILE` | `ssh_keys.pub` | Opcjonalna ścieżka do pliku z kluczami publicznymi SSH (ścieżki względne liczone od katalogu repozytorium) |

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

Skrypt automatycznie zyskuje domyślne z `env.example`, nadpisania z `.env`, walidację uprawnień oraz tablicę `DEFAULT_SSH_KEYS`.

Domyślne wartości trzymaj w jednym miejscu: każda zmienna jest zdefiniowana wyłącznie w `env.example` (nowe dopisuj tam, nigdy w skrypcie, nawet jeśli dziś korzysta z niej jeden skrypt), a `.env` nadpisuje je automatycznie. Skrypty działają z `set -u`, więc każda zmienna użyta w skrypcie musi być zdefiniowana w `env.example`.

---

## Projekty zewnętrzne

- **pve-microvm**: [github.com/rcarmo/pve-microvm](https://github.com/rcarmo/pve-microvm) · [dokumentacja](https://rcarmo.github.io/projects/pve-microvm/)
- **Hawser**: [github.com/Finsys/hawser](https://github.com/Finsys/hawser)

---

## Licencja

Projekt udostępniany na licencji [MIT](LICENSE).
