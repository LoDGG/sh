#!/usr/bin/env bash
# Install the pinned, reviewed kit, not a mutable branch tip.
set -Eeuo pipefail
umask 077
[[ $EUID -eq 0 ]] || { echo "Exécuter en root" >&2; exit 1; }
MODE=${1:-install}
case "$MODE" in
  install|prepare-source|prepare-target|rescue-tools) ;;
  *) echo "Usage: install.sh [install|prepare-source|prepare-target|rescue-tools]" >&2; exit 2 ;;
esac
if [[ "$MODE" == rescue-tools ]]; then
  echo "À exécuter uniquement DANS le rescue indépendant, jamais sur le système source actif."
  read -r -p "Confirmer le rescue en tapant RESCUE : " ok
  [[ "$ok" == RESCUE ]] || exit 1
  apt-get update
  apt-get install -y python3 rsync openssh-client openssh-server tmux curl util-linux tar
fi
command -v curl >/dev/null
command -v python3 >/dev/null
install -d -m 700 /root/vpsclone
cd /root/vpsclone
tmp=$(mktemp /root/vpsclone/.download.XXXXXX)
trap 'rm -f -- "$tmp"' EXIT
curl -fLSs --retry 3 'https://raw.githubusercontent.com/LoDGG/sh/016d77b544160b8f23bd91d69fb65bf757e69bf6/vps-clone/vpsclone-v2.py' -o "$tmp"
printf '%s  %s\n' '5b5fa00a4554320968f10caf7bf881a7f708b687dab6a4d28bb6d144d152355a' "$tmp" | sha256sum -c -
install -m 700 "$tmp" /root/vpsclone/vpsclone.py
case "$MODE" in
  prepare-source) python3 vpsclone.py prepare-source ;;
  prepare-target) python3 vpsclone.py prepare-target --blank ;;
esac
echo "Kit installé : /root/vpsclone/vpsclone.py"
