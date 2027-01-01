#!/usr/bin/env bash
set -Eeuo pipefail
if (( EUID != 0 )); then exec sudo bash "$0" "$@"; fi
cd /opt/minecraft
umask 077
exec 9>/run/lock/minecraft-admin.lock
flock -w 1800 9
c(){ docker compose -p minecraft "$@"; }
r(){ c exec -T minecraft rcon-cli "$@"; }
base=https://raw.githubusercontent.com/LoDGG/sh/main/minecraft
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
apt-get install -y python3-pil
curl -fsSL "$base/file_0000000007ec91f4b9e4794570e983b2.png" -o "$tmp/icon.png"
curl -fsSL "$base/Val-skin.png" -o "$tmp/val.png"
curl -fsSL "$base/Za-skin.png" -o "$tmp/za.png"
curl -fsSL https://github.com/EssentialsX/Essentials/releases/download/2.22.1/EssentialsX-2.22.1.jar -o "$tmp/EssentialsX.jar"
python3 - "$tmp" <<'PY'
from PIL import Image, ImageOps
import sys, pathlib, zipfile
p=pathlib.Path(sys.argv[1])
for n in ('val','za'):
    with Image.open(p/(n+'.png')) as im:
        assert im.size==(64,64)
        im.verify()
with zipfile.ZipFile(p/'EssentialsX.jar') as z:
    assert 'plugin.yml' in z.namelist()
ImageOps.fit(Image.open(p/'icon.png').convert('RGBA'),(64,64),Image.Resampling.LANCZOS).save(p/'server-icon.png')
PY
mkdir -p backups
backup="backups/personalize-$(date -u +%Y%m%dT%H%M%SZ)-$$.tar.gz"
c stop
if ! tar -czf "$backup.partial" .env compose.yaml data || ! gzip -t "$backup.partial"; then
 c up -d
 exit 1
fi
mv "$backup.partial" "$backup"
echo "Backup: $backup"
install -m 644 "$tmp/server-icon.png" data/server-icon.png
mkdir -p data/plugins
if ! find data/plugins -maxdepth 1 -iname 'EssentialsX*.jar' | grep -q .; then
 install -m 644 "$tmp/EssentialsX.jar" data/plugins/EssentialsX-2.22.1.jar
fi
python3 - <<'PY'
from pathlib import Path
p=Path('data/server.properties')
lines=p.read_text().splitlines()
lines=[l for l in lines if not l.startswith('motd=')]
p.write_text('\n'.join(lines+['motd=Une nouvelle aventure \\u00E0 2'])+'\n')
PY
# Persist MOTD in Compose, which takes precedence over server.properties.
sed -i '/^      MOTD:/d;/^      TYPE: PAPER$/a\      MOTD: "Une nouvelle aventure à 2"' compose.yaml
c config --quiet
if ! c up -d --wait --wait-timeout 300; then
 c logs --tail=100 minecraft
 echo "Startup failed. Backup: $backup" >&2
 exit 1
fi
r plugins
uuid(){ python3 -c 'import hashlib,uuid,sys; print(uuid.UUID(bytes=hashlib.md5(("OfflinePlayer:"+sys.argv[1]).encode()).digest(),version=3))' "$1"; }
echo '--- Skins ---'
r sr createcustom lumette "$base/Za-skin.png" slim || true
r sr createcustom val "$base/Val-skin.png" classic || true
r skin set lumette "$(uuid Lumette)" || true
r skin set val "$(uuid LoDGG)" || true
echo '--- Nickname ---'
r nick LoDGG Val || true
echo '--- Verification ---'
r sr info player "$(uuid Lumette)" || true
r sr info player "$(uuid LoDGG)" || true
r list
echo 'Check command responses above; RCON exit status alone does not establish skin or nickname success.'
echo "Backup: $backup"
