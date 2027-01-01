#!/usr/bin/env bash
# Switch to a pre-screened vanilla seed without printing it.
set -Eeuo pipefail
umask 077
die(){ printf 'Erreur : %s\n' "$*" >&2; exit 1; }
[[ $EUID -eq 0 ]] || die "Lancer en root sur le VPS."
[[ ${1:-} == --new-world ]] || die "Ajouter --new-world pour confirmer un nouveau monde (ancien conserve)."
cd /opt/minecraft
unset MC_IMAGE MC_VERSION AUTO_VERSION BIND_IP RCON_PASSWORD LEVEL SEED
exec 9>/run/lock/minecraft-admin.lock
flock -w 120 9 || die "Une operation Minecraft est deja en cours."
c(){ docker compose -p minecraft "$@"; }
r(){ c exec -T minecraft rcon-cli "$@"; }
ready(){ c up -d --wait --wait-timeout 600 minecraft; }
[[ -f compose.yaml && -f .env && -f data/server.properties ]] || die "Installation Minecraft inattendue."
grep -Eq '^MC_VERSION=26\.4(\.1)?$' .env || die "Seed selectionnee pour Minecraft 26.4 / 26.4.1 uniquement."
seed='-8368275245206338753'
level=aventure_a_deux
old_level=$(sed -n 's/^level-name=//p' data/server.properties | head -n1)
[[ -n "$old_level" ]] || die "Monde actuel introuvable."
if [[ "$old_level" == "$level" ]]; then
  actual=$(r minecraft:seed 2>/dev/null || true)
  if grep -Fq -- "$seed" <<<"$actual"; then
    echo "Le monde surprise est deja actif."
    exit 0
  fi
  die "Un monde avec ce nom existe mais sa seed n'a pas ete confirmee."
fi
for p in "$level" "${level}_nether" "${level}_the_end"; do
  [[ ! -e "data/$p" ]] || die "Un monde cible existe deja ; aucune modification."
done
# Bypass EssentialsX and any other plugin overriding the list command.
players=$(r minecraft:list 2>/dev/null) || die "Serveur non disponible ; demarrer avec mc-admin start."
if ! grep -Eiq 'There (are|is) 0 (of (a max(imum)? of )?[0-9]+ )?players? online|(^|[[:space:]])0/[0-9]+ players? online' <<<"$players"; then
  printf 'Reponse du serveur : %s\n' "$players" >&2
  die "Le serveur doit etre vide avant le changement, ou le nombre de joueurs n'a pas ete confirme."
fi
# Preserve the existing sleep rule when readable; otherwise use vanilla default.
sleep_rule=$(r minecraft:gamerule minecraft:players_sleeping_percentage 2>/dev/null || true)
sleep_value=$(sed -nE 's/.*(currently set to: |currently set to | is: | is )([0-9]+).*/\2/p' <<<"$sleep_rule" | head -n1)
backup="backups/seed-switch-$(date -u +%Y%m%dT%H%M%SZ)-$$"
mkdir -p "$backup"
cp -p compose.yaml "$backup/compose.yaml"
cp -p .env "$backup/.env"
# Keep the world in its original directory. Modify only the named service's
# known environment mapping in the installed compose template.
awk -v seed="$seed" -v level="$level" '
  /^      (LEVEL|SEED):/ {next}
  /^      TYPE: PAPER[[:space:]]*$/ {
    print
    print "      LEVEL: \"" level "\""
    print "      SEED: \"" seed "\""
    n++
    next
  }
  {print}
  END {if(n!=1) exit 1}
' compose.yaml > "$backup/compose.new.yaml" || die "Format Compose inattendu."
c stop minecraft
cp -p data/server.properties "$backup/server.properties" || { ready || true; die "Sauvegarde impossible."; }
rollback(){
  rc=$?
  trap - EXIT
  if ((rc != 0)); then
    echo "Echec : restauration de la configuration et de l'ancien monde." >&2
    c stop minecraft >/dev/null 2>&1 || { echo "Arret impossible ; sauvegarde : $backup" >&2; exit 1; }
    cp -p "$backup/compose.yaml" compose.yaml
    cp -p "$backup/server.properties" data/server.properties
    ready || echo "Redemarrage de secours impossible ; lancer mc-admin start." >&2
    echo "Ancien monde conserve. Sauvegarde : $backup" >&2
  fi
  exit "$rc"
}
trap rollback EXIT
cp "$backup/compose.new.yaml" compose.yaml
c config --quiet
echo "Generation du nouveau monde, sans afficher la seed..."
ready
[[ $(sed -n 's/^level-name=//p' data/server.properties | head -n1) == "$level" ]] || die "Le nouveau monde n'a pas ete active."
actual=$(r minecraft:seed 2>/dev/null) || die "Impossible de verifier la seed."
grep -Fq -- "$seed" <<<"$actual" || die "La seed active ne correspond pas."
if [[ "$sleep_value" =~ ^[0-9]+$ ]]; then
  result=$(r minecraft:gamerule minecraft:players_sleeping_percentage "$sleep_value" 2>/dev/null || true)
  if ! grep -Fq -- "$sleep_value" <<<"$result"; then
    echo "Attention : regle de sommeil non confirmee." >&2
  fi
else
  echo "Regle de sommeil : valeur vanilla par defaut (ancienne valeur non lue)."
fi
trap - EXIT
echo "Monde surprise actif. Ancien monde intact dans son repertoire."
echo "Configuration de retour : $backup"
echo "Plugins, icone, MOTD et parametres serveur conserves."
