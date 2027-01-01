#!/usr/bin/env bash
# Running accepts https://www.minecraft.net/eula
set -Eeuo pipefail
if (( EUID != 0 )); then exec sudo bash "$0" "$@"; fi
umask 077
D=/opt/minecraft
A=/usr/local/bin/mc-admin
die(){ echo "ERROR: $*" >&2; exit 1; }
for c in docker systemctl ss flock tar gzip openssl awk sed curl df; do command -v "$c" >/dev/null || die "Missing $c"; done
docker info >/dev/null
docker compose version >/dev/null
[[ ! -e "$D" && ! -e "$A" && ! -e /etc/systemd/system/minecraft-backup.timer && ! -e /etc/systemd/system/minecraft-backup.service ]] || die "Existing installation; nothing overwritten"
[[ -z $(docker ps -a --filter label=com.docker.compose.project=minecraft -q) ]] || die "Docker project already exists"
[[ -z $(ss -H -ltn 'sport = :25565') ]] || die "Port occupied"
(( $(awk '/MemAvailable:/ {print int($2/1024)}' /proc/meminfo) >= 4096 )) || die "Need 4 GiB available RAM"
(( $(df -Pm /opt | awk 'NR==2 {print $4}') >= 10240 )) || die "Need 10 GiB free disk"
mkdir -p "$D"/{data,backups}
cd "$D"
cat > .env <<EOF
MC_IMAGE=itzg/minecraft-server:stable
MC_VERSION=LATEST
AUTO_VERSION=true
BIND_IP=127.0.0.1
RCON_PASSWORD=$(openssl rand -hex 32)
EOF
cat > compose.yaml <<'YAML'
services:
  minecraft:
    image: ${MC_IMAGE}
    restart: unless-stopped
    stop_grace_period: 2m
    ports:
      - "${BIND_IP}:25565:25565/tcp"
    environment:
      EULA: "TRUE"
      TYPE: PAPER
      VERSION: ${MC_VERSION}
      VERSION_FROM_MODRINTH_PROJECTS: ${AUTO_VERSION}
      MODRINTH_PROJECTS: skinsrestorer
      MODRINTH_PROJECTS_DEFAULT_VERSION_TYPE: release
      MODRINTH_DOWNLOAD_DEPENDENCIES: required
      INIT_MEMORY: 1G
      MAX_MEMORY: 3G
      ONLINE_MODE: "false"
      ENFORCE_SECURE_PROFILE: "false"
      ENABLE_WHITELIST: "false"
      ENFORCE_WHITELIST: "false"
      MODE: survival
      DIFFICULTY: easy
      MAX_PLAYERS: "20"
      PVP: "true"
      ALLOW_FLIGHT: "true"
      SPAWN_PROTECTION: "0"
      VIEW_DISTANCE: "8"
      SIMULATION_DISTANCE: "6"
      ENABLE_RCON: "true"
      RCON_PASSWORD: ${RCON_PASSWORD}
      TZ: Europe/Paris
    volumes:
      - ./data:/data
    mem_limit: 4g
    cpus: 1.5
    logging:
      driver: json-file
      options:
        max-size: "10m"
        max-file: "3"
YAML
cat > "$A" <<'ADMIN'
#!/usr/bin/env bash
set -Eeuo pipefail
umask 077
cd /opt/minecraft
unset MC_IMAGE MC_VERSION AUTO_VERSION BIND_IP RCON_PASSWORD
c(){ docker compose -p minecraft "$@"; }
r(){ c exec -T minecraft rcon-cli "$@"; }
ready(){ c up -d --wait --wait-timeout 900; }
setenv(){ sed -i "s|^$1=.*|$1=$2|" .env; }
verify(){ r version; r version SkinsRestorer | grep -Ei 'SkinsRestorer[^[:alnum:]]+version'; }
address(){ echo "Server: $(curl -4fsS --max-time 8 https://api.ipify.org || echo VPS_IP):25565"; grep '^MC_VERSION=' .env; }
finish(){
 setenv BIND_IP 127.0.0.1
 docker pull itzg/minecraft-server:stable
 setenv MC_IMAGE "$(docker image inspect --format '{{index .RepoDigests 0}}' itzg/minecraft-server:stable)"
 ready
 verify
 local v
 v=$(r version | sed -nE 's/.*(Implementing API version |MC: |Paper version )([0-9]+(\.[0-9]+)+).*/\2/p' | head -n1)
 [[ "$v" =~ ^[0-9]+(\.[0-9]+)+$ ]] || { echo "Cannot detect Minecraft version"; return 1; }
 setenv MC_VERSION "$v"
 setenv AUTO_VERSION false
 setenv BIND_IP 0.0.0.0
 if ! ready || ! verify; then setenv BIND_IP 127.0.0.1; c up -d; return 1; fi
 address
}
backup() (
 local dest="backups/minecraft-$(date -u +%Y%m%dT%H%M%SZ)-$$.tar.gz" running=false
 [[ -z $(c ps --status running -q minecraft) ]] || running=true
 trap 'rc=$?; rm -f "$dest.partial"; if [[ "$running" == true ]]; then ready >&2 || rc=1; fi; exit "$rc"' EXIT
 c stop >&2
 tar -czf "$dest.partial" .env compose.yaml data
 gzip -t "$dest.partial"
 mv "$dest.partial" "$dest"
 echo "$dest"
)
case "${1:-help}" in
 finish|start|stop|restart|backup|restore|update|open|close) exec 9>/run/lock/minecraft-admin.lock; flock -w 1800 9;;
esac
restore(){
 local archive="$1" tmp old
 gzip -t "$archive" || return 1
 tmp=$(mktemp -d .restore.XXXXXXXX) || return 1
 old=$(mktemp -d .previous.XXXXXXXX) || return 1
 tar -xzf "$archive" -C "$tmp" -- .env compose.yaml data || return 1
 [[ -f "$tmp/.env" && -f "$tmp/compose.yaml" && -d "$tmp/data" ]] || return 1
 c stop || return 1
 mv .env compose.yaml data "$old/" || return 1
 mv "$tmp"/{.env,compose.yaml,data} . || return 1
 if ready && verify; then rm -rf "$tmp" "$old"; else
 c stop || return 1
 rm -rf .env compose.yaml data
 mv "$old"/{.env,compose.yaml,data} . || return 1
 ready || true
 return 1
 fi
}
case "${1:-help}" in
 finish) finish;;
 start) ready;;
 stop) c stop;;
 restart) c stop; ready;;
 status) c ps; address;;
 doctor) c ps; verify; grep -E '^(online-mode|white-list|difficulty|max-players)=' data/server.properties; address;;
 logs) c logs -f --tail=100;;
 players) r list;;
 console) shift; if (($#)); then r "$@"; else c exec minecraft rcon-cli; fi;;
 backup) backup; find backups -maxdepth 1 -type f -name 'minecraft-*.tar.gz' -mtime +13 -delete;;
 backups) ls -lh backups;;
 restore) [[ $# == 2 && "$2" == minecraft-*.tar.gz && "$2" != */* ]]; [[ -f "backups/$2" ]]; backup; restore "backups/$2";;
 update) prev=$(backup); c stop; setenv MC_VERSION LATEST; setenv AUTO_VERSION true; if ! (set -e; finish); then restore "$prev"; exit 1; fi;;
 close) setenv BIND_IP 127.0.0.1; ready;;
 open) verify; setenv BIND_IP 0.0.0.0; ready;;
 address) address;;
 *) echo 'mc-admin finish|start|stop|restart|status|doctor|logs|players|console|backup|backups|restore|update|close|open|address';;
esac
ADMIN
chmod 750 "$A"
cat > /etc/systemd/system/minecraft-backup.service <<'SERVICE'
[Unit]
Description=Minecraft backup
Requires=docker.service
After=docker.service
[Service]
Type=oneshot
ExecStart=/usr/local/bin/mc-admin backup
TimeoutStartSec=2h
SERVICE
cat > /etc/systemd/system/minecraft-backup.timer <<'TIMER'
[Unit]
Description=Daily Minecraft backup
[Timer]
OnCalendar=*-*-* 05:00:00 Europe/Paris
Persistent=true
[Install]
WantedBy=timers.target
TIMER
systemctl daemon-reload
"$A" finish
"$A" backup
systemctl enable --now minecraft-backup.timer
"$A" doctor
echo 'Done. Allow TCP 25565 in provider firewall if needed. No player authentication.'
