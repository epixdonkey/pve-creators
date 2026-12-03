# pve-creators

**English** | [Polski](README.pl.md)

A collection of interactive Bash scripts for quickly provisioning and configuring instances on a **Proxmox VE** host powered by a single shared configuration (`env.example` defaults overridden by `.env`, plus `ssh_keys.pub`) across all scripts in the repository.

The main script is **`ubuntu-creator.sh`**: a unified **Ubuntu** creator (24.04 LTS by default; the version is a single setting) capable of provisioning either a lightweight **LXC** container or an isolated **microVM** (KVM / `pve-microvm`), with optional **Docker CE** and **[Hawser](https://github.com/Finsys/hawser)** agent (for Dockhand).

> **Note:** Interactive prompts and messages inside `ubuntu-creator.sh` are currently in Polish.

> **Host requirements at a glance:** **LXC mode** works on a stock Proxmox VE host with no add-ons. **microVM mode** requires **[pve-microvm](https://github.com/rcarmo/pve-microvm)** (by rcarmo) to be installed on the Proxmox host first. The script checks for `pve-microvm-template` and stops with a clear error if it is missing.

---

## What does `ubuntu-creator.sh` do?

- **Two modes in one wizard**:
  - **LXC (`pct`)** lightweight, unprivileged-by-default Ubuntu 24.04 container (`nesting=1,keyctl=1`) with automatic `vztmpl` template lookup and download via `pveam`.
  - **microVM (`qm` + `pve-microvm`)** lightweight KVM virtual machine with an isolated kernel, built on the fly from the `ubuntu:24.04` OCI image (the temporary template is automatically removed after cloning, including on failure via `trap cleanup EXIT`).
- **Smart storage selection & network validation**:
  - Lists active Proxmox storages supporting the required content type (`rootdir` / `images`) along with available free space directly via `PVE::Storage`.
  - Defaults are only defaults: when `DEFAULT_STORAGE` or `TEMPLATE_STORAGE` is not available on the host, the script offers the storages that actually support the required content type (LXC templates fall back to `local`) instead of aborting.
  - Validates IPv4 addresses, CIDR (accepts both `24` and `/24`), Gateway, DNS, RFC-1123 hostnames, and optional VLAN tagging (`1–4094`, or `0`/`none` for untagged networks).
  - Verifies bridge existence, warns when `vlan_filtering` is disabled on a VLAN-tagged bridge, and runs a quick `ping` check to flag potential IP conflicts.
- **Base configuration & SSH hardening**:
  - Loads public keys from `ssh_keys.pub` and enforces `PermitRootLogin prohibit-password` + `PubkeyAuthentication yes` via `/etc/ssh/sshd_config.d/00-root-login.conf`.
  - In microVM mode, configures persistent static networking (`systemd-networkd` + `/etc/microvm-static-net`, survives reboots), regenerates `/etc/machine-id` and SSH host keys, and disables `cloud-init`.
  - Installs the packages the script needs (`openssh-server`, `curl`, `ca-certificates`, `gnupg`, `tzdata`) plus `DEFAULT_EXTRA_PACKAGES` (`nano`, `git`, `iputils-ping` by default), sets the timezone from `DEFAULT_TIMEZONE` (`UTC` by default), and adds a handy `upgrade` helper function to `/root/.bashrc`.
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
| Base image source | LXC template `ubuntu-<version>` (`pveam`, `vztmpl`) | `ubuntu:<version>` OCI image (built on the fly) |
| Host requirements | Built-in PVE tools (no add-ons) | Requires `pve-microvm` + `python3` |
| Console | `pct enter <ID>` | `qm terminal <ID>` |

---

## Requirements

Scripts are executed as **`root` directly on a Proxmox VE host**.

- **Common**: `pvesh`, `ip`, `ping`, `awk`, `sort`, `base64`, `perl` (with `PVE::Storage`, standard on PVE).
- **LXC mode**: `pct`, `pveam` (both ship with Proxmox VE), and storage supporting `vztmpl` and `rootdir`. No extra software is needed.
- **microVM mode**: `qm`, `python3`, storage supporting `images`, and **[pve-microvm](https://github.com/rcarmo/pve-microvm)** (`pve-microvm-template`) installed on the host. This is a third-party project, not part of a stock Proxmox VE installation.

---

## Repository structure

```text
pve-creators/
├── .gitignore
├── LICENSE               # MIT license
├── README.md             # English documentation
├── README.pl.md          # Polish documentation
├── env.example           # shared defaults for all scripts (committed, loaded first)
├── .env                  # your overrides & tokens (gitignored, chmod 600)
├── ssh_keys.pub.example  # SSH keys template (committed)
├── ssh_keys.pub          # local SSH public keys (gitignored, chmod 600)
├── lib/
│   └── config.sh         # shared config loader for all scripts in this repo
└── ubuntu-creator.sh     # Ubuntu creator (LXC + microVM), version set in env.example
```

---

## Quick start

1. Clone the repository on your Proxmox VE host:

```bash
git clone https://github.com/epixdonkey/pve-creators.git
cd pve-creators
```

2. Create your local files (both are automatically ignored by `.gitignore`). `.env` only needs the values you want to change, so copying all of `env.example` is convenient but optional:

```bash
chmod +x ubuntu-creator.sh
cp env.example .env && chmod 600 .env
cp ssh_keys.pub.example ssh_keys.pub && chmod 600 ssh_keys.pub
```

3. Edit `.env` and `ssh_keys.pub`:
   - Generate a strong token for Hawser (if you plan to install it):
     ```bash
     openssl rand -hex 32
     ```
     and set it as `HAWSER_TOKEN` in `.env`.
   - Pick the Ubuntu version with `DEFAULT_UBUNTU_VERSION` (default `24.04`, e.g. `26.04`); you can also type another one when the wizard asks.
   - Put your own values in `.env`. The committed defaults are neutral (`192.168.1.x`, untagged, `local-lvm` / `local`, 2 cores, 2 GB RAM), so you will typically set `DEFAULT_BRIDGE`, `DEFAULT_NET_BASE`, `DEFAULT_GATEWAY`, `DEFAULT_VLAN`, `DEFAULT_DNS`, `DEFAULT_STORAGE`, `TEMPLATE_STORAGE`, `DEFAULT_CORES` and `DEFAULT_RAM`.
   - Storage defaults only pre-fill the prompts: if `DEFAULT_STORAGE` or `TEMPLATE_STORAGE` does not exist on your host, the script offers the available ones, so you do not need to edit them beforehand.
   - Add your SSH public keys (one per line) to `ssh_keys.pub`.

4. Run the creator as `root`:

```bash
./ubuntu-creator.sh
```

---

## How configuration is loaded

Defaults are defined once, and the last source wins:

1. **`env.example`** (committed): every default, working on any stock Proxmox VE host. Loaded first by `lib/config.sh`.
2. **`.env`** (gitignored): only the values you want to change, plus secrets such as `HAWSER_TOKEN`. Loaded right after `env.example` and overrides it.
3. **`ssh_keys.pub`** (gitignored): public keys for root, one per line.
4. **Interactive prompts**: everything above only pre-fills them.

The scripts hardcode no defaults at all: no addresses, storage names, tokens or Ubuntu version.

---

## Configuration variables (`env.example` / `.env`)

Defined in [env.example](env.example); override any of them in `.env`. The defaults below are the committed ones.

| Variable | Default | Description |
|---|---|---|
| `DEFAULT_INSTANCE_TYPE` | `lxc` | Default menu choice (`lxc` or `microvm`) |
| `DEFAULT_BRIDGE` | `vmbr0` | Default network bridge |
| `DEFAULT_NET_BASE` | `192.168.1` | First three octets of the suggested IP (`<BASE>.<CTID>`) |
| `DEFAULT_GATEWAY` | `192.168.1.1` | Default gateway |
| `DEFAULT_VLAN` | `0` | Default VLAN tag (`0`, `""` or `none` for untagged, else `1`-`4094`) |
| `DEFAULT_CIDR` | `24` | Default CIDR prefix length |
| `DEFAULT_DNS` | `192.168.1.1` | Default DNS server |
| `DEFAULT_UBUNTU_VERSION` | `24.04` | Ubuntu version installed in the guest (`YY.MM`, e.g. `26.04`); LXC uses the matching `ubuntu-<version>` template, microVM is built from the `ubuntu:<version>` OCI image |
| `DEFAULT_HOSTNAME` | `docker-host` | Default hostname |
| `DEFAULT_CORES` / `DEFAULT_RAM` | `2` / `2048` | CPU cores and RAM in MB (not prompted, taken directly from the config) |
| `DEFAULT_SWAP` | `512` | Swap in MB (LXC only) |
| `DEFAULT_DISK_SIZE` | `12` | Default disk size in GiB |
| `DEFAULT_TIMEZONE` | `UTC` | Timezone set inside the guest (any name from `/usr/share/zoneinfo`, e.g. `Europe/Warsaw`) |
| `DEFAULT_EXTRA_PACKAGES` | `nano git iputils-ping` | Extra packages installed in every guest (space-separated); the packages the script needs are always installed |
| `DEFAULT_STORAGE` | `local-lvm` | Default storage for rootfs / VM disk (pre-fills the prompt; falls back to the first eligible storage if unavailable) |
| `TEMPLATE_STORAGE` | `local` | Storage for LXC templates (`vztmpl`); if it is missing on the host or has no `vztmpl` content, the script asks you to pick one (`local` if available, otherwise the first eligible) |
| `DEFAULT_UNPRIVILEGED` | `1` | Create the LXC container as unprivileged (LXC only) |
| `DEFAULT_ONBOOT` | `1` | Start the guest on boot |
| `DEFAULT_INSTALL_HAWSER` | `y` | Default answer to "install Hawser?" when Docker is installed |
| `HAWSER_TOKEN` | placeholder | Required when installing Hawser; generate with `openssl rand -hex 32` and set it in `.env` |
| `HAWSER_PORT` | `2376` | Hawser listen port (passed as `PORT` to the container) |
| `HAWSER_CONFIG_DIR` | `/opt/hawser` | Directory storing Hawser's own `compose.yml` and `.env` |
| `HAWSER_STACKS_DIR` | `/opt/hawser-stacks` | Stacks directory mounted into Hawser |
| `SSH_KEYS_FILE` | `ssh_keys.pub` | Optional custom path to the SSH public keys file (relative paths are resolved against the repository directory) |

---

## Security & operational notes

- **Config file permissions**: `.env` and `ssh_keys.pub` are excluded via `.gitignore`. `lib/config.sh` warns if `.env` has permissions broader than `600`/`400`.
- **Hawser without TLS**: runs in Standard mode over plain HTTP (`network_mode: host`, default port `2376`). Restrict access to this port to a trusted management network/VLAN or firewall rules.
- **Docker inside LXC (`AppArmor`)**: when choosing `LXC + Docker CE`, the script adds `lxc.apparmor.profile: unconfined` to the container config to avoid nested-container AppArmor issues. For stronger workload isolation/sandboxing, use **`microVM`** mode.
- **Docker on `local-btrfs` in unprivileged LXC**: check the `Storage Driver` line in the final verification output — if Docker falls back to `vfs` instead of `overlay2`, consider configuring `/etc/docker/daemon.json`.

---

## Extending with new scripts (`lib/config.sh`)

The repository is structured to host additional creators (e.g. Debian, Fedora, Q35 VMs). Any new script gets the shared configuration (`env.example` overridden by `.env`) and the `DEFAULT_SSH_KEYS` array in two lines:

```bash
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/lib/config.sh"
load_repo_config "$SCRIPT_DIR"
```

Keep defaults in one place: every variable is defined only in `env.example` (add new ones there, never in a script, even if only one script uses them today), and `.env` overrides them automatically. Scripts run with `set -u`, so every variable a script uses must be defined in `env.example`.

---

## External projects

- **pve-microvm**: [github.com/rcarmo/pve-microvm](https://github.com/rcarmo/pve-microvm) · [documentation](https://rcarmo.github.io/projects/pve-microvm/)
- **Hawser**: [github.com/Finsys/hawser](https://github.com/Finsys/hawser)

---

## License

Released under the [MIT License](LICENSE).
