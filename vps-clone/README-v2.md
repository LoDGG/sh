# Kit VPS clone v2 — Ubuntu 24.04 amd64, BIOS → BIOS
## Objectif
Cloner à froid le système, les applications, données, versions Docker et configurations. Aucun redéploiement depuis Git. Le stockage NAS externe ne fait pas partie du disque système. Le /boot séparé est pris en charge via une seconde passe rsync ; GRUB/EFI, UUID, identité et réseau cible restent propres à la cible.

**Prérequis impératifs :** nouveau VPS vierge Ubuntu 24.04 amd64 en BIOS, console indépendante, vrai rescue Linux avec shell root et SSH + accès au disque en écriture, connexion source→cible via réseau, sauvegarde indépendante à disposition (chiffrée), snapshot source, accès aux deux panels. SX-Heberg propose Ubuntu 24.04, KVM et root mais le rescue/BIOS n'est pas confirmé publiquement. Ne pas acheter avant réponse ou accepter le risque d'incompatibilité. Ne pas utiliser ce kit sur un VPS UEFI sans adaptation. La version v1 ne gère pas /boot séparé : ne pas l'utiliser.

## 1 — aujourd'hui, sur Hostinger actif
Depuis le VPS, installer et lancer le fichier vpsclone.py fourni :
```bash
install -d -m 700 /root/vpsclone
# placer vpsclone.py dans /root/vpsclone (par téléchargement GitHub ou scp)
cd /root/vpsclone
python3 vpsclone.py prepare-source
python3 vpsclone.py backup-db-local
```
Le premier inventorie sans arrêter les services; le second est facultatif et détecte les conteneurs PostgreSQL actifs, les sauvegarde en gzip local privé et contrôle la fin du dump. Copier les dumps sur un support indépendant chiffré. L'audit privé /root/vpsclone/audit.json est le marqueur de la source, ne pas le publier. Le dump n'est pas une sauvegarde indépendante tant qu'il se trouve sur le VPS. Avant migration, rafraîchir l'audit et la sauvegarde. Réaliser aussi une sauvegarde indépendante des fichiers ou une archive froide comme ci-dessous. 

## 2 — nouvel hébergeur, au dernier moment
Installer Ubuntu 24.04 amd64. Vérifier SSH et console. Télécharger le même vpsclone.py, puis :
```bash
python3 vpsclone.py prepare-target --blank
```
Le script enregistre l'identité, UUID et BIOS du VPS vierge. Démarrer en rescue depuis le panel. Le disque ne doit pas être la racine actuelle. Dans le rescue, placer vpsclone.py hors du disque cible (par exemple /root/vpsclone.py). Si des outils manquent, installer dans le rescue uniquement (Ubuntu/Debian) :
```bash
apt-get update && apt-get install -y python3 rsync openssh-client openssh-server tmux curl util-linux tar
python3 vpsclone.py rescue-mount target
```
Noter le chemin affiché. Si le montage échoue, ne pas continuer. Tester le reboot en mode normal puis retour rescue si possible. L'accès SSH du rescue doit rester disponible et permettre de télécharger et d'exécuter le script. Aucun formatage automatique.

## 3 — source à froid
Faire un snapshot Hostinger et le contrôler. Actualiser l'audit. Confirmer l'arrêt seulement lorsque la cible est prête :
```bash
cd /root/vpsclone
python3 vpsclone.py prepare-source
python3 vpsclone.py stop-source --audit audit.json
# le script affiche STOP-... ; reprendre ce jeton :
python3 vpsclone.py stop-source --audit audit.json --confirm STOP-JETON --ack-backup
```
Activer le mode urgence Hostinger depuis hPanel (limite 24h), connexion SSH root avec identifiants du rescue, télécharger vpsclone.py dans le système de secours et installer les outils manquants si nécessaire. Lancer :
```bash
python3 vpsclone.py rescue-mount source
```
Noter le chemin affiché. Il est identifié par marker audit et machine-id, pas par son nom de disque. /boot est monté séparément en lecture seule. Si déjà monté, le script réutilise le bon chemin. Ne pas monter EFI ni d'autres disques sous la racine.

### Connexion entre rescues
Depuis le rescue cible, générer une clé SSH temporaire avec ssh-keygen (si aucune clé dédiée), puis l'autoriser dans le rescue source avec ssh-copy-id root@IP_SOURCE. Vérifier l'empreinte SSH host *du rescue* via la console avant de l'accepter ; ne pas désactiver StrictHostKeyChecking. Employer un alias SSH distinct si l'IP a déjà une autre empreinte. Les clés temporaires restent dans le rescue, pas sur le système source monté en lecture seule.
```bash
ssh-keygen -t ed25519 -f ~/.ssh/id_ed25519 -N ''
ssh-copy-id root@IP_SOURCE
ssh -o BatchMode=yes root@IP_SOURCE 'command -v rsync && command -v python3'
```
Ne pas écraser une clé existante ; utiliser une clé dédiée et la configuration SSH d'un alias au besoin.

### Sauvegarde indépendante à froid (si pas déjà effectuée)
Sur une troisième machine Linux disposant d'au moins 65–75 Gio libres, récupérez l'audit JSON privé depuis la source montée en lecture seule et configurez l'accès SSH authentifié au rescue. Puis :
```bash
python3 vpsclone.py backup --source root@IP_SOURCE --source-root CHEMIN_SOURCE --audit audit.json --out source-cold.tar --ack-external-mounts
sha256sum -c source-cold.tar.sha256
```
Conserver le tar en stockage chiffré; contient tous les secrets et bases. Le tar inclut le /boot séparé (hors EFI). L'archive est vérifiée en lecture, pas restaurée en VM. Ne jamais écraser ou résilier la source avant validation.

## 4 — transfert autonome depuis rescue cible
Utiliser tmux pour ne pas dépendre du téléphone :
```bash
tmux new -s clone
python3 vpsclone.py transfer --source root@IP_SOURCE --source-root CHEMIN_SOURCE --target-root CHEMIN_CIBLE --ack-external-mounts
```
Le plan télécharge l'audit privé directement, vérifie identités, version Ubuntu, architecture, disques hors ligne, boot, place, montages et permissions. **Aucune modification de la racine cible au stade plan.**
Si tout est bon ET que la sauvegarde indépendante est vérifiée :
```bash
python3 vpsclone.py transfer --source root@IP_SOURCE --source-root CHEMIN_SOURCE --target-root CHEMIN_CIBLE --ack-external-mounts --ack-backup --apply
```
Recopier le jeton CLONE affiché. Copie root puis /boot, conservation ACL/xattrs/UID/GID, rsync checksum obligatoire dans transfer, checkpoint, reconstruction initramfs/GRUB, validation sshd. Source jamais écrite par rsync. En cas d'interruption, reconnecter SSH et `tmux attach -t clone` ; si processus réellement échoué, relancer la commande après résolution. Ne pas démarrer un clone incomplet. Les fichiers de réseau/boot cible sont préservés; agent hébergeur ou paramètres applicatifs spécifiques peuvent demander correction.
Après OK, sync, démonter /boot cible si séparé puis racine cible. Démonter source séparément. Quitter rescue source et s'assurer que le VPS source est arrêté via le panel. Ne pas le laisser redémarrer à expiration des 24h. Démarrer ensuite seulement la cible. Accès SSH utilisateur identique à la source, nouvelles clés d'hôte (contrôler empreinte console). En cas de panne, console rescue, ne pas réinstaller sans diagnostic.

## 5 — validation, stockage externe, DNS
Sur le nouveau VPS actif :
```bash
cd /root/vpsclone
python3 vpsclone.py postcheck --audit audit.json --target-ip NOUVELLE_IPV4
python3 vpsclone.py ip-review --audit audit.json --old-ip ANCIENNE_IPV4
```
Dans le clone, les lignes de montage NAS sont commentées et Docker/Immich/Jellyfin et services média connus retenus par un drop-in systemd pour éviter d'écrire au mauvais endroit si le NAS est absent. Tous les chemins/données locaux restent copiés. Dès que le NAS est joignable (VPN/Tailscale, routes, identifiants valides) :
```bash
python3 vpsclone.py activate-media --apply
python3 vpsclone.py postcheck --audit audit.json --target-ip NOUVELLE_IPV4
```
Les montages sont testés avant de démarrer les services activés ; le script installe des dépendances de montage persistantes. Si NAS non disponible, laisser les services retenus arrêtés. Certaines configurations existantes sont déjà en échec ; aucun script ne prétend les réparer. Vérifier notamment Immich, Jellyfin, PM2, accès git, webhooks, SMTP, services en écoute, pare-feu, jobs périodiques et IP autorisées.
```bash
python3 vpsclone.py dns-plan --audit audit.json --old-ip ANCIENNE_IPV4 --new-ip NOUVELLE_IPV4 --out dns-plan.csv
```
Vérifier aussi IPv6 et tous les noms de domaines externes. Le script ne modifie aucun DNS : changer A/AAAA réellement liés à Hostinger après validation. Si Cloudflare/DNS API connue, automatisation distincte sur token minimal à préparer. Conserver source et sauvegarde pendant plusieurs jours. Retour arrière : éteindre cible, protéger les écritures intervenues sur cible, restaurer DNS original si modifié, redémarrer source seulement après arrêt de cible. Le clone n'est pas un backup de NAS.
 
## Validation et limites
Tests unitaires sur gardes, filtres, chemins, fstab et sécurité. Aucun test de boot VM réel dans cet environnement (pas de QEMU/KVM/rsync disponible). Les scripts ne peuvent pas vérifier le rescue SX-Heberg sans VPS ou confirmation support. 
Documentations :
- https://www.hostinger.com/support/5726577-how-to-use-emergency-mode-on-your-vps-at-hostinger/
- https://www.hostinger.com/support/8600853-vps-emergency-mode-where-to-find-files-at-hostinger/
- https://sx-heberg.fr/store/vps/vpskvm
- https://docs.sx-heberg.fr/1
- https://download.samba.org/pub/rsync/rsync.html
- https://docs.immich.app/administration/backup-and-restore/
