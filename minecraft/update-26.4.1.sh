#!/usr/bin/env bash
set -Eeuo pipefail
if (( EUID != 0 )); then exec sudo bash "$0" "$@"; fi
umask 077
cd /opt/minecraft
unset MC_IMAGE MC_VERSION AUTO_VERSION BIND_IP RCON_PASSWORD PAPER_CHANNEL PAPER_BUILD
exec 9>/run/lock/minecraft-admin.lock
flock -w 1800 9
c(){ docker compose -p minecraft "$@"; }
r(){ c exec -T minecraft rcon-cli "$@"; }
[[ -f .env && -f compose.yaml && -d data ]]
grep -q '^MC_VERSION=' .env
grep -q '^AUTO_VERSION=' .env
grep -q '^BIND_IP=' .env
grep -q '^      TYPE: PAPER$' compose.yaml
grep -q '^      MODRINTH_PROJECTS: skinsrestorer$' compose.yaml
mkdir -p backups
archive="backups/minecraft-pre-26.4.1-$(date -u +%Y%m%dT%H%M%SZ)-$$.tar.gz"
c stop
if ! tar -czf "$archive.partial" .env compose.yaml data || ! gzip -t "$archive.partial"; then
 rm -f "$archive.partial"
 c up -d
 exit 1
fi
mv "$archive.partial" "$archive"
rollback(){
 trap - EXIT
 echo "Update failed; restoring $archive" >&2
 c stop || exit 1
 old=$(mktemp -d .failed-update.XXXXXXXX)
 mv .env compose.yaml data "$old/"
 tar -xzf "$archive"
 c up -d --wait --wait-timeout 900
 exit 1
}
trap 'rc=$?; if (( rc != 0 )); then rollback; fi' EXIT
sed -i 's/^MC_VERSION=.*/MC_VERSION=26.4.1/;s/^AUTO_VERSION=.*/AUTO_VERSION=false/;s/^BIND_IP=.*/BIND_IP=127.0.0.1/' .env
sed -i '/^      PAPER_CHANNEL:/d;/^      PAPER_BUILD:/d;/^      TYPE: PAPER$/a\      PAPER_CHANNEL: experimental\n      PAPER_BUILD: "100"' compose.yaml
c config --quiet
c up -d --wait --wait-timeout 900
r version | grep -E '26\.4\.1([^0-9]|$)'
r version SkinsRestorer | grep -Ei 'SkinsRestorer[^[:alnum:]]+version'
# Restore original network binding only after successful checks.
bind=$(tar -xOzf "$archive" .env | sed -n 's/^BIND_IP=//p')
[[ "$bind" == 0.0.0.0 || "$bind" == 127.0.0.1 ]]
sed -i "s/^BIND_IP=.*/BIND_IP=$bind/" .env
c up -d --wait --wait-timeout 900
r version
r version SkinsRestorer | grep -Ei 'SkinsRestorer[^[:alnum:]]+version'
trap - EXIT
echo "Update complete. Backup: $archive"
