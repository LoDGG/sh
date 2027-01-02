# Minecraft — installation et optimisations

Minecraft Java 26.4.1, serveur Paper et clients Fabric. Aucune adresse de serveur, aucun compte, aucun secret ni seed dans ce guide.

## 1. Installation Windows

Fermer Minecraft et le launcher avant de commencer. Ouvrir PowerShell (les droits administrateur ne sont pas nécessaires). **Utiliser uniquement les commandes ci-dessous**, qui pointent vers le correctif validant le manifest Fabric. Les anciens fichiers et scripts téléchargés ne sont plus nécessaires.

### SKlauncher — léger, sans shaders

```powershell
iwr -UseBasicParsing https://raw.githubusercontent.com/LoDGG/sh/1dce7c2d8673c9f3f6d5ad6289b6f33d1f294ed6/minecraft/install-client-direct.ps1 -OutFile "$env:TEMP\mc-install.ps1" -ErrorAction Stop; powershell -NoProfile -ExecutionPolicy Bypass -File "$env:TEMP\mc-install.ps1" -Launcher SK
```

Le script prépare un dossier indépendant et vérifie les téléchargements (SHA-512). Si les fichiers précédemment installés sont identiques, ils sont réutilisés ; sinon, un dossier distinct est créé sans supprimer l'ancien. Lorsque le fichier de profils standard est présent et reconnu, le script essaie de créer l'installation Fabric automatiquement, avec une sauvegarde locale de ce fichier.

1. Rouvrir SKlauncher, sélectionner **Minecraft Vanilla Plus - Leger** et lancer le jeu.
2. Si le profil n'apparaît pas, créer une installation Fabric 26.4.1, choisir **la seule version de Fabric Loader affichée par le script**, puis coller le dossier de jeu (Ctrl+V) et enregistrer. L'installation des mods est déjà faite.

### Lunar Client — shaders

```powershell
iwr -UseBasicParsing https://raw.githubusercontent.com/LoDGG/sh/1dce7c2d8673c9f3f6d5ad6289b6f33d1f294ed6/minecraft/install-client-direct.ps1 -OutFile "$env:TEMP\mc-install.ps1" -ErrorAction Stop; powershell -NoProfile -ExecutionPolicy Bypass -File "$env:TEMP\mc-install.ps1" -Launcher Lunar -Shaders
```

Le script génère un fichier `.mrpack` corrigé et ouvre le dossier avec le fichier sélectionné. Dans Lunar : **Versions > Modpacks**, glisser ce fichier dans la fenêtre et installer le modpack comme une instance distincte. Ne pas ajouter les mêmes mods au profil Lunar Fabric préconfiguré, qui peut déjà contenir Sodium ou Iris.

### Autres options

- `-Launcher Lunar` : profil léger, sans shaders.
- `-Launcher SK -Shaders` : profil shaders, sur SKlauncher.
- `-Launcher SK -PerformanceOnly` ou `-Launcher Lunar -PerformanceOnly` : uniquement les mods de performance, pour un PC limité.
- `-NoProfile` : SKlauncher, préparer le dossier sans modifier les profils du launcher.

Les profils incluent Sodium, EntityCulling, FerriteCore et ImmediatelyFast. Le profil léger ajoute Fresh Animations et AmbientSounds ; le profil shaders ajoute Iris et Complementary Reimagined. Les modules optionnels non compatibles ou dont les dépendances sont en conflit sont signalés et omis. Vérifier la liste dans la console.

Dans le jeu : activer Fresh Animations via **Options > Packs de ressources**, et les shaders via **Options > Paramètres vidéo > Shaders** s'ils sont inclus. Commencer par une qualité faible.

Le script valide la syntaxe du générateur avant exécution, puis vérifie que le manifest contient une seule version de Fabric Loader et des chemins et empreintes de téléchargement valides. Il n'écrase pas les sauvegardes. La création automatique du profil SK dépend de la reconnaissance du format standard ; Lunar utilise son import natif. Le lancement sur les deux PC reste à vérifier.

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


## 3. Navigation (Windows / SKlauncher)

Fermer Minecraft et SKlauncher. Exécuter dans PowerShell sur chaque PC, sans réinstaller le jeu :

```powershell
iwr -UseBasicParsing https://raw.githubusercontent.com/LoDGG/sh/3299ce9bb821e5590d29fb099cd09f8616d61f17/minecraft/add-navigation.ps1 -OutFile "$env:TEMP\mc-navigation.ps1" -ErrorAction Stop; powershell -NoProfile -ExecutionPolicy Bypass -File "$env:TEMP\mc-navigation.ps1"
```

- **C** : zoom (Logical Zoom).
- **B** : nouveau waypoint ; **U** : liste des waypoints ; **Y** : paramètres de Xaero.
- Point de mort automatique. Vérifier dans les paramètres de Xaero que la minimap et le radar sont désactivés et les waypoints en jeu activés ; le script écrit les paramètres du format historique, qui peuvent être ignorés par les versions récentes.

Le correctif utilise les fichiers Fabric 26.4.1 vérifiés : Logical Zoom 0.0.38, Xaero’s Minimap 26.6.8 (XaeroLib inclus), Fabric API 0.170.1. Les URL et empreintes SHA-512 sont figées, sans résolution de dépendances Forge. Les mods déjà présents avec le même identifiant sont conservés ; la compatibilité de ces versions existantes n'est pas garantie. Aucune modification du VPS ni des sauvegardes. Les JAR et leurs métadonnées ont été contrôlés ; le lancement Windows reste à vérifier.
