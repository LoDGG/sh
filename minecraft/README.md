# Minecraft — installation et optimisations

Guide générique pour **Minecraft Java 26.4.1**, avec un serveur Paper existant et des clients Fabric. Aucune adresse de serveur, aucun compte, aucun secret et aucune seed ne sont nécessaires dans ce guide.


## Installation directe SKlauncher (sans import mrpack)

Dans PowerShell :

```powershell
iwr -UseBasicParsing https://raw.githubusercontent.com/LoDGG/sh/17f8b39032ed58abe64c854a280f65989d328fa3/minecraft/install-client-direct.ps1 -OutFile "$env:TEMP\mc-direct.ps1" -ErrorAction Stop
powershell -NoProfile -ExecutionPolicy Bypass -File "$env:TEMP\mc-direct.ps1"
```

Ajouter `-Shaders` ou `-PerformanceOnly` à la dernière commande selon le profil souhaité. Le script télécharge et vérifie les fichiers dans un dossier de jeu isolé, sans modifier les installations existantes. Créer ensuite manuellement une installation Fabric 26.4.1 dans SKlauncher, sélectionner la version du loader affichée et coller le chemin du dossier de jeu (copié dans le presse-papiers). Le script ne crée pas le profil SKlauncher lui-même. Activer Fresh Animations dans les packs de ressources. En cas de réinstallation, renommer le dossier existant pour préserver les sauvegardes. Le lancement en jeu reste à tester.

## 1. PC Windows : choisir un profil

Le générateur télécharge les métadonnées des versions sur Modrinth et crée un fichier `.mrpack` dans le dossier Téléchargements. Il ne modifie pas une installation Minecraft existante et n'installe aucun mod sur le serveur.

### Profil léger — recommandé

Sodium, EntityCulling, FerriteCore et ImmediatelyFast, plus AmbientSounds et Fresh Animations (avec leurs dépendances compatibles). Sans shaders.

Ouvrir PowerShell et copier-coller :

```powershell
iwr -UseBasicParsing https://raw.githubusercontent.com/LoDGG/sh/89dc5d8084656976ff32169859bf62877ed56159/minecraft/create-client-pack.ps1 -OutFile "$env:TEMP\mc-client.ps1" -ErrorAction Stop
powershell -NoProfile -ExecutionPolicy Bypass -File "$env:TEMP\mc-client.ps1"
```

### Profil shaders — PC avec carte graphique adaptée

Même profil, avec Iris et Complementary Reimagined si leurs dépendances sont compatibles.

```powershell
iwr -UseBasicParsing https://raw.githubusercontent.com/LoDGG/sh/89dc5d8084656976ff32169859bf62877ed56159/minecraft/create-client-pack.ps1 -OutFile "$env:TEMP\mc-client.ps1" -ErrorAction Stop
powershell -NoProfile -ExecutionPolicy Bypass -File "$env:TEMP\mc-client.ps1" -Shaders
```

### Profil performance uniquement — PC limité

Uniquement les optimisations de rendu et de mémoire, sans les ajouts esthétiques ou audio.

```powershell
iwr -UseBasicParsing https://raw.githubusercontent.com/LoDGG/sh/89dc5d8084656976ff32169859bf62877ed56159/minecraft/create-client-pack.ps1 -OutFile "$env:TEMP\mc-client.ps1" -ErrorAction Stop
powershell -NoProfile -ExecutionPolicy Bypass -File "$env:TEMP\mc-client.ps1" -PerformanceOnly
```

L'option ExecutionPolicy Bypass s'applique uniquement au processus PowerShell lancé par ces commandes ; elle ne change pas la politique globale de Windows.

### Installer et jouer

1. Dans un launcher compatible avec les modpacks Modrinth, importer le fichier `Aventure-a-deux-26.4.1-*.mrpack` créé dans Téléchargements (ou dans le dossier utilisateur si Téléchargements n'existe pas).
2. Créer une instance Fabric distincte en 26.4.1. Sur Lunar Client, utiliser l'import de modpack s'il est proposé. Ne pas fusionner les fichiers avec un profil Lunar déjà préconfiguré, qui peut contenir Sodium ou d'autres optimisations.
3. Lancer Minecraft. Activer Fresh Animations dans **Options > Packs de ressources**, s'il a été inclus.
4. Pour le profil shaders, activer Complementary Reimagined via **Options > Paramètres vidéo > Shaders**. Commencer par un niveau faible et désactiver les shaders si les FPS deviennent instables.
5. Se connecter au serveur avec son adresse habituelle, fournie séparément.

Les ajouts optionnels sans release compatible ou avec dépendance conflictuelle sont omis et signalés dans la console. L'absence de Sodium bloque la création du modpack. Les versions sont résolues dynamiquement : une annonce de compatibilité 26.4.x n'est pas une garantie de fonctionnement conjoint. En cas de problème, tester d'abord le profil performance uniquement.

## 2. Serveur Paper existant

Les clients Fabric peuvent rejoindre le serveur Paper sans installer Fabric ni les mods graphiques sur le VPS.

Déconnecter tous les joueurs, puis exécuter en root sur le VPS :

```bash
curl -fsSL https://raw.githubusercontent.com/LoDGG/sh/df7875d27a0df1fce815b3baf1a9c74c64087860/minecraft/install-immersion.sh -o /tmp/mc-immersion.sh && bash /tmp/mc-immersion.sh
```

Le script installe GSit, Chunky, AxGraves, Invisible Item Frames et EasyArmorStands. Il vérifie les téléchargements, sauvegarde le serveur avant modification et prévoit une restauration des anciens plugins si le contrôle de démarrage échoue. Il ne change ni le monde, ni la seed, ni les paramètres de connexion.

Ce script vise une installation Paper 26.4.1 existante dans `/opt/minecraft` gérée par `mc-admin`. Il ne réinstalle pas le serveur. Les tombes conservent les objets pendant 24 heures ; l'expérience n'est pas stockée dans les tombes.

### Prégénération facultative du terrain

À faire hors session, particulièrement sur un VPS limité. Ces commandes ne modifient pas la seed et ne nécessitent pas de révéler la carte.

```bash
mc-admin console chunky world "$(sed -n 's/^level-name=//p' /opt/minecraft/data/server.properties)"
mc-admin console chunky spawn
mc-admin console chunky radius 512
mc-admin console chunky start
```

Pour suspendre la génération : `mc-admin console chunky pause`. Pour reprendre : `mc-admin console chunky continue`.

### Diagnostic

```bash
mc-admin doctor
mc-admin console spark tps
```

Un serveur stable vise environ 20 TPS. Si les FPS sont faibles alors que les TPS restent stables, agir en priorité sur les réglages graphiques et la distance d'affichage du PC. En présence de lags serveur, éviter de lancer Chunky pendant les sessions et contrôler la mémoire disponible.

### Limites

Les scripts sont destinés à cette version de Minecraft. La résolution des fichiers se fait à l'exécution ; la compatibilité effective dépend des releases disponibles et du launcher. Aucun profil ne doit être fusionné avec des mods déjà présents sans vérifier les doublons.
