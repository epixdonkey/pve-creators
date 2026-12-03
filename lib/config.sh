#!/usr/bin/env bash
# Wspólny loader konfiguracji (.env + ssh_keys.pub) dla skryptów Proxmox w repozytorium.

_cfg_warn() {
  if declare -F msg_warn >/dev/null 2>&1; then
    msg_warn "$1"
  else
    echo "WARNING: $1" >&2
  fi
}

load_repo_config() {
  local base_dir="$1"
  local env_file="${base_dir}/.env"

  if [[ -f "$env_file" ]]; then
    local perms
    perms=$(stat -c '%a' "$env_file" 2>/dev/null || echo "")
    if [[ -n "$perms" && "$perms" != "600" && "$perms" != "400" ]]; then
      _cfg_warn "Plik $env_file ma uprawnienia $perms — zalecane: chmod 600 $env_file"
    fi
    # shellcheck disable=SC1090
    source "$env_file"
  else
    _cfg_warn "Brak $env_file (skopiuj .env.example -> .env). Używam wartości domyślnych."
  fi

  local keys_file="${SSH_KEYS_FILE:-${base_dir}/ssh_keys.pub}"
  if [[ "$keys_file" != /* ]]; then
    keys_file="${base_dir}/${keys_file}"
  fi

  if [[ -f "$keys_file" ]]; then
    local line
    DEFAULT_SSH_KEYS=()
    while IFS= read -r line || [[ -n "$line" ]]; do
      line="${line%$'\r'}"
      [[ "$line" =~ ^[[:space:]]*($|#) ]] && continue
      DEFAULT_SSH_KEYS+=("$line")
    done < "$keys_file"
  else
    _cfg_warn "Brak pliku z kluczami SSH: $keys_file (skopiuj ssh_keys.pub.example -> ssh_keys.pub)."
  fi
}
