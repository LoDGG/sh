#!/usr/bin/env bash
# Upgrade existing /opt/minecraft installation; preserve world, player data and skins.
set -Eeuo pipefail
if (( EUID != 0 )); then exec sudo bash "$0" "$@"; fi
umask 077
cd /opt/minecraft
unset MC_IMAGE MC_VERSION AUTO_VERSION BIND_IP RCON_PASSWORD PAPER_CHANNEL PAPER_BUILD VERSION_FROM_MODRINTH_PROJECTS MODRINTH_PROJECTS MODRINTH_PROJECTS_DEFAULT_VERSION_TYPE MODRINTH_DOWNLOAD_DEPENDENCIES
exec 9>/run/lock/minecraft-admin.lock
flock -w 1800 9
c(){ docker compose -p minecraft "$@"; }
r(){ c exec -T minecraft rcon-cli "$@"; }
die(){ echo "ERROR: $*" >&2; exit 1; }
[[ -f .env && -f compose.yaml && -d data ]] || die 'Existing installation not found'
grep -q '^MC_VERSION=' .env
grep -q '^AUTO_VERSION=' .env
grep -q '^BIND_IP=' .env
grep -q '^      TYPE: PAPER$' compose.yaml
bind=$(sed -n 's/^BIND_IP=//p' .env)
[[ "$bind" == 0.0.0.0 || "$bind" == 127.0.0.1 ]] || die 'Unexpected binding'
mkdir -p backups
tag="$(date -u +%Y%m%dT%H%M%SZ)-$$"
archive="backups/minecraft-pre-26.4.1-$tag.tar.gz"
logdir="backups/upgrade-$tag"
mkdir "$logdir"
phase=backup
finish(){
 local rc=$?
 trap - EXIT INT TERM
 (( rc != 0 )) || return 0
 if [[ "$phase" == backup ]]; then
   rm -f "$archive.partial"
   c up -d || true
   exit "$rc"
 fi
 c logs --no-color --tail=500 minecraft > "$logdir/failure.log" 2>&1 || true
 echo "Upgrade failed; restoring $archive. Logs: $logdir" >&2
 c stop || { echo 'Cannot stop server; backup retained'; exit 1; }
 local recovered previous
 recovered=$(mktemp -d .restore.XXXXXXXX) || exit 1
 previous=$(mktemp -d .failed-update.XXXXXXXX) || exit 1
 tar -xzf "$archive" -C "$recovered" || exit 1
 [[ -f "$recovered/.env" && -f "$recovered/compose.yaml" && -d "$recovered/data" ]] || exit 1
 mv .env compose.yaml data "$previous/" || exit 1
 mv "$recovered"/.env "$recovered"/compose.yaml "$recovered"/data . || exit 1
 c up -d --wait --wait-timeout 300 || exit 1
 echo "Previous server restored. Failed files: $previous" >&2
 exit "$rc"
}
trap finish EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
echo 'Stopping server and backing up all data...'
c stop
tar -czf "$archive.partial" .env compose.yaml data
gzip -t "$archive.partial"
mv "$archive.partial" "$archive"
phase=mutate
# Reuse the exact locally tested stable image if available, without pulling a new one.
image=$(docker image inspect --format '{{index .RepoDigests 0}}' itzg/minecraft-server:stable 2>/dev/null || true)
if [[ "$image" =~ ^itzg/minecraft-server@sha256:[0-9a-f]{64}$ ]]; then
 sed -i "s|^MC_IMAGE=.*|MC_IMAGE=$image|" .env
fi
sed -i 's/^MC_VERSION=.*/MC_VERSION=26.4.1/;s/^AUTO_VERSION=.*/AUTO_VERSION=false/;s/^BIND_IP=.*/BIND_IP=127.0.0.1/' .env
# Modrinth has no 26.4.1 release. Remove only its provisioning directives;
# existing jar and its config stay in the mounted data/plugins directory.
sed -i '/^      VERSION_FROM_MODRINTH_PROJECTS:/d;/^      MODRINTH_PROJECTS:/d;/^      MODRINTH_PROJECTS_DEFAULT_VERSION_TYPE:/d;/^      MODRINTH_DOWNLOAD_DEPENDENCIES:/d;/^      PAPER_CHANNEL:/d;/^      PAPER_BUILD:/d;/^      TYPE: PAPER$/a\      PAPER_CHANNEL: experimental\n      PAPER_BUILD: "100"' compose.yaml
c config --quiet
start_and_check(){
 local name="$1"
 if ! c up -d --force-recreate --wait --wait-timeout 300; then
   c logs --no-color --tail=500 minecraft > "$logdir/$name.log" 2>&1 || true
   tail -n 40 "$logdir/$name.log" >&2 || true
   return 1
 fi
 c logs --no-color minecraft > "$logdir/$name.log" 2>&1 || return 1
 grep -Eq 'Starting minecraft server version 26\.4\.1([^0-9.]|$)|Paper version 26\.4\.1-100' "$logdir/$name.log" || return 1
 r list || return 1
}
shopt -s nullglob nocaseglob
skin_jars=(data/plugins/*skinsrestorer*.jar)
echo "Existing SkinsRestorer jars: $(printf '%s\n' "${skin_jars[@]}" | sed '/^$/d' | wc -l)"
if ! start_and_check with-skins; then
 (("${#skin_jars[@]}" > 0)) || die 'Paper failed even without a known SkinsRestorer jar'
 echo 'Startup failed with existing plugin; retrying with plugin disabled (data retained).'
 c stop
 mkdir -p "data/disabled-plugins/$tag"
 for jar in "${skin_jars[@]}"; do
   [[ ! -f "$jar" ]] || mv -- "$jar" "data/disabled-plugins/$tag/"
 done
 start_and_check without-skins || die 'Paper failed without SkinsRestorer'
fi
# Reopen same network binding; retain all other existing server settings.
sed -i "s/^BIND_IP=.*/BIND_IP=$bind/" .env
start_and_check final || die 'Final health/version check failed'
trap - EXIT INT TERM
echo 'Paper 26.4.1 is running.'
if grep -Eiq 'SkinsRestorer[^[:alnum:]]+version|Enabling SkinsRestorer' "$logdir/final.log" && ! grep -Eiq 'Disabling SkinsRestorer|Error occurred while enabling SkinsRestorer' "$logdir/final.log"; then
 r version SkinsRestorer || true
 echo 'SkinsRestorer appears enabled; verify skins in game.'
else
 echo 'SkinsRestorer not confirmed enabled; server is playable and skin data are retained.'
fi
echo "Backup: $archive"
echo "Logs: $logdir"
