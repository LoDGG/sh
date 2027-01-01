#!/usr/bin/env bash
# Install optional vanilla-style plugins on the existing LoDGG/sh Paper server.
set -Eeuo pipefail
umask 077
die(){ printf 'Erreur : %s\n' "$*" >&2; exit 1; }
[[ $EUID -eq 0 ]] || die "Lancer en root sur le VPS."
[[ $# -eq 0 ]] || die "Aucun argument requis."
cd /opt/minecraft
for cmd in docker python3 flock tar gzip stat df du; do command -v "$cmd" >/dev/null || die "Commande absente : $cmd"; done
[[ -f compose.yaml && -f .env && -d data/plugins ]] || die "Installation Minecraft inattendue."
grep -Eq '^MC_VERSION=26\.4\.1$' .env || die "Ce kit est verifie pour Minecraft 26.4.1 uniquement."
unset MC_IMAGE MC_VERSION AUTO_VERSION BIND_IP RCON_PASSWORD SEED LEVEL
exec 9>/run/lock/minecraft-admin.lock
flock -w 120 9 || die "Une operation Minecraft est en cours."
c(){ docker compose -p minecraft "$@"; }
r(){ c exec -T minecraft rcon-cli "$@"; }
ready(){ c up -d --wait --wait-timeout 600 minecraft; }
empty(){ local p; p=$(r minecraft:list 2>/dev/null) || return 1; grep -Eiq 'There (are|is) 0 (of (a max(imum)? of )?[0-9]+ )?players? online|(^|[[:space:]])0/[0-9]+ players? online' <<<"$p"; }
empty || die "Deconnecter tous les joueurs et verifier mc-admin players."
stage=$(mktemp -d /opt/minecraft/.immersion.XXXXXXXX)
trap 'rm -rf -- "$stage"' EXIT
# Download and validate every artifact BEFORE any downtime. Never download Java
# mods (Fabric) to the Paper server. A patch-series fallback is limited to
# projects whose publisher advertises 26.4 compatibility.
python3 - "$stage" <<'PY'
import sys,json,urllib.request,urllib.parse,hashlib,zipfile,re,pathlib
out=pathlib.Path(sys.argv[1])
api="https://api.modrinth.com/v2"
ua="LoDGG-sh-minecraft/1.0 (github.com/LoDGG/sh)"
def get(url):
    with urllib.request.urlopen(urllib.request.Request(url,headers={"User-Agent":ua}),timeout=60) as f:
        return f.read()
def js(url): return json.loads(get(url))
def compat(v):
    return "paper" in v["loaders"] and any(x in v["game_versions"] for x in ("26.4.1","26.4"))
def choose(slug):
    for game in ("26.4.1","26.4"):
        q=urllib.parse.urlencode({"loaders":json.dumps(["paper"]),"game_versions":json.dumps([game])})
        vs=js(f"{api}/project/{slug}/version?{q}")
        vs=sorted((v for v in vs if v["version_type"]=="release" and compat(v)),key=lambda v:v["date_published"],reverse=True)
        if vs: return vs[0]
    raise RuntimeError(f"No compatible Paper release for {slug}")
def metadata(z):
    for entry in ("paper-plugin.yml","plugin.yml"):
        if entry in z.namelist():
            m=re.search(r"(?m)^name:\s*['\"]?([A-Za-z0-9_.-]+)",z.read(entry).decode("utf-8-sig"))
            if m:return m.group(1)
    raise RuntimeError("Not a Bukkit/Paper plugin JAR")
plugins=pathlib.Path("data/plugins")
installed={}
for p in plugins.glob("*.jar"):
    try:
        with zipfile.ZipFile(p) as z: installed.setdefault(metadata(z).lower(),[]).append(p)
    except (zipfile.BadZipFile,RuntimeError,UnicodeError): pass
manifest=[]
for slug in ("gsit","chunky","axgraves","invisibleitemframes","easyarmorstands"):
    v=choose(slug)
    if any(d["dependency_type"]=="required" for d in v.get("dependencies",[])):
        raise RuntimeError(f"{slug} reports a required dependency; inspect before installing")
    files=[f for f in v["files"] if f["filename"].lower().endswith(".jar")]
    f=next((f for f in files if f["primary"]),files[0] if len(files)==1 else None)
    if f is None: raise RuntimeError(f"No unambiguous JAR for {slug}")
    url=urllib.parse.urlsplit(f["url"])
    if url.scheme!="https" or url.hostname!="cdn.modrinth.com":raise RuntimeError("Unexpected download host")
    b=get(f["url"])
    if hashlib.sha512(b).hexdigest()!=f["hashes"]["sha512"]: raise RuntimeError(f"Hash mismatch: {slug}")
    dest=out/(slug+".jar")
    dest.write_bytes(b)
    with zipfile.ZipFile(dest) as z:
        if z.testzip(): raise RuntimeError("Corrupt JAR")
        name=metadata(z)
        if installed.get(name.lower()):
            matches=installed[name.lower()]
            managed=plugins/("Aventure-"+slug+".jar")
            if matches!=[managed]:
                raise RuntimeError(f"{name} already installed outside this kit; refusing duplicate or overwrite")
        # Use the actual installed config if present; otherwise extract the
        # default config from the exact selected JAR.
        patches={}
        if slug=="gsit":
            patches={"get-up-damage":"true","allow-sit":"false","allow-sit-npc":"false","lay-rest":"false","lay-night-skip":"false","corridor-crawl":"false","double-sneak":"false","default-crawl-mode":"false"}
        elif slug=="axgraves":
            patches={"despawn-time-seconds":"86400","drop-items":"true","store-items":"true","store-xp":"false","xp-keep-percentage":"0.0","override-keep-inventory":"false","override-keep-level":"false","interact-only-own":"false","auto-equip-armor":"false"}
        if patches:
            old=plugins/name/"config.yml"
            raw=(old.read_text(encoding="utf-8-sig") if old.exists() else z.read("config.yml").decode("utf-8-sig"))
            for key,val in patches.items():
                pattern=rf"(?m)^([ \t]*{re.escape(key)}:[ \t]*)[^\r\n]*"
                raw,n=re.subn(pattern,lambda m:m.group(1)+val,raw)
                if n!=1: raise RuntimeError(f"Unrecognized config key: {name}/{key} ({n})")
            cfg=out/(slug+".yml")
            cfg.write_text(raw,encoding="utf-8")
    manifest.append({"slug":slug,"name":name,"version":v["version_number"],"game_versions":v["game_versions"],"config":bool(patches)})
    print(f"{name}: {v['version_number']} - verified SHA-512",flush=True)
(out/"manifest.json").write_text(json.dumps(manifest),encoding="utf-8")
PY
empty || die "Un joueur s'est connecte ; relancer quand le serveur est vide."
free=$(df -Pk . | awk 'NR==2{print $4}')
used=$(du -sk data | awk '{print $1}')
((free > used + 524288)) || die "Espace disque insuffisant pour une sauvegarde prudente."
backup="backups/immersion-$(date -u +%Y%m%dT%H%M%SZ)-$$"
mkdir -p "$backup"
uid=$(stat -c %u data/plugins)
gid=$(stat -c %g data/plugins)
c stop minecraft
modified=false
rollback(){
    rc=$?
    trap - EXIT
    if ((rc != 0)); then
      echo "Echec : remise en route de la configuration precedente." >&2
      if [[ "$modified" == true ]]; then
        if c stop minecraft; then
          mv data/plugins "$backup/plugins.failed"
          mv "$backup/plugins.before" data/plugins
        else
          echo "Impossible d'arreter le serveur pour restaurer les plugins." >&2
          exit 1
        fi
      fi
      ready || echo "Redemarrage impossible ; consulter mc-admin logs." >&2
      echo "Sauvegarde : $backup" >&2
    fi
    rm -rf -- "$stage"
    exit "$rc"
}
trap rollback EXIT
echo "Sauvegarde a froid du monde et des plugins..."
tar -czf "$backup/server.tar.gz.partial" .env compose.yaml data
gzip -t "$backup/server.tar.gz.partial"
mv "$backup/server.tar.gz.partial" "$backup/server.tar.gz"
cp -a data/plugins "$backup/plugins.before"
modified=true
python3 - "$stage" "$uid" "$gid" <<'PY'
import sys,pathlib,json,shutil,os
stage=pathlib.Path(sys.argv[1]); uid,gid=map(int,sys.argv[2:])
plugins=pathlib.Path("data/plugins")
for p in json.loads((stage/"manifest.json").read_text()):
    slug,name=p["slug"],p["name"]
    dest=plugins/("Aventure-"+slug+".jar")
    shutil.copyfile(stage/(slug+".jar"),dest); os.chown(dest,uid,gid); os.chmod(dest,0o644)
    if p["config"]:
        folder=plugins/name
        folder.mkdir(exist_ok=True); os.chown(folder,uid,gid)
        cfg=folder/"config.yml"
        shutil.copyfile(stage/(slug+".yml"),cfg); os.chown(cfg,uid,gid); os.chmod(cfg,0o640)
PY
ready
while IFS= read -r name; do
    result=$(r bukkit:version "$name" 2>/dev/null) || die "Plugin absent : $name"
    grep -Fiq "$name" <<<"$result" || die "Plugin non confirme : $name"
    grep -Eiq 'version[[:space:]]' <<<"$result" || die "Version du plugin non confirmee : $name"
done < <(python3 -c 'import json,sys; print("\n".join(p["name"] for p in json.load(open(sys.argv[1]))))' "$stage/manifest.json")
# The plugin list colours vary by Paper/RCON. Check fresh server log for explicit disable/error.
log=$(c logs --since 15m --no-color minecraft 2>&1 || true)
while IFS= read -r name; do
    if grep -F "$name" <<<"$log" | grep -Eiq 'Error occurred while enabling|Could not load|Disabling .* due to|Failed to enable'; then
        die "Erreur de chargement : $name"
    fi
done < <(python3 -c 'import json,sys; print("\n".join(p["name"] for p in json.load(open(sys.argv[1]))))' "$stage/manifest.json")
cp "$stage/manifest.json" "$backup/manifest.json"
# No world regeneration, no change to seed, MOTD, authentication or server properties.
modified=false
trap - EXIT
rm -rf -- "$stage"
echo "Plugins installes ; serveur redemarre. Sauvegarde : $backup"
echo "Chunky est pret mais aucune pregeneration n'a ete lancee pendant cette installation."
echo "GSit : les raccourcis crawl et empilement sont desactives ; les commandes explicites OP peuvent rester disponibles."
echo "AxGraves : 24 h, objets en tombe, XP non stockee, recuperation physique."
