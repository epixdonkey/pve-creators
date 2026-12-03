# pve-creators

**English** | [Polski](README.pl.md)

A collection of interactive Bash scripts for quickly provisioning and configuring instances on a **Proxmox VE** host — powered by a single shared configuration (`.env` + `ssh_keys.pub`) across all scripts in the repository.

The main script is **`ubuntu24-creator.sh`**: a unified **Ubuntu 24.04 LTS** creator capable of provisioning either a lightweight **LXC** container or an isolated **microVM** (KVM / `pve-microvm`), with optional **Docker CE** and **[Hawser](https://github.com/Finsys/hawser)** agent (for Dockhand).

> **Note:** Interactive prompts and messages inside `ubuntu24-creator.sh` are currently in Polish.

---

## What does `ubuntu24-creator.sh` do?

- **Two modes in one wizard**:
  - **LXC (`pct`)** — lightweight, unprivileged-by-default Ubuntu 24.04 container (`nesting=1,keyctl=1`) with automatic `vztmpl` template lookup and download via `pveam`.
  - **microVM (`qm` + `pve-microvm`)** — lightweight KVM virtual machine with an isolated kernel, built on the fly from the `ubuntu:24.04` OCI image (the temporary template is automatically removed after cloning, including on failure via `trap cleanup EXIT`).
- **Smart storage selection & network validation**:
  - Lists active Proxmox storages supporting the required content type (`rootdir` / `images`) along with available free space directly via `PVE::Storage`.
  - Validates IPv4 addresses, CIDR (accepts both `24` and `/24`), Gateway, DNS, RFC-1123 hostnames, and optional VLAN tagging (`1–4094`, or `0`/`none` for untagged networks).
  - Verifies bridge existence, warns when `vlan_filtering` is disabled on a VLAN-tagged bridge, and runs a quick `ping` check to flag potential IP conflicts.
- **Base configuration & SSH hardening**:
  - Loads public keys from `ssh_keys.pub` and enforces `PermitRootLogin prohibit-password` + `PubkeyAuthentication yes` via `/etc/ssh/sshd_config.d/00-root-login.conf`.
  - In microVM mode, configures persistent static networking (`systemd-networkd` + `/etc/microvm-static-net`, survives reboots), regenerates `/etc/machine-id` and SSH host keys, and disables `cloud-init`.
  - Installs base packages (`openssh-server`, `curl`, `git`, `nano`, `iputils-ping`, `ca-certificates`, `gnupg`, `tzdata`), sets timezone (`Europe/Warsaw`), and adds a handy `upgrade` helper function to `/root/.bashrc`.
- **Optional Docker CE + Hawser**:
  - Installs official **Docker CE** (DEB822 repository) with `docker-compose-plugin` and `docker-buildx-plugin`.
  - Optionally deploys the **[Hawser](https://github.com/Finsys/hawser)** agent (`ghcr.io/finsys/hawser:latest`) for Dockhand, keeping agent config (`/opt/hawser`) separated from stack files (`/opt/hawser-stacks`), and waits for the `/_hawser/health` healthcheck to report `healthy`.
- **Post-install verification**:
  - Reports kernel version, OS release, IP addresses, `ssh` service state, `authorized_keys` line count, Docker version & `Storage Driver`, and Hawser container status/health.

---

## LXC vs microVM — which mode to choose?

| Feature | LXC (`pct`) | microVM (`pve-microvm`) |
|---|---|---|
| Kernel | Shared with PVE host | Isolated KVM kernel |
| Docker isolation | Requires `nesting=1` and relaxed AppArmor | Full VM-level isolation / sandboxing |
| Base image source | LXC template (`pveam`, `vztmpl`) | `ubuntu:24.04` OCI image (built on the fly) |
| Host requirements | Standard PVE tools | Requires `pve-microvm` + `python3` |
| Console | `pct enter <ID>` | `qm terminal <ID>` |

---

## Requirements

Scripts are executed as **`root` directly on a Proxmox VE host**.

- **Common**: `pvesh`, `ip`, `ping`, `awk`, `sort`, `base64`, `perl` (with `PVE::Storage`, standard on PVE).
- **LXC mode**: `pct`, `pveam`, and storage supporting `vztmpl` and `rootdir`.
- **microVM mode**: `qm`, `python3`, storage supporting `images`, and **[pve-microvm](https://github.com/rcarmo/pve-microvm)** (`pve-microvm-template`) installed on the host.

---

## Repository structure

```text
pve-creators/
├── .gitignore
├── README.md             # English documentation
├── README.pl.md          # Polish documentation
├── env.example           # config template (committed)
├── .env                  # local tokens & overrides (gitignored, chmod 600)
├── ssh_keys.pub.example  # SSH keys template (committed)
├── ssh_keys.pub          # local SSH public keys (gitignored, chmod 600)
├── lib/
│   └── config.sh         # shared config loader for all scripts in this repo
└── ubuntu24-creator.sh   # unified Ubuntu 24.04 creator (LXC + microVM)
```

---

## Quick start

1. Clone the repository on your Proxmox VE host:

```bash
git clone https://github.com/epixdonkey/pve-creators.git
cd pve-creators
```

2. Create your local config files (both are automatically ignored by `.gitignore`):

```bash
chmod +x ubuntu24-creator.sh
cp env.example .env && chmod 600 .env
cp ssh_keys.pub.example ssh_keys.pub && chmod 600 ssh_keys.pub
```

3. Edit `.env` and `ssh_keys.pub`:
   - Generate a strong token for Hawser (if you plan to install it):
     ```bash
     openssl rand -hex 32
     ```
     and set it as `HAWSER_TOKEN` in `.env`.
   - Adjust your network and storage defaults in `.env` (`DEFAULT_BRIDGE`, `DEFAULT_NET_BASE`, `DEFAULT_GATEWAY`, `DEFAULT_VLAN`, `DEFAULT_STORAGE`, `TEMPLATE_STORAGE`).
   - Add your SSH public keys (one per line) to `ssh_keys.pub`.

4. Run the creator as `root`:

```bash
./ubuntu24-creator.sh
```

---

## Key `.env` variables

See [env.example](env.example) for the complete annotated template.

| Variable | Default | Description |
|---|---|---|
| `DEFAULT_INSTANCE_TYPE` | `lxc` | Default menu choice (`lxc` or `microvm`) |
| `DEFAULT_BRIDGE` | `vmbr0` | Default network bridge |
| `DEFAULT_NET_BASE` | `172.16.0` | Prefix for suggested IPs (`<BASE>.<CTID>`) |
| `DEFAULT_GATEWAY` | `172.16.0.1` | Default gateway |
| `DEFAULT_VLAN` | `16` | Default VLAN tag (set to `""` or `none` for untagged) |
| `DEFAULT_CIDR` | `24` | Default CIDR prefix length |
| `DEFAULT_DNS` | `172.16.0.1` | Default DNS server |
| `DEFAULT_STORAGE` | `local-btrfs` | Default storage for rootfs / VM disk |
| `TEMPLATE_STORAGE` | `local-btrfs` | Storage for LXC templates (`vztmpl`) |
| `DEFAULT_CORES` / `DEFAULT_RAM` / `DEFAULT_SWAP` | `4` / `4096` / `512` | Resources (RAM & Swap in MB; Swap is LXC-only) |
| `DEFAULT_DISK_SIZE` | `12` | Default disk size in GiB |
| `HAWSER_TOKEN` | — | Required when installing Hawser (`openssl rand -hex 32`) |
| `HAWSER_PORT` | `2376` | Hawser listen port (passed as `PORT` to the container) |
| `HAWSER_CONFIG_DIR` | `/opt/hawser` | Directory storing Hawser's own `compose.yml` and `.env` |
| `HAWSER_STACKS_DIR` | `/opt/hawser-stacks` | Stacks directory mounted into Hawser |
| `SSH_KEYS_FILE` | `ssh_keys.pub` | Optional custom path to SSH public keys file |

---

## Security & operational notes

- **Config file permissions**: `.env` and `ssh_keys.pub` are excluded via `.gitignore`. `lib/config.sh` warns if `.env` has permissions broader than `600`/`400`.
- **Hawser without TLS**: runs in Standard mode over plain HTTP (`network_mode: host`, default port `2376`). Restrict access to this port to a trusted management network/VLAN or firewall rules.
- **Docker inside LXC (`AppArmor`)**: when choosing `LXC + Docker CE`, the script adds `lxc.apparmor.profile: unconfined` to the container config to avoid nested-container AppArmor issues. For stronger workload isolation/sandboxing, use **`microVM`** mode.
- **Docker on `local-btrfs` in unprivileged LXC**: check the `Storage Driver` line in the final verification output — if Docker falls back to `vfs` instead of `overlay2`, consider configuring `/etc/docker/daemon.json`.

---

## Extending with new scripts (`lib/config.sh`)

The repository is structured to host additional creators (e.g. Debian, Fedora, Q35 VMs). Any new script can load the shared `.env` and `DEFAULT_SSH_KEYS` array in two lines:

```bash
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/lib/config.sh"
load_repo_config "$SCRIPT_DIR"
```

---

## External projects

- **pve-microvm**: [github.com/rcarmo/pve-microvm](https://github.com/rcarmo/pve-microvm) · [documentation](https://rcarmo.github.io/projects/pve-microvm/)
- **Hawser**: [github.com/Finsys/hawser](https://github.com/Finsys/hawser)
