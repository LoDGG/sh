#!/usr/bin/env bash
# One-shot source preparation. Never shuts down the source, modifies services,
# changes DNS, or mounts external storage. All reports remain private.
set -Eeuo pipefail
umask 077
BASE=/root/vpsclone
SESSION=vps-prepare-all
SELF=$(readlink -f "$0")
[[ $EUID -eq 0 ]] || { echo "Lancer en root"; exit 1; }
install -d -m 700 "$BASE" "$BASE/runs"
status() {
  if [[ ! -s "$BASE/latest-run" ]]; then echo "Aucune préparation lancée."; return 1; fi
  local run
  run=$(cat "$BASE/latest-run")
  [[ "$run" == "$BASE/runs/"* && -d "$run" ]] || return 1
  if [[ -f "$run/summary.txt" ]]; then cat "$run/summary.txt"; else echo "Préparation en cours."; fi
  if [[ -f "$run/exit" ]]; then echo "Code final : $(cat "$run/exit")"; else echo "Statut : en cours ou interrompu (vérifier tmux)."; fi
  echo "Journal privé : $run/run.log"
}
case "${1:-start}" in
  status) status; exit ;;
  start)
    command -v tmux >/dev/null
    command -v flock >/dev/null
    [[ -s "$BASE/vpsclone.py" ]] || { echo "Kit v2 absent."; exit 1; }
    exec 8>"$BASE/launch.lock"
    flock -n 8 || { echo "Un lancement est déjà en cours."; exit 1; }
    if tmux has-session -t "$SESSION" 2>/dev/null || tmux has-session -t vps-backup 2>/dev/null; then
      echo "Une préparation ou sauvegarde est déjà en cours. Ne pas lancer deux dumps en parallèle."
      status || true; exit 0
    fi
    run=$(mktemp -d "$BASE/runs/$(date -u +%Y%m%dT%H%M%SZ).XXXXXX")
    printf '%s\n' "$run" > "$BASE/latest-run"
    tmux new-session -d -s "$SESSION" bash "$SELF" worker "$run" 8>&-
    echo "Préparation intégrale lancée en arrière-plan."
    echo "Tu peux fermer Termux. Pour consulter le bilan : bash $SELF status"
    exit ;;
  worker)
    RUN=${2:?}
    [[ "$RUN" == "$BASE/runs/"* && -d "$RUN" ]] || exit 1 ;;
  *) echo "Usage : $SELF [start|status]"; exit 2 ;;
esac
exec >>"$RUN/run.log" 2>&1
exec 9>"$BASE/prepare.lock"
flock -n 9 || { echo "Préparation déjà verrouillée"; exit 1; }
SUMMARY="$RUN/summary.txt"
: > "$SUMMARY"
result=0
finish() {
  local rc=$?
  printf '\nFin : %s\n' "$(date -u +%FT%TZ)" >> "$SUMMARY"
  printf '%s\n' "$rc" > "$RUN/exit.tmp"
  mv "$RUN/exit.tmp" "$RUN/exit"
}
trap finish EXIT
report() { printf '%s\n' "$*" >> "$SUMMARY"; printf '%s\n' "$*"; }
report "=== Préparation VPS source ==="
report "Début : $(date -u +%FT%TZ)"
expected=5b5fa00a4554320968f10caf7bf881a7f708b687dab6a4d28bb6d144d152355a
if ! printf '%s  %s\n' "$expected" "$BASE/vpsclone.py" | sha256sum -c -; then
  report "BLOQUANT : version du kit différente de la version vérifiée."; exit 1
fi
report "OK : intégrité du kit v2"
for cmd in python3 rsync ssh tmux flock findmnt findfs lsblk blkid tar gzip sha256sum systemctl; do
  if ! command -v "$cmd" >/dev/null; then report "BLOQUANT : outil absent : $cmd"; exit 1; fi
done
report "OK : outils du système disponibles"
if ! python3 "$BASE/vpsclone.py" prepare-source; then
  report "BLOQUANT : audit source non validé, sauvegarde non lancée."; exit 1
fi
report "OK : audit source actualisé et contrôlé"
# Test de fidélité rsync sur un petit jeu de fichiers artificiels uniquement.
if python3 - "$RUN" <<'PY'
import os, pathlib, subprocess, sys, tempfile
with tempfile.TemporaryDirectory(dir=sys.argv[1]) as d:
    src=pathlib.Path(d)/"src"; dst=pathlib.Path(d)/"dst"
    src.mkdir(); dst.mkdir()
    f=src/"file"; f.write_bytes(b"vpsclone test\n"); f.chmod(0o640)
    os.link(f,src/"hard"); (src/"sym").symlink_to("file")
    os.setxattr(f,"user.vpsclone_test",b"ok")
    subprocess.run(["rsync","-aHAXS","--numeric-ids",str(src)+"/",str(dst)+"/"],check=True)
    assert (dst/"file").read_bytes()==f.read_bytes()
    assert (dst/"file").stat().st_mode & 0o777==0o640
    assert (dst/"hard").stat().st_ino==(dst/"file").stat().st_ino
    assert (dst/"sym").readlink()==pathlib.Path("file")
    assert os.getxattr(dst/"file","user.vpsclone_test")==b"ok"
PY
then report "OK : test rsync local (contenu, droits, liens et xattrs)"
else report "BLOQUANT : test rsync local en échec"; result=1; fi
# Collect private diagnostics. Existing failed services are a baseline, not repaired.
df -h / /boot > "$RUN/disk.txt"
systemctl --failed --no-pager > "$RUN/failed-services.txt" || true
rsync --version > "$RUN/rsync.txt"
if command -v nginx >/dev/null; then
  if nginx -t > "$RUN/nginx.txt" 2>&1; then report "OK : syntaxe Nginx"
  else report "ATTENTION : Nginx -t en échec (voir journal privé)"; result=1; fi
fi
# New dumps only, not previously generated backups.
touch "$RUN/before-db"
if python3 "$BASE/vpsclone.py" backup-db-local; then
  if python3 - "$RUN" "$BASE/database-backups" <<'PY'
import hashlib, pathlib, subprocess, sys
run, backups=map(pathlib.Path,sys.argv[1:])
marker=(run/"before-db").stat().st_mtime_ns
files=sorted(p for p in backups.glob("*.sql.gz") if p.is_file() and p.stat().st_mtime_ns>=marker)
if not files: raise SystemExit("Pas de nouveau dump détecté")
with (run/"database-checksums.sha256").open("w") as out:
    for f in files:
        subprocess.run(["gzip","-t",str(f)],check=True)
        h=hashlib.sha256()
        with f.open("rb") as stream:
            for block in iter(lambda:stream.read(1024**2),b""): h.update(block)
        out.write(f"{h.hexdigest()}  {f}\n")
print(f"{len(files)} dump(s) gzip vérifiés et empreintes calculées")
PY
  then report "OK : PostgreSQL local sauvegardé, gzip et SHA-256 vérifiés"
  else report "BLOQUANT : vérification des dumps en échec"; result=1; fi
else report "BLOQUANT : sauvegarde PostgreSQL en échec"; result=1; fi
report "À faire hors script : sauvegarde indépendante chiffrée, snapshot Hostinger, validation du rescue cible."
report "Aucun arrêt, redémarrage, changement DNS ou montage externe effectué."
if (( result == 0 )); then report "Préparation locale terminée ; migration pas encore autorisée."
else report "Préparation terminée avec points à corriger."; fi
exit "$result"
