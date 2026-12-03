#!/usr/bin/env bash
#
# Ubuntu LXC & microVM Creator (Docker + optional Hawser) — Proxmox
#
# Użycie:  ./ubuntu-creator.sh
# Konfig:  env.example (domyślne wartości) nadpisywany przez .env, oraz ssh_keys.pub;
#          ładuje to lib/config.sh, w samym skrypcie nie ma żadnych domyślnych wartości
#
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

##############################################
# KOLORY
##############################################
C_RED='\033[1;31m'
C_GREEN='\033[1;32m'
C_YELLOW='\033[1;33m'
C_CYAN='\033[1;36m'
C_RESET='\033[0m'
C_BOLD='\033[1m'

##############################################
# STAN GLOBALNY
##############################################
DEFAULT_SSH_KEYS=()   # wypełnia lib/config.sh z ssh_keys.pub
UBUNTU_VERSION=""
INSTANCE_TYPE=""
SSH_KEY_FILE=""
TEMP_MICROVM_ID=""
CTID=""
HOSTNAME=""
PASSWORD=""
FINAL_STORAGE=""
FINAL_DISK_SIZE=""
FINAL_IP=""
FINAL_CIDR=""
FINAL_GW=""
FINAL_VLAN=""
FINAL_BRIDGE=""
FINAL_DNS=""
INSTALL_DOCKER=""
INSTALL_HAWSER="n"
TEMPLATE_VOLID=""

##############################################
# PAKIETY BAZOWE GOŚCIA
##############################################
# Potrzebne samemu skryptowi; dodatkowe przychodzą z DEFAULT_EXTRA_PACKAGES
BASE_REQUIRED_PACKAGES=(ca-certificates curl gnupg lsb-release apt-transport-https openssh-server tzdata)

##############################################
# UI
##############################################
header_info() {
  clear 2>/dev/null || true
  cat <<"EOF_BANNER"
                                          _
 _ ____   _____        ___ _ __ ___  __ _| |_ ___  _ __ ___
| '_ \ \ / / _ \_____ / __| '__/ _ \/ _` | __/ _ \| '__/ __|
| |_) \ V /  __/_____| (__| | |  __/ (_| | || (_) | |  \__ \
| .__/ \_/ \___|      \___|_|  \___|\__,_|\__\___/|_|  |___/
|_|
   Ubuntu LXC / microVM creator (Docker + optional Hawser)
EOF_BANNER
}

msg_info()  { echo -e "${C_YELLOW}⏳ ${1}${C_RESET}"; }
msg_ok()    { echo -e "${C_GREEN}✔️  ${1}${C_RESET}"; }
msg_warn()  { echo -e "${C_YELLOW}⚠️  ${1}${C_RESET}"; }
msg_error() { echo -e "${C_RED}✖️  ${1}${C_RESET}"; }

cleanup() {
  if [[ -n "${SSH_KEY_FILE:-}" && -f "$SSH_KEY_FILE" ]]; then
    rm -f "$SSH_KEY_FILE"
  fi
  if [[ -n "${TEMP_MICROVM_ID:-}" ]]; then
    qm destroy "$TEMP_MICROVM_ID" --purge >/dev/null 2>&1 || true
  fi
}
trap cleanup EXIT

if [[ -f "${SCRIPT_DIR}/lib/config.sh" ]]; then
  # shellcheck source=lib/config.sh
  source "${SCRIPT_DIR}/lib/config.sh"
fi

##############################################
# PREFLIGHT (host Proxmox)
##############################################
require_root() {
  if [[ "${EUID}" -ne 0 ]]; then
    msg_error "Uruchom jako root na hoście Proxmox."
    exit 1
  fi
}

require_base_commands() {
  local missing=0 cmd
  for cmd in pvesh ip ping awk sort base64 perl; do
    if ! command -v "$cmd" >/dev/null 2>&1; then
      msg_error "Brakuje komendy: $cmd (to host Proxmox?)"
      missing=1
    fi
  done
  [[ "$missing" -eq 0 ]] || exit 1
}

require_mode_commands() {
  local missing=0 cmd
  local -a cmds=()

  if [[ "$INSTANCE_TYPE" == "lxc" ]]; then
    cmds=(pct pveam)
  else
    cmds=(qm pve-microvm-template python3)
  fi

  for cmd in "${cmds[@]}"; do
    if ! command -v "$cmd" >/dev/null 2>&1; then
      msg_error "Brakuje komendy dla trybu $INSTANCE_TYPE: $cmd"
      missing=1
    fi
  done
  [[ "$missing" -eq 0 ]] || exit 1
}

id_exists() {
  local id="$1"
  compgen -G "/etc/pve/nodes/*/lxc/${id}.conf" >/dev/null && return 0
  compgen -G "/etc/pve/nodes/*/qemu-server/${id}.conf" >/dev/null && return 0
  [[ -f "/etc/pve/lxc/${id}.conf" || -f "/etc/pve/qemu-server/${id}.conf" ]] && return 0
  return 1
}

check_bridge_exists() {
  local bridge="$1"
  if ! ip link show "$bridge" >/dev/null 2>&1; then
    msg_error "Bridge $bridge nie istnieje. Dostępne:"
    ip -br link
    exit 1
  fi

  if [[ -n "${FINAL_VLAN:-}" ]] && [[ -f "/sys/class/net/${bridge}/bridge/vlan_filtering" ]]; then
    if [[ "$(cat "/sys/class/net/${bridge}/bridge/vlan_filtering")" != "1" ]]; then
      msg_warn "Bridge $bridge NIE ma włączonego vlan_filtering (bridge-vlan-aware yes) — ruch z VLAN tag $FINAL_VLAN może nie przechodzić!"
    fi
  fi
}

check_storage_supports() {
  local storage="$1"
  local req_content="$2"
  perl - "$storage" "$req_content" <<'PERLCHECK'
use strict;
use warnings;
use PVE::Storage;
my ($store, $req) = @ARGV;
my $cfg = PVE::Storage::config();
my $scfg = eval { PVE::Storage::storage_check_enabled($cfg, $store) };
die "Storage '$store' nie istnieje lub jest wyłączony.\n" if $@ || !$scfg;
die "Storage '$store' nie obsługuje typu '$req'.\n" unless $scfg->{content}->{$req};
my $info = PVE::Storage::storage_info($cfg, $req)->{$store};
die "Storage '$store' nie jest aktywny na tym nodzie.\n" unless $info && $info->{enabled} && $info->{active};
PERLCHECK
}

list_eligible_storages() {
  local req_content="$1"
  perl - "$req_content" <<'PERLLIST'
use strict;
use warnings;
use PVE::Storage;
my $req = shift;
my $cfg = PVE::Storage::config();
my $info = PVE::Storage::storage_info($cfg, $req);
for my $store (sort keys %$info) {
    my $s = $info->{$store};
    next unless $s->{enabled} && $s->{active};
    my $avail_gb = defined($s->{avail}) ? sprintf("%.1f GiB", $s->{avail} / (1024**3)) : "?";
    my $type = $s->{type} // "?";
    print "$store|$type|$avail_gb\n";
}
PERLLIST
}

select_storage() {
  local req_content="$1"
  local prompt_label="$2"
  local default_store="$3"
  local result_var="${4:-FINAL_STORAGE}"  # nazwa zmiennej globalnej, do której trafia wybór
  local -a rows=() names=()
  local line idx=1 choice chosen=""

  while IFS= read -r line; do
    [[ -n "$line" ]] && rows+=("$line")
  done < <(list_eligible_storages "$req_content")

  if [[ ${#rows[@]} -eq 0 ]]; then
    msg_error "Brak aktywnego storage obsługującego '$req_content'."
    exit 1
  fi

  # Domyślny storage spoza listy (nie ma go na tym hoście) — zaznacz pierwszy z listy jako domyślny
  local default_valid=0
  for line in "${rows[@]}"; do
    if [[ "${line%%|*}" == "$default_store" ]]; then
      default_valid=1
    fi
  done
  if [[ "$default_valid" -eq 0 ]]; then
    default_store="${rows[0]%%|*}"
  fi

  echo ""
  echo -e "${C_CYAN}${prompt_label} (obsługujące '${req_content}'):${C_RESET}"
  for line in "${rows[@]}"; do
    IFS='|' read -r s_name s_type s_avail <<< "$line"
    names+=("$s_name")
    if [[ "$s_name" == "$default_store" ]]; then
      echo "  ${idx}) ${s_name} (${s_type}, wolne: ${s_avail}) [domyślny]"
    else
      echo "  ${idx}) ${s_name} (${s_type}, wolne: ${s_avail})"
    fi
    idx=$((idx + 1))
  done

  read -rp "Wybierz numer lub nazwę [$default_store]: " choice
  choice=${choice:-$default_store}

  if [[ "$choice" =~ ^[0-9]+$ ]]; then
    if (( 10#$choice >= 1 && 10#$choice <= ${#names[@]} )); then
      chosen="${names[$((10#$choice - 1))]}"
    else
      msg_error "Nieprawidłowy numer storage: $choice"
      exit 1
    fi
  else
    chosen="$choice"
  fi

  if ! check_storage_supports "$chosen" "$req_content"; then
    exit 1
  fi

  printf -v "$result_var" '%s' "$chosen"
}

is_valid_ipv4() {
  local value="$1"
  local octet
  local -a octets=()

  [[ "$value" =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]] || return 1
  IFS='.' read -r -a octets <<< "$value"
  [[ "${#octets[@]}" -eq 4 ]] || return 1

  for octet in "${octets[@]}"; do
    [[ "$octet" =~ ^(0|[1-9][0-9]{0,2})$ ]] || return 1
    (( 10#$octet <= 255 )) || return 1
  done
}

is_valid_hostname() {
  local h="$1"
  (( ${#h} >= 1 && ${#h} <= 63 )) || return 1
  [[ "$h" =~ ^[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?(\.[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?)*$ ]]
}

is_valid_ubuntu_version() {
  [[ "$1" =~ ^[0-9]{2}\.[0-9]{2}$ ]]
}

validate_env_defaults() {
  if [[ ! "$DEFAULT_CORES" =~ ^[0-9]+$ ]] || (( 10#$DEFAULT_CORES < 1 )); then
    msg_error "DEFAULT_CORES w .env musi być dodatnią liczbą całkowitą (jest: '$DEFAULT_CORES')."
    exit 1
  fi
  DEFAULT_CORES=$((10#$DEFAULT_CORES))

  if [[ ! "$DEFAULT_RAM" =~ ^[0-9]+$ ]] || (( 10#$DEFAULT_RAM < 128 )); then
    msg_error "DEFAULT_RAM w .env musi być liczbą całkowitą w MB >= 128 (jest: '$DEFAULT_RAM')."
    exit 1
  fi
  DEFAULT_RAM=$((10#$DEFAULT_RAM))

  if [[ ! "$DEFAULT_SWAP" =~ ^[0-9]+$ ]]; then
    msg_error "DEFAULT_SWAP w .env musi być nieujemną liczbą całkowitą w MB (jest: '$DEFAULT_SWAP')."
    exit 1
  fi
  DEFAULT_SWAP=$((10#$DEFAULT_SWAP))

  if [[ "$DEFAULT_UNPRIVILEGED" != "0" && "$DEFAULT_UNPRIVILEGED" != "1" ]]; then
    msg_error "DEFAULT_UNPRIVILEGED w .env musi wynosić 0 albo 1 (jest: '$DEFAULT_UNPRIVILEGED')."
    exit 1
  fi

  if [[ "$DEFAULT_ONBOOT" != "0" && "$DEFAULT_ONBOOT" != "1" ]]; then
    msg_error "DEFAULT_ONBOOT w .env musi wynosić 0 albo 1 (jest: '$DEFAULT_ONBOOT')."
    exit 1
  fi

  # Strefa czasowa: najpierw składnia (żadnych ścieżek), potem — jeśli host ma tzdata — czy taka strefa istnieje
  if [[ ! "$DEFAULT_TIMEZONE" =~ ^[A-Za-z0-9_+,-]+(/[A-Za-z0-9_+,-]+){0,2}$ ]]; then
    msg_error "DEFAULT_TIMEZONE w .env musi być nazwą strefy, np. UTC albo Europe/Paris (jest: '$DEFAULT_TIMEZONE')."
    exit 1
  fi
  if [[ -d /usr/share/zoneinfo && ! -e "/usr/share/zoneinfo/${DEFAULT_TIMEZONE}" ]]; then
    msg_error "DEFAULT_TIMEZONE w .env nie jest znaną strefą czasową: '$DEFAULT_TIMEZONE' (lista: ls -R /usr/share/zoneinfo)."
    exit 1
  fi

  local pkg
  for pkg in $DEFAULT_EXTRA_PACKAGES; do  # celowo bez cudzysłowów: lista nazw oddzielonych spacjami
    if [[ ! "$pkg" =~ ^[a-z0-9][a-z0-9.+:-]*$ ]]; then
      msg_error "Nieprawidłowa nazwa pakietu w DEFAULT_EXTRA_PACKAGES: '$pkg'"
      exit 1
    fi
  done

  if ! is_valid_ubuntu_version "$DEFAULT_UBUNTU_VERSION"; then
    msg_error "DEFAULT_UBUNTU_VERSION w .env musi mieć format RR.MM, czyli rok i miesiąc jak w nazwie wydania (jest: '$DEFAULT_UBUNTU_VERSION')."
    exit 1
  fi
}

validate_network_input() {
  if ! is_valid_ipv4 "$FINAL_IP"; then
    msg_error "Nieprawidłowy adres IPv4: $FINAL_IP"
    exit 1
  fi
  if ! is_valid_ipv4 "$FINAL_GW"; then
    msg_error "Nieprawidłowa brama IPv4: $FINAL_GW"
    exit 1
  fi
  if ! is_valid_ipv4 "$FINAL_DNS"; then
    msg_error "Nieprawidłowy adres DNS IPv4: $FINAL_DNS"
    exit 1
  fi
  if [[ ! "$FINAL_CIDR" =~ ^[0-9]{1,2}$ ]] || (( 10#$FINAL_CIDR < 1 || 10#$FINAL_CIDR > 32 )); then
    msg_error "CIDR musi być liczbą z zakresu 1–32."
    exit 1
  fi
  FINAL_CIDR=$((10#$FINAL_CIDR))

  if [[ -z "$FINAL_VLAN" || "$FINAL_VLAN" =~ ^(0|none|NONE)$ ]]; then
    FINAL_VLAN=""
  elif [[ ! "$FINAL_VLAN" =~ ^[0-9]{1,4}$ ]] || (( 10#$FINAL_VLAN < 1 || 10#$FINAL_VLAN > 4094 )); then
    msg_error "VLAN tag musi być liczbą z zakresu 1–4094 albo 0/none (bez VLAN)."
    exit 1
  else
    FINAL_VLAN=$((10#$FINAL_VLAN))
  fi
}

count_ssh_keys() {
  local key count=0
  for key in "${DEFAULT_SSH_KEYS[@]}"; do
    [[ "$key" =~ [^[:space:]] ]] && count=$((count + 1))
  done
  echo "$count"
}

collect_ssh_keys_text() {
  local key out=""
  for key in "${DEFAULT_SSH_KEYS[@]}"; do
    if [[ "$key" =~ [^[:space:]] ]]; then
      out+="${key}"$'\n'
    fi
  done
  printf '%s' "$out"
}

check_ip_hint() {
  local ip="$1" ans
  msg_info "Sprawdzanie, czy IP $ip już odpowiada..."
  if ping -c 1 -W 1 "$ip" >/dev/null 2>&1; then
    msg_warn "$ip odpowiada na ping — możliwy konflikt adresów."
    read -rp "Kontynuować mimo tego? (y/n): " ans
    [[ "$ans" =~ ^[yY]$ ]] || { echo "Anulowano."; exit 0; }
  else
    msg_warn "$ip nie odpowiada na ping (nie gwarantuje to wolnego adresu, ICMP może być blokowane)."
  fi
}

get_valid_nextid() {
  local id
  id=$(pvesh get /cluster/nextid 2>/dev/null || true)
  [[ "$id" =~ ^[0-9]+$ ]] || id=100

  while id_exists "$id"; do
    id=$((id + 1))
  done
  echo "$id"
}

get_free_temp_vmid() {
  local id=90000
  while id_exists "$id" || [[ "$id" == "$CTID" ]]; do
    id=$((id + 1))
  done
  echo "$id"
}

validate_hawser_settings() {
  if [[ -z "$HAWSER_TOKEN" || "$HAWSER_TOKEN" == "WSTAW_TUTAJ_WLASNY_TOKEN" || "$HAWSER_TOKEN" == "klucz" ]]; then
    msg_error "Ustaw własny, mocny HAWSER_TOKEN w pliku .env (np. openssl rand -hex 32)."
    exit 1
  fi

  if [[ ! "$HAWSER_TOKEN" =~ ^[A-Za-z0-9._~-]+$ ]]; then
    msg_error "HAWSER_TOKEN może zawierać tylko litery, cyfry oraz znaki: . _ ~ -"
    exit 1
  fi

  if [[ ! "$HAWSER_PORT" =~ ^[0-9]+$ ]] || (( 10#$HAWSER_PORT < 1 || 10#$HAWSER_PORT > 65535 )); then
    msg_error "HAWSER_PORT musi być liczbą z zakresu 1–65535 (jest: '$HAWSER_PORT')."
    exit 1
  fi
  HAWSER_PORT=$((10#$HAWSER_PORT))
}

##############################################
# ZBIERANIE DANYCH
##############################################
collect_input() {
  local default_id pw2 type_choice default_type_num="1"
  default_id=$(get_valid_nextid)

  [[ "$DEFAULT_INSTANCE_TYPE" == "microvm" ]] && default_type_num="2"

  echo -e "${C_YELLOW}Kreator utworzy Ubuntu (z opcją Docker CE i Hawser).${C_RESET}"
  echo ""
  echo -e "${C_CYAN}Typ instancji:${C_RESET}"
  echo "  1) LXC     (pct — współdzielony kernel hosta)"
  echo "  2) microVM (qm  — izolowany kernel KVM, pve-microvm)"
  read -rp "Wybierz [1/2] [$default_type_num]: " type_choice
  type_choice=${type_choice:-$default_type_num}

  case "$type_choice" in
    1|lxc|LXC)         INSTANCE_TYPE="lxc" ;;
    2|microvm|MICROVM) INSTANCE_TYPE="microvm" ;;
    *) msg_error "Nieprawidłowy wybór: $type_choice (wpisz 1 albo 2)"; exit 1 ;;
  esac

  require_mode_commands

  read -rp "Wersja Ubuntu (RR.MM) [$DEFAULT_UBUNTU_VERSION]: " UBUNTU_VERSION
  UBUNTU_VERSION=${UBUNTU_VERSION:-$DEFAULT_UBUNTU_VERSION}
  if ! is_valid_ubuntu_version "$UBUNTU_VERSION"; then
    msg_error "Wersja Ubuntu musi mieć format RR.MM, czyli rok i miesiąc jak w nazwie wydania (jest: '$UBUNTU_VERSION')."
    exit 1
  fi

  echo ""
  read -rp "ID kontenera/VM [$default_id]: " CTID
  CTID=${CTID:-$default_id}
  if [[ ! "$CTID" =~ ^[0-9]{1,9}$ ]] || (( 10#$CTID < 100 || 10#$CTID > 999999999 )); then
    msg_error "ID musi być liczbą z zakresu 100–999999999."
    exit 1
  fi
  CTID=$((10#$CTID))
  if id_exists "$CTID"; then
    msg_error "ID $CTID już istnieje."
    exit 1
  fi

  read -rp "Hostname [$DEFAULT_HOSTNAME]: " HOSTNAME
  HOSTNAME=${HOSTNAME:-$DEFAULT_HOSTNAME}
  if ! is_valid_hostname "$HOSTNAME"; then
    msg_error "Nieprawidłowy hostname (RFC-1123, maks. 63 znaki): $HOSTNAME"
    exit 1
  fi

  read -rs -p "Hasło roota: " PASSWORD; echo ""
  read -rs -p "Potwierdź hasło: " pw2; echo ""
  [[ "$PASSWORD" == "$pw2" ]] || { msg_error "Hasła się różnią."; exit 1; }
  [[ -n "$PASSWORD" ]]        || { msg_error "Hasło puste."; exit 1; }

  if [[ "$INSTANCE_TYPE" == "lxc" ]]; then
    select_storage "rootdir" "Storage dla rootfs LXC" "$DEFAULT_STORAGE"
    # Domyślny storage szablonów może nie istnieć na tym hoście — wtedy zapytaj, zamiast przerywać
    if ! check_storage_supports "$TEMPLATE_STORAGE" "vztmpl" 2>/dev/null; then
      msg_warn "Storage '$TEMPLATE_STORAGE' nie istnieje, jest nieaktywny lub nie obsługuje 'vztmpl'. Wybierz storage dla szablonów LXC."
      select_storage "vztmpl" "Storage dla szablonów LXC" "local" TEMPLATE_STORAGE
    fi
  else
    select_storage "images" "Storage dla dysku microVM" "$DEFAULT_STORAGE"
  fi

  read -rp "Rozmiar dysku w GiB [${DEFAULT_DISK_SIZE}]: " FINAL_DISK_SIZE
  FINAL_DISK_SIZE=${FINAL_DISK_SIZE:-$DEFAULT_DISK_SIZE}
  FINAL_DISK_SIZE="${FINAL_DISK_SIZE%[gG]}"
  if [[ ! "$FINAL_DISK_SIZE" =~ ^[1-9][0-9]*$ ]]; then
    msg_error "Rozmiar dysku musi być dodatnią liczbą całkowitą w GiB (np. 12)."
    exit 1
  fi

  echo ""
  echo -e "${C_CYAN}Sieć:${C_RESET}"

  local suggested_ip
  if [[ "$CTID" =~ ^[0-9]+$ ]] && (( 10#$CTID > 1 && 10#$CTID < 255 )); then
    suggested_ip="${DEFAULT_NET_BASE}.${CTID}"
  else
    suggested_ip="${DEFAULT_NET_BASE}.100"
  fi

  read -rp "Bridge [$DEFAULT_BRIDGE]: " FINAL_BRIDGE; FINAL_BRIDGE=${FINAL_BRIDGE:-$DEFAULT_BRIDGE}
  read -rp "IP [$suggested_ip]: " FINAL_IP; FINAL_IP=${FINAL_IP:-$suggested_ip}
  read -rp "CIDR [/$DEFAULT_CIDR]: " FINAL_CIDR; FINAL_CIDR=${FINAL_CIDR:-$DEFAULT_CIDR}
  FINAL_CIDR="${FINAL_CIDR#/}"
  read -rp "Gateway [$DEFAULT_GATEWAY]: " FINAL_GW; FINAL_GW=${FINAL_GW:-$DEFAULT_GATEWAY}
  local vlan_default_label="${DEFAULT_VLAN:-none}"
  read -rp "VLAN tag (1-4094 lub 0/none bez VLAN) [$vlan_default_label]: " FINAL_VLAN
  FINAL_VLAN=${FINAL_VLAN:-$DEFAULT_VLAN}
  read -rp "DNS [$DEFAULT_DNS]: " FINAL_DNS; FINAL_DNS=${FINAL_DNS:-$DEFAULT_DNS}

  validate_network_input

  echo ""
  read -rp "Zainstalować Docker CE? (y/n) [y]: " INSTALL_DOCKER
  INSTALL_DOCKER=${INSTALL_DOCKER:-y}
  if [[ ! "$INSTALL_DOCKER" =~ ^[yYnN]$ ]]; then
    msg_error "Wpisz y albo n."
    exit 1
  fi

  if [[ "$INSTALL_DOCKER" =~ ^[yY]$ ]]; then
    read -rp "Zainstalować Hawser? (y/n) [$DEFAULT_INSTALL_HAWSER]: " INSTALL_HAWSER
    INSTALL_HAWSER=${INSTALL_HAWSER:-$DEFAULT_INSTALL_HAWSER}
    if [[ ! "$INSTALL_HAWSER" =~ ^[yYnN]$ ]]; then
      msg_error "Wpisz y albo n."
      exit 1
    fi
    if [[ "$INSTALL_HAWSER" =~ ^[yY]$ ]]; then
      INSTALL_HAWSER="y"
      validate_hawser_settings
    else
      INSTALL_HAWSER="n"
    fi
  else
    INSTALL_HAWSER="n"
  fi

  check_bridge_exists "$FINAL_BRIDGE"
  check_ip_hint "$FINAL_IP"

  show_preview
}

show_preview() {
  echo ""
  echo -e "${C_CYAN}Podsumowanie:${C_RESET}"
  echo " Typ:          $INSTANCE_TYPE"
  echo " ID:           $CTID"
  echo " Hostname:     $HOSTNAME"
  echo " OS:           Ubuntu $UBUNTU_VERSION"
  if [[ -n "$FINAL_VLAN" ]]; then
    echo " Bridge/VLAN:  $FINAL_BRIDGE / tag $FINAL_VLAN"
  else
    echo " Bridge/VLAN:  $FINAL_BRIDGE (bez VLAN)"
  fi
  echo " IP:           $FINAL_IP/$FINAL_CIDR"
  echo " Gateway:      $FINAL_GW"
  echo " DNS:          $FINAL_DNS"
  echo " Strefa:       $DEFAULT_TIMEZONE"
  echo " Storage/Dysk: $FINAL_STORAGE / ${FINAL_DISK_SIZE}G"
  echo " Cores/RAM:    $DEFAULT_CORES / ${DEFAULT_RAM} MB"
  if [[ "$INSTANCE_TYPE" == "lxc" ]]; then
    echo " Szablon:      $TEMPLATE_STORAGE (vztmpl)"
    echo " Swap:         $DEFAULT_SWAP MB"
    echo " Unprivileged: $DEFAULT_UNPRIVILEGED  OnBoot: $DEFAULT_ONBOOT"
  else
    echo " Kernel:       pve-microvm (KVM izolowany, OnBoot: $DEFAULT_ONBOOT)"
    echo " Szablon:      brak (budowa w locie z OCI ubuntu:${UBUNTU_VERSION})"
  fi
  echo " SSH keys:     $(count_ssh_keys) wczytanych"
  if [[ "$(count_ssh_keys)" -eq 0 ]]; then
    msg_warn "Brak klucza SSH. Ponieważ PermitRootLogin ustawiamy na prohibit-password, logowanie root przez SSH nie będzie możliwe."
  fi

  if [[ "$INSTALL_DOCKER" =~ ^[yY]$ ]]; then
    echo " Docker CE:    TAK"
  else
    echo " Docker CE:    NIE (pakiety bazowe: $(base_packages_description))"
  fi

  if [[ "$INSTALL_HAWSER" =~ ^[yY]$ ]]; then
    echo " Hawser:       TAK"
    echo " Agent name:   $HOSTNAME"
    echo " Agent URL:    http://${FINAL_IP}:${HAWSER_PORT} (HTTP, bez TLS)"
    echo " Stack dir:    $HAWSER_STACKS_DIR"
    echo " Token:        zapisany w chronionym pliku .env (nie jest wyświetlany)"
    msg_warn "Połączenie Hawser używa HTTP bez TLS. Ogranicz dostęp do portu ${HAWSER_PORT} do zaufanej sieci/firewalla."
  else
    echo " Hawser:       NIE"
  fi

  echo ""
  local confirm
  read -rp "Utworzyć ${INSTANCE_TYPE}? (y/n): " confirm
  [[ "$confirm" =~ ^[yY]$ ]] || { echo "Anulowano."; exit 0; }
}

##############################################
# ABSTRAKCJA WYKONYWANIA W GOŚCIU (LXC / microVM)
##############################################
guest_exec_bash() {
  local script="$1"
  shift

  if [[ "$INSTANCE_TYPE" == "lxc" ]]; then
    pct exec "$CTID" -- bash -s -- "$@" <<< "$script"
    return $?
  fi

  local script_b64 args_quoted="" arg
  script_b64=$(printf '%s' "$script" | base64 -w0)
  if [[ $# -gt 0 ]]; then
    for arg in "$@"; do
      args_quoted+=" $(printf '%q' "$arg")"
    done
  fi

  local cmd_str="printf '%s' '${script_b64}' | base64 -d | bash -s --${args_quoted}"
  local raw_json
  if ! raw_json=$(qm guest exec "$CTID" --timeout 600 -- bash -c "$cmd_str"); then
    return 1
  fi

  python3 -c '
import json, sys
raw = sys.stdin.read()
try:
    data = json.loads(raw)
except Exception as e:
    sys.stderr.write(f"Nieprawidłowy JSON z qm guest exec: {e}\n{raw}\n")
    sys.exit(1)
out = data.get("out-data", "")
err = data.get("err-data", "")
if out:
    sys.stdout.write(out)
    if not out.endswith("\n"):
        sys.stdout.write("\n")
if err:
    sys.stderr.write(err)
    if not err.endswith("\n"):
        sys.stderr.write("\n")
if not data.get("exited", 0):
    sys.stderr.write("Polecenie w gościu nie zakończyło się poprawnie (timeout lub przerwanie)\n")
    sys.exit(124)
sys.exit(int(data.get("exitcode", 0)))
' <<< "$raw_json"
}

##############################################
# TRYB LXC
##############################################
get_lxc_template() {
  msg_info "Szukam szablonu Ubuntu $UBUNTU_VERSION na $TEMPLATE_STORAGE..."
  # Wzorzec budowany z wersji: index() porównuje dosłownie, więc jedna wersja nie łapie szablonu innej
  TEMPLATE_VOLID=$(pveam list "$TEMPLATE_STORAGE" 2>/dev/null \
    | awk -v ver="$UBUNTU_VERSION" 'index($1, "/ubuntu-" ver) && /amd64.*tar/ {print $1}' | sort -V | tail -n1 || true)

  if [[ -z "$TEMPLATE_VOLID" ]]; then
    msg_info "Brak lokalnego szablonu — aktualizuję listę pveam..."
    pveam update >/dev/null

    local name
    name=$(pveam available --section system \
      | awk -v ver="$UBUNTU_VERSION" 'index($2, "ubuntu-" ver) == 1 && /amd64.*tar/ {print $2}' | sort -V | tail -n1 || true)

    if [[ -z "$name" ]]; then
      msg_error "Nie znaleziono szablonu Ubuntu $UBUNTU_VERSION. Ręcznie:"
      echo "  pveam update && pveam available --section system | grep ubuntu-$UBUNTU_VERSION"
      exit 1
    fi

    msg_info "Pobieram: $name"
    pveam download "$TEMPLATE_STORAGE" "$name" >/dev/null
    TEMPLATE_VOLID="${TEMPLATE_STORAGE}:vztmpl/${name}"
  fi
  msg_ok "Szablon: $TEMPLATE_VOLID"
}

create_lxc_container() {
  get_lxc_template
  msg_info "Tworzenie kontenera LXC $CTID..."

  local net0 keys_text
  net0="name=eth0,bridge=${FINAL_BRIDGE},ip=${FINAL_IP}/${FINAL_CIDR},gw=${FINAL_GW},type=veth"
  if [[ -n "$FINAL_VLAN" ]]; then
    net0="${net0},tag=${FINAL_VLAN}"
  fi

  local -a LXC_ARGS=(
    create "$CTID" "$TEMPLATE_VOLID"
    --arch amd64
    --ostype ubuntu
    --hostname "$HOSTNAME"
    --cores "$DEFAULT_CORES"
    --memory "$DEFAULT_RAM"
    --swap "$DEFAULT_SWAP"
    --rootfs "${FINAL_STORAGE}:${FINAL_DISK_SIZE}"
    --password "$PASSWORD"
    --net0 "$net0"
    --nameserver "$FINAL_DNS"
    --features nesting=1,keyctl=1
    --unprivileged "$DEFAULT_UNPRIVILEGED"
    --onboot "$DEFAULT_ONBOOT"
    --start 0
  )

  keys_text=$(collect_ssh_keys_text)
  if [[ -n "$keys_text" ]]; then
    SSH_KEY_FILE=$(mktemp "/tmp/lxc_ssh_key_${CTID}.XXXXXX.pub")
    printf '%s\n' "$keys_text" > "$SSH_KEY_FILE"
    LXC_ARGS+=(--ssh-public-keys "$SSH_KEY_FILE")
  else
    msg_warn "Brak kluczy SSH — kontener bez dostępu SSH po kluczu."
  fi

  pct "${LXC_ARGS[@]}"
  PASSWORD=""

  if [[ "$INSTALL_DOCKER" =~ ^[yY]$ ]]; then
    msg_info "Konfiguracja AppArmor dla Dockera w LXC..."
    local ct_conf="/etc/pve/lxc/${CTID}.conf"
    if ! grep -qxF "lxc.apparmor.profile: unconfined" "$ct_conf"; then
      printf '\n# AppArmor relax dla Dockera w LXC\nlxc.apparmor.profile: unconfined\n' >> "$ct_conf"
    fi
    if ! grep -qxF "lxc.mount.entry: /dev/null sys/module/apparmor/parameters/enabled none bind 0 0" "$ct_conf"; then
      printf '%s\n' "lxc.mount.entry: /dev/null sys/module/apparmor/parameters/enabled none bind 0 0" >> "$ct_conf"
    fi
    msg_ok "AppArmor skonfigurowany"
  fi

  msg_ok "Kontener LXC $CTID utworzony"
}

start_lxc_container() {
  msg_info "Uruchamianie LXC $CTID..."
  pct start "$CTID"

  msg_info "Czekanie na sieć w LXC..."
  local timeout=90
  while [[ "$timeout" -gt 0 ]]; do
    if pct exec "$CTID" -- bash -c "ip -4 addr show eth0 2>/dev/null | grep -q 'inet '" 2>/dev/null; then
      msg_ok "Interfejs eth0 ma adres IPv4"
      return 0
    fi
    sleep 2
    timeout=$((timeout - 2))
  done

  msg_error "Timeout: kontener nie uzyskał adresu IPv4."
  pct exec "$CTID" -- ip addr 2>/dev/null || true
  pct exec "$CTID" -- ip route 2>/dev/null || true
  exit 1
}

##############################################
# TRYB microVM (budowa w locie bez stałego szablonu)
##############################################
create_microvm_instance() {
  TEMP_MICROVM_ID=$(get_free_temp_vmid)
  msg_info "Budowanie obrazu bazowego microVM (ubuntu:${UBUNTU_VERSION}) w locie [temp ID: $TEMP_MICROVM_ID]..."

  local tmp_name="${HOSTNAME:0:59}"
  while [[ "$tmp_name" == *- || "$tmp_name" == *. ]]; do
    tmp_name="${tmp_name%?}"
  done
  tmp_name="${tmp_name:-microvm}-tmp"

  pve-microvm-template \
    --trust-image \
    --image "ubuntu:${UBUNTU_VERSION}" \
    --vmid "$TEMP_MICROVM_ID" \
    --name "$tmp_name" \
    --storage "$FINAL_STORAGE" \
    --disk-size "${FINAL_DISK_SIZE}G" \
    --memory "$DEFAULT_RAM" \
    --cores "$DEFAULT_CORES" \
    --bridge "$FINAL_BRIDGE" \
    --profile standard

  msg_info "Tworzenie docelowego microVM $CTID i usuwanie bufora..."
  qm clone "$TEMP_MICROVM_ID" "$CTID" --name "$HOSTNAME" --full
  qm destroy "$TEMP_MICROVM_ID" --purge
  TEMP_MICROVM_ID=""

  local vm_net0="virtio,bridge=${FINAL_BRIDGE}"
  if [[ -n "$FINAL_VLAN" ]]; then
    vm_net0="${vm_net0},tag=${FINAL_VLAN}"
  fi

  qm set "$CTID" \
    --net0 "$vm_net0" \
    --onboot "$DEFAULT_ONBOOT" \
    --boot order=scsi0 \
    --tags microvm \
    --description "Ubuntu ${UBUNTU_VERSION} microVM (utworzono skryptem)"

  msg_ok "microVM $CTID utworzony"
}

start_and_bootstrap_microvm() {
  msg_info "Uruchamianie microVM $CTID..."
  qm start "$CTID"

  msg_info "Czekanie na QEMU Guest Agent (/dev/vport1p1)..."
  local timeout=90
  local agent_ready=0
  while [[ "$timeout" -gt 0 ]]; do
    if qm agent "$CTID" ping >/dev/null 2>&1; then
      agent_ready=1
      break
    fi
    sleep 2
    timeout=$((timeout - 2))
  done

  if [[ "$agent_ready" -ne 1 ]]; then
    msg_error "Timeout: qemu-guest-agent w microVM $CTID nie odpowiada."
    exit 1
  fi
  msg_ok "QEMU Guest Agent odpowiada"

  msg_info "Konfiguracja sieci statycznej, /etc/hosts, hasła, kluczy SSH i tożsamości microVM..."
  local pw_b64 keys_text keys_b64=""
  pw_b64=$(printf '%s' "$PASSWORD" | base64 -w0)
  PASSWORD=""
  keys_text=$(collect_ssh_keys_text)
  if [[ -n "$keys_text" ]]; then
    keys_b64=$(printf '%s\n' "$keys_text" | base64 -w0)
  fi

  local bootstrap_script
  bootstrap_script=$(cat <<'EOF_BOOT'
set -euo pipefail

HOSTNAME_VAL="$1"
IP_CIDR="$2"
GW_VAL="$3"
DNS_VAL="$4"
PW_B64="$5"
KEYS_B64="$6"

# 1. Najpierw zaczekaj, gdyby apt/dpkg już zdążył wystartować (np. po szybkim DHCP), potem zablokuj microvm-setup.service
for _ in $(seq 1 60); do
  grep -Eqx 'apt|apt-get|dpkg' /proc/[0-9]*/comm 2>/dev/null || break
  sleep 2
done
touch /etc/microvm-setup-done
systemctl mask microvm-setup.service 2>/dev/null || true
systemctl stop microvm-setup.service 2>/dev/null || true

# 2. Hostname i /etc/hosts (obrazy OCI nie mają domyślnie wpisu localhost)
hostnamectl set-hostname "$HOSTNAME_VAL" 2>/dev/null || echo "$HOSTNAME_VAL" > /etc/hostname
if ! grep -Eq '^127\.0\.0\.1[[:space:]]+.*\blocalhost\b' /etc/hosts 2>/dev/null; then
  printf '127.0.0.1\tlocalhost\n' >> /etc/hosts
fi
if grep -q '^127\.0\.1\.1' /etc/hosts 2>/dev/null; then
  sed -i "s/^127\.0\.1\.1.*/127.0.1.1\t${HOSTNAME_VAL}/" /etc/hosts
else
  printf '127.0.1.1\t%s\n' "$HOSTNAME_VAL" >> /etc/hosts
fi
if ! grep -Eq '^::1[[:space:]]+.*\blocalhost\b' /etc/hosts 2>/dev/null; then
  printf '::1\t\tlocalhost ip6-localhost ip6-loopback\n' >> /etc/hosts
fi

# 3. Unikalny machine-id i klucze hosta SSH
rm -f /etc/machine-id
systemd-machine-id-setup >/dev/null 2>&1 || true
rm -f /etc/ssh/ssh_host_*
ssh-keygen -A

# 4. Wyłącz cloud-init, jeśli istnieje w obrazie
if [[ -d /etc/cloud ]]; then
  touch /etc/cloud/cloud-init.disabled
fi

# 5. Statyczna sieć (Name=eth* en*, żeby nie łapać veth* Dockera)
cat > /etc/microvm-static-net <<EOF_NET
ADDRESS=${IP_CIDR}
GATEWAY=${GW_VAL}
DNS=${DNS_VAL}
EOF_NET

mkdir -p /etc/systemd/network
cat > /etc/systemd/network/10-static.network <<EOF_NETD
[Match]
Name=eth* en*

[Network]
DHCP=no
Address=${IP_CIDR}
Gateway=${GW_VAL}
DNS=${DNS_VAL}
EOF_NETD
rm -f /etc/systemd/network/20-microvm-dhcp.network

systemctl restart systemd-networkd
if systemctl list-unit-files systemd-resolved.service >/dev/null 2>&1 \
  && systemctl is-enabled --quiet systemd-resolved 2>/dev/null \
  && [[ -L /etc/resolv.conf ]]; then
  systemctl restart systemd-resolved || true
else
  rm -f /etc/resolv.conf
  printf 'nameserver %s\n' "$DNS_VAL" > /etc/resolv.conf
fi

# 6. Hasło roota
PW_RAW=$(printf '%s' "$PW_B64" | base64 -d)
printf 'root:%s\n' "$PW_RAW" | chpasswd
unset PW_RAW

# 7. Klucze SSH roota
if [[ -n "$KEYS_B64" ]]; then
  KEYS_RAW=$(printf '%s' "$KEYS_B64" | base64 -d)
  if [[ -n "$KEYS_RAW" ]]; then
    install -d -o root -g root -m 0700 /root/.ssh
    printf '%s\n' "$KEYS_RAW" > /root/.ssh/authorized_keys
    chown root:root /root/.ssh/authorized_keys
    chmod 0600 /root/.ssh/authorized_keys
  fi
fi
EOF_BOOT
)

  guest_exec_bash "$bootstrap_script" \
    "$HOSTNAME" \
    "${FINAL_IP}/${FINAL_CIDR}" \
    "$FINAL_GW" \
    "$FINAL_DNS" \
    "$pw_b64" \
    "$keys_b64"

  msg_info "Weryfikacja interfejsu sieciowego w microVM..."
  local net_timeout=45
  while [[ "$net_timeout" -gt 0 ]]; do
    if guest_exec_bash "ip -4 addr show | grep -qF 'inet ${FINAL_IP}/${FINAL_CIDR}'" >/dev/null 2>&1; then
      msg_ok "Interfejs sieciowy ma adres ${FINAL_IP}/${FINAL_CIDR}"
      return 0
    fi
    sleep 2
    net_timeout=$((net_timeout - 2))
  done

  msg_error "Timeout: microVM nie podniósł adresu ${FINAL_IP}/${FINAL_CIDR}."
  guest_exec_bash "ip -br addr; ip route" || true
  exit 1
}

##############################################
# WSPÓLNY SETUP BAZOWY (LXC i microVM)
##############################################
# Opis pakietów bazowych do komunikatów: potrzebne skryptowi plus DEFAULT_EXTRA_PACKAGES
base_packages_description() {
  printf '%s' "${BASE_REQUIRED_PACKAGES[*]}${DEFAULT_EXTRA_PACKAGES:+ $DEFAULT_EXTRA_PACKAGES}"
}

install_base_pkgs() {
  local -a packages=("${BASE_REQUIRED_PACKAGES[@]}")
  local -a extra_pkgs=()
  read -r -a extra_pkgs <<< "$DEFAULT_EXTRA_PACKAGES"
  packages+=("${extra_pkgs[@]}" "$@")

  local base_script
  base_script=$(cat <<'EOF_BASE'
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive

TIMEZONE_VAL="$1"
shift

for _ in $(seq 1 60); do
  grep -Eqx 'apt|apt-get|dpkg|unattended-upgr' /proc/[0-9]*/comm 2>/dev/null || break
  sleep 2
done

apt-get -o DPkg::Lock::Timeout=120 update -y
apt-get -o DPkg::Lock::Timeout=120 install -y "$@"

# Strefa czasowa z DEFAULT_TIMEZONE (sprawdzana na hoście; tutaj weryfikujemy, bo tzdata jest w gościu)
if [[ -e "/usr/share/zoneinfo/${TIMEZONE_VAL}" ]]; then
  timedatectl set-timezone "$TIMEZONE_VAL" || ln -sf "/usr/share/zoneinfo/${TIMEZONE_VAL}" /etc/localtime
else
  echo "OSTRZEŻENIE: nieznana strefa czasowa '${TIMEZONE_VAL}' (DEFAULT_TIMEZONE) - zostawiam domyślną" >&2
fi
timedatectl set-ntp true 2>/dev/null || true

# Bezpieczne ustawienie PermitRootLogin wygrywające z innymi drop-inami w Ubuntu
mkdir -p /etc/ssh/sshd_config.d
cat > /etc/ssh/sshd_config.d/00-root-login.conf <<'EOF_SSH'
PermitRootLogin prohibit-password
PubkeyAuthentication yes
EOF_SSH

if grep -q "^#PermitRootLogin" /etc/ssh/sshd_config; then
  sed -i "s/^#PermitRootLogin.*/PermitRootLogin prohibit-password/" /etc/ssh/sshd_config
elif grep -q "^PermitRootLogin" /etc/ssh/sshd_config; then
  sed -i "s/^PermitRootLogin.*/PermitRootLogin prohibit-password/" /etc/ssh/sshd_config
fi

mkdir -p /run/sshd
sshd -t
systemctl enable --now ssh
systemctl restart ssh
EOF_BASE
)

  guest_exec_bash "$base_script" "$DEFAULT_TIMEZONE" "${packages[@]}"
}

install_aliases() {
  local aliases_script
  aliases_script=$(cat <<'EOF_ALIAS_WRAP'
set -euo pipefail
if ! grep -q "upgrade()" /root/.bashrc 2>/dev/null; then
  cat >> /root/.bashrc <<'ALIASES'

# Kompleksowa aktualizacja systemu (funkcja dla roota).
upgrade() {
    echo "=== Aktualizacja list pakietów ==="
    apt update

    echo "=== Aktualizacja systemu ==="
    apt full-upgrade -y

    echo "=== Usuwanie niepotrzebnych pakietów ==="
    apt-get autoremove --purge -y

    echo "=== Czyszczenie cache APT ==="
    apt-get clean

    echo "=== Czyszczenie dzienników systemowych ==="
    journalctl --vacuum-time=7d

    echo "=== Aktualizacja zakończona ==="
}
ALIASES
fi
EOF_ALIAS_WRAP
)

  guest_exec_bash "$aliases_script"
}

install_docker() {
  msg_info "Instalacja Docker CE (oraz pakietów bazowych)..."

  if [[ "$INSTANCE_TYPE" == "microvm" ]]; then
    install_base_pkgs apparmor apparmor-utils
  else
    install_base_pkgs
  fi
  install_aliases

  local docker_script
  docker_script=$(cat <<'EOF_DOCKER_SETUP'
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive

INSTANCE_TYPE="$1"

install -m 0755 -d /etc/apt/keyrings
curl -fsSL https://download.docker.com/linux/ubuntu/gpg -o /etc/apt/keyrings/docker.asc
chmod a+r /etc/apt/keyrings/docker.asc

tee /etc/apt/sources.list.d/docker.sources > /dev/null <<EOF_DOCKER
Types: deb
URIs: https://download.docker.com/linux/ubuntu
Suites: $(. /etc/os-release && echo "${UBUNTU_CODENAME:-$VERSION_CODENAME}")
Components: stable
Architectures: $(dpkg --print-architecture)
Signed-By: /etc/apt/keyrings/docker.asc
EOF_DOCKER

apt-get -o DPkg::Lock::Timeout=120 update -y
apt-get -o DPkg::Lock::Timeout=120 install -y \
  docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin

if [[ "$INSTANCE_TYPE" == "microvm" ]]; then
  systemctl enable --now apparmor || true
fi

systemctl enable --now docker
EOF_DOCKER_SETUP
)

  guest_exec_bash "$docker_script" "$INSTANCE_TYPE"
  msg_ok "Docker CE zainstalowany"
}

install_hawser() {
  msg_info "Instalacja Hawser..."

  local env_content compose_content env_b64 compose_b64
  env_content=$(printf 'HAWSER_TOKEN=%s\n' "$HAWSER_TOKEN")

  compose_content=$(cat <<EOF_COMPOSE
services:
  hawser:
    image: ghcr.io/finsys/hawser:latest
    container_name: hawser
    restart: unless-stopped
    network_mode: host

    environment:
      TOKEN: "\${HAWSER_TOKEN:?HAWSER_TOKEN is missing from .env}"
      PORT: "${HAWSER_PORT}"
      STACKS_DIR: "${HAWSER_STACKS_DIR}"
      AGENT_NAME: "${HOSTNAME}"

    volumes:
      - /var/run/docker.sock:/var/run/docker.sock
      - ${HAWSER_STACKS_DIR}:${HAWSER_STACKS_DIR}

    healthcheck:
      test: ["CMD-SHELL", "wget -q --spider http://127.0.0.1:${HAWSER_PORT}/_hawser/health || exit 1"]
      interval: 15s
      timeout: 5s
      retries: 3
      start_period: 10s
EOF_COMPOSE
)

  env_b64=$(printf '%s' "$env_content" | base64 -w0)
  compose_b64=$(printf '%s' "$compose_content" | base64 -w0)

  local hawser_script
  hawser_script=$(cat <<'EOF_HAWSER'
set -euo pipefail
CFG_DIR="$1"
STACKS_DIR="$2"
ENV_B64="$3"
COMPOSE_B64="$4"

install -d -o root -g root -m 0755 "$CFG_DIR" "$STACKS_DIR"
printf '%s' "$ENV_B64" | base64 -d > "$CFG_DIR/.env"
printf '%s' "$COMPOSE_B64" | base64 -d > "$CFG_DIR/compose.yml"
chown root:root "$CFG_DIR/.env" "$CFG_DIR/compose.yml"
chmod 600 "$CFG_DIR/.env"
chmod 644 "$CFG_DIR/compose.yml"
cd "$CFG_DIR"
docker compose pull
docker compose up -d
EOF_HAWSER
)

  guest_exec_bash "$hawser_script" "$HAWSER_CONFIG_DIR" "$HAWSER_STACKS_DIR" "$env_b64" "$compose_b64"

  msg_info "Oczekiwanie na uruchomienie i healthcheck Hawser..."
  local attempt inspect_out="" status="" health=""
  for ((attempt=1; attempt<=45; attempt++)); do
    inspect_out=$(guest_exec_bash "docker inspect hawser --format '{{.State.Status}}|{{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}}' 2>/dev/null || true" 2>/dev/null | tr -d '\r\n' || true)
    status="${inspect_out%%|*}"
    health="${inspect_out#*|}"

    if [[ "$status" == "running" && ( "$health" == "healthy" || "$health" == "none" ) ]]; then
      msg_ok "Hawser uruchomiony (status: $status, health: $health)"
      break
    fi

    if [[ "$status" == "exited" || "$status" == "dead" ]]; then
      msg_error "Hawser zakończył działanie (status: $status). Ostatnie logi:"
      guest_exec_bash "docker logs --tail 80 hawser || true" || true
      return 1
    fi

    if [[ "$health" == "unhealthy" ]]; then
      msg_error "Hawser nie przeszedł healthchecka (status: $status, health: $health). Ostatnie logi:"
      guest_exec_bash "docker logs --tail 80 hawser || true" || true
      return 1
    fi

    sleep 2
  done

  if [[ "$status" != "running" || ( "$health" != "healthy" && "$health" != "none" ) ]]; then
    msg_error "Hawser nie osiągnął stanu healthy w ciągu 90 sekund (status: ${status:-brak}, health: ${health:-brak}). Ostatnie logi:"
    guest_exec_bash "docker logs --tail 80 hawser || true" || true
    return 1
  fi

  msg_ok "Hawser skonfigurowany"
}

install_base() {
  msg_info "Instalacja pakietów bazowych ($(base_packages_description))..."
  install_base_pkgs
  install_aliases
  msg_ok "Pakiety bazowe zainstalowane"
}

verify_container() {
  msg_info "Weryfikacja końcowa..."

  local verify_script
  verify_script=$(cat <<'EOF_VERIFY'
set -euo pipefail
INSTALL_HAWSER="$1"
HAWSER_CFG="$2"

echo "===== KERNEL & OS ====="
uname -r
grep -E '^(PRETTY_NAME)=' /etc/os-release || true

echo
echo "===== IP ====="
ip -br addr

echo
echo "===== SSH ====="
systemctl is-active ssh
if [[ -f /root/.ssh/authorized_keys ]]; then
  echo "authorized_keys lines: $(wc -l < /root/.ssh/authorized_keys)"
else
  echo "authorized_keys: brak"
fi

echo
echo "===== DOCKER ====="
if command -v docker >/dev/null 2>&1; then
  docker --version
  docker compose version
  systemctl is-active docker
  docker info --format 'Storage Driver: {{.Driver}}'
else
  echo "docker nie zainstalowany (tryb base)"
fi

if [[ "$INSTALL_HAWSER" == "y" ]]; then
  echo
  echo "===== HAWSER ====="
  docker compose -f "$HAWSER_CFG/compose.yml" ps
  docker inspect hawser --format "Status: {{.State.Status}} (health: {{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}})"
fi
EOF_VERIFY
)

  guest_exec_bash "$verify_script" "$INSTALL_HAWSER" "$HAWSER_CONFIG_DIR"
  msg_ok "Weryfikacja zakończona"
}

##############################################
# ORCHESTRACJA
##############################################
setup_instance() {
  if [[ "$INSTANCE_TYPE" == "lxc" ]]; then
    create_lxc_container
    start_lxc_container
  else
    create_microvm_instance
    start_and_bootstrap_microvm
  fi

  if [[ "$INSTALL_DOCKER" =~ ^[yY]$ ]]; then
    install_docker
    if [[ "$INSTALL_HAWSER" =~ ^[yY]$ ]]; then
      install_hawser
    fi
  else
    install_base
  fi

  verify_container
}

show_summary() {
  header_info
  echo -e "${C_GREEN}${C_BOLD}SUKCES — $HOSTNAME ($CTID) [${INSTANCE_TYPE}] gotowy.${C_RESET}"
  echo "─────────────────────────────────────────────────────────────"
  echo -e " Typ:         ${C_BOLD}$INSTANCE_TYPE${C_RESET}"
  echo -e " ID:          ${C_BOLD}$CTID${C_RESET}"
  echo -e " Hostname:    ${C_BOLD}$HOSTNAME${C_RESET}"
  echo -e " Storage:     ${C_BOLD}$FINAL_STORAGE (${FINAL_DISK_SIZE}G)${C_RESET}"
  echo -e " IP:          ${C_BOLD}$FINAL_IP/$FINAL_CIDR${C_RESET}"
  if [[ -n "$FINAL_VLAN" ]]; then
    echo -e " Bridge/VLAN: ${C_BOLD}$FINAL_BRIDGE / tag $FINAL_VLAN${C_RESET}"
  else
    echo -e " Bridge/VLAN: ${C_BOLD}$FINAL_BRIDGE (bez VLAN)${C_RESET}"
  fi
  echo -e " Gateway:     ${C_BOLD}$FINAL_GW${C_RESET}"
  echo -e " DNS:         ${C_BOLD}$FINAL_DNS${C_RESET}"
  if [[ "$INSTANCE_TYPE" == "lxc" ]]; then
    echo -e " Konsola:     ${C_CYAN}pct enter $CTID${C_RESET}"
  else
    echo -e " Konsola:     ${C_CYAN}qm terminal $CTID${C_RESET}"
  fi
  if [[ "$(count_ssh_keys)" -gt 0 ]]; then
    echo -e " SSH:         ${C_CYAN}ssh root@$FINAL_IP${C_RESET}"
  else
    echo -e " SSH:         ${C_YELLOW}brak klucza — logowanie root przez SSH wyłączone${C_RESET}"
  fi
  echo -e " SSH keys:    ${C_BOLD}$(count_ssh_keys)${C_RESET} wczytanych"

  if [[ "$INSTALL_DOCKER" =~ ^[yY]$ ]]; then
    echo -e " Docker:      ${C_GREEN}Zainstalowany${C_RESET}"
  else
    echo -e " Docker:      ${C_YELLOW}Pominięty${C_RESET}"
  fi

  if [[ "$INSTALL_HAWSER" =~ ^[yY]$ ]]; then
    echo -e " Hawser:      ${C_GREEN}Uruchomiony${C_RESET}"
    echo -e " Agent name:  ${C_BOLD}$HOSTNAME${C_RESET}"
    echo -e " Agent URL:   ${C_CYAN}http://${FINAL_IP}:${HAWSER_PORT}${C_RESET} (HTTP, bez TLS)"
    echo -e " Stack dir:   ${C_BOLD}$HAWSER_STACKS_DIR${C_RESET}"
  else
    echo -e " Hawser:      ${C_YELLOW}Pominięty${C_RESET}"
  fi

  echo "─────────────────────────────────────────────────────────────"
}

##############################################
# MAIN
##############################################
main() {
  header_info
  require_root
  require_base_commands
  if ! declare -F load_repo_config >/dev/null 2>&1; then
    msg_error "Brak ${SCRIPT_DIR}/lib/config.sh — skrypt musi leżeć w katalogu repozytorium."
    exit 1
  fi
  load_repo_config "$SCRIPT_DIR"
  validate_env_defaults
  collect_input
  setup_instance
  show_summary
}

main "$@"
