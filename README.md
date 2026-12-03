proxmox-script/
├── .gitignore
├── .env.example          # wzór w repo (commitowany)
├── .env                  # lokalne tokeny i nadpisania (w .gitignore, chmod 600)
├── ssh_keys.pub.example  # wzór kluczy (commitowany)
├── ssh_keys.pub          # lokalne klucze SSH (w .gitignore, chmod 600)
├── lib/
│   └── config.sh         # wspólny loader dla każdego skryptu w repo
└── ubuntu24-creator.sh     # zunifikowany kreator Ubuntu 24.04 (LXC + microVM)


### pve-microvm
- https://github.com/rcarmo/pve-microvm
- https://rcarmo.github.io/projects/pve-microvm/



lib/config.sh (wspólny loader dla wszystkich skryptów w repo)

Każdy kolejny skrypt (debian.sh, fedora.sh, vm-q35.sh) robi tylko source "${SCRIPT_DIR}/lib/config.sh" i load_repo_config "$SCRIPT_DIR" — od razu dostaje .env i tablicę DEFAULT_SSH_KEYS.

Szybkie odpalenie po wrzuceniu do katalogu repo:

```bash
chmod +x ubuntu-creator.sh
cp .env.example .env && chmod 600 .env
cp ssh_keys.pub.example ssh_keys.pub && chmod 600 ssh_keys.pub
# wygeneruj nowy token: openssl rand -hex 32 -> wklej do .env
# wklej swoje klucze publiczne -> do ssh_keys.pub
```

Potem git status pokaże Ci wyłącznie czyste pliki wzorcowe i kod — .env i ssh_keys.pub zostaną automatycznie zignorowane przez .gitignore. A każdy nowy skrypt, który dopiszesz do repo później, podpina lib/config.sh dwiema liniami i korzysta dokładnie z tej samej konfiguracji.
