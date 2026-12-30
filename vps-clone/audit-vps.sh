#!/usr/bin/env bash
# VPS migration inventory (read-only) — no credential collection.
set -Eeuo pipefail
umask 077
if [[ "$EUID" -ne 0 ]]; then
  echo "Lancer avec sudo : sudo bash audit-vps.sh" >&2
  exit 1
fi
OUT="/root/hostinger-audit-$(date -u +%Y%m%dT%H%M%SZ).txt"
if [[ $# -ge 1 ]]; then OUT="$1"; fi
if [[ -e "$OUT" ]]; then
  echo "Fichier deja present, refuse d'ecraser : $OUT" >&2
  exit 1
fi
mkdir -p "$(dirname "$OUT")"
touch "$OUT"
chmod 600 "$OUT"
section() { printf '\n===== %s =====\n' "$1"; }
run() {
  local label="$1"; shift
  section "$label"
  if ! "$@"; then printf '[commande indisponible ou erreur : %s]\n' "$*"; fi
}
{
  section "AUDIT HOSTINGER - PREPARATION, LECTURE SEULE"
  date -u --iso-8601=seconds
  printf 'Hote: '; hostname
  printf 'OS: '; (source /etc/os-release && printf '%s\n' "$PRETTY_NAME")
  printf 'Kernel: '; uname -r
  printf 'Architecture: '; uname -m
  printf 'Machine-ID SHA256 (pas identifiant brut): '
  sha256sum /etc/machine-id | awk '{print $1}'
  run "CPU" lscpu
  run "RAM" free -h
  run "Disques" lsblk -o NAME,SIZE,FSTYPE,UUID,MOUNTPOINTS
  run "Espace" df -hT
  run "Systemes de fichiers et montages" findmnt -rn -o TARGET,FSTYPE
  run "Fstab - points de montage et types uniquement" awk '!/^[[:space:]]*(#|$)/ {print $2, $3}' /etc/fstab
  run "Services actifs" systemctl --no-pager --plain --type=service --state=running
  run "Services installes" systemctl --no-pager --plain list-unit-files --type=service
  run "Timers" systemctl --no-pager --plain list-timers --all
  run "Sockets ouverts" ss -lntup
  run "Paquets Docker" bash -c 'command -v docker; docker version --format "{{.Server.Version}}"'
  if command -v docker >/dev/null 2>&1; then
    run "Docker PS / images et ports" docker ps -a --format 'table {{.Names}}\t{{.Image}}\t{{.Status}}\t{{.Ports}}'
    run "Docker volumes" docker volume ls
    run "Docker reseaux" docker network ls
    section "Docker montages (SANS variables d'environnement)"
    docker ps -aq | while IFS= read -r container; do
      docker inspect --format '{{.Name}} -> {{range .Mounts}}{{.Type}} {{.Source}} => {{.Destination}}; {{end}}' "$container" || true
    done
  fi
  section "Compose et applications (emplacements uniquement)"
  find /opt /srv /var/www /home /root -maxdepth 5 \( -name 'compose.yaml' -o -name 'docker-compose.yml' -o -name 'docker-compose.yaml' \) -print 2>/dev/null || true
  if command -v nginx >/dev/null 2>&1; then
    run "Nginx version" nginx -v
    section "Nginx server_names (sans dump complet)"
    grep -RhE '^[[:space:]]*server_name[[:space:]]+' /etc/nginx/sites-enabled /etc/nginx/conf.d 2>/dev/null || true
  fi
  section "Taches cron - emplacements seulement"
  ls -la /etc/cron.* /var/spool/cron/crontabs 2>/dev/null || true
  section "SSH host keys - empreintes publiques uniquement"
  for key in /etc/ssh/ssh_host_*_key.pub; do [[ -f "$key" ]] && ssh-keygen -lf "$key"; done
  section "Fin audit"
} > "$OUT" 2>&1
echo "Audit termine : $OUT"
echo "Fichier prive (mode 600). Ne jamais le pousser sur GitHub."
