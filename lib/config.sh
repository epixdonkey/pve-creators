#!/usr/bin/env bash
# Wspólny loader konfiguracji dla skryptów Proxmox w repozytorium.
# Kolejność ładowania (ostatnia wygrywa): env.example (domyślne projektu) -> .env (nadpisania i sekrety),
# potem klucze publiczne SSH.

_cfg_warn() {
  if declare -F msg_warn >/dev/null 2>&1; then
    msg_warn "$1"
  else
    echo "WARNING: $1" >&2
  fi
}

_cfg_error() {
  if declare -F msg_error >/dev/null 2>&1; then
    msg_error "$1"
  else
    echo "ERROR: $1" >&2
  fi
}

load_repo_config() {
  local base_dir="$1"
  local defaults_file="${base_dir}/env.example"
  local env_file="${base_dir}/.env"

  # 1. Domyślne wartości projektu: jedyne miejsce, gdzie są zdefiniowane
  if [[ -f "$defaults_file" ]]; then
    # shellcheck disable=SC1090
    source "$defaults_file"
  else
    _cfg_error "Brak pliku z domyślnymi wartościami: $defaults_file (skrypt musi leżeć w katalogu repozytorium)."
    exit 1
  fi

  # 2. Lokalne nadpisania i sekrety: wystarczą same zmieniane wartości
  if [[ -f "$env_file" ]]; then
    local perms
    perms=$(stat -c '%a' "$env_file" 2>/dev/null || echo "")
    if [[ -n "$perms" && "$perms" != "600" && "$perms" != "400" ]]; then
      _cfg_warn "Plik $env_file ma uprawnienia $perms — zalecane: chmod 600 $env_file"
    fi
    # shellcheck disable=SC1090
    source "$env_file"
  else
    _cfg_warn "Brak $env_file — używam domyślnych wartości z env.example (nadpisania: skopiuj env.example -> .env, chmod 600 .env)."
  fi

  # 3. Klucze publiczne SSH
  DEFAULT_SSH_KEYS=()
  local keys_file="${SSH_KEYS_FILE:-${base_dir}/ssh_keys.pub}"
  if [[ "$keys_file" != /* ]]; then
    keys_file="${base_dir}/${keys_file}"
  fi

  if [[ -f "$keys_file" ]]; then
    local line
    while IFS= read -r line || [[ -n "$line" ]]; do
      line="${line%$'\r'}"
      [[ "$line" =~ ^[[:space:]]*($|#) ]] && continue
      DEFAULT_SSH_KEYS+=("$line")
    done < "$keys_file"
  else
    _cfg_warn "Brak pliku z kluczami SSH: $keys_file (skopiuj ssh_keys.pub.example -> ssh_keys.pub)."
  fi
}
