# Hostinger → SX-Heberg : préparation CLI

Cette branche isolée du dépôt `LoDGG/sh` contient **uniquement un audit de préparation en lecture seule**. Elle ne modifie pas les services, ne redémarre rien et n'installe aucun paquet.

## Depuis le VPS Hostinger

```bash
curl -fsSLo /tmp/audit-vps.sh https://raw.githubusercontent.com/LoDGG/sh/vps-clone-kit/vps-clone/audit-vps.sh
sudo bash /tmp/audit-vps.sh
```

Le script affiche le chemin du rapport, par exemple `/root/hostinger-audit-20261230T130000Z.txt`.

Il inventorie l'OS, les partitions, montages et volumes, les services systemd, Docker/Compose, Nginx et les ports. Il ne collecte pas de mots de passe, de variables d'environnement Docker ni de clés privées. Les **noms de domaines, chemins, adresses IP et montages peuvent néanmoins être sensibles** : le rapport est créé avec le mode `0600` et doit rester hors GitHub.

## Ce qui n'est pas encore publié

Le kit **complet** de sauvegarde/clonage à froid (archive fournie séparément dans la conversation ChatGPT) n'est **pas** encore hébergé dans cette branche. Ne pas utiliser cet audit comme s'il réalisait la migration.

L'archive complète contient `vpsclone.py`, `LISEZ-MOI.md` et les tests. Avant toute migration, vérifier l'accès rescue chez les deux hébergeurs et effectuer une sauvegarde indépendante des données importantes.

## Avertissement

Le script d'audit est une aide à la préparation : aucune exécution sur le VPS réel n'a encore été effectuée. Le déposer sur GitHub n'en fait pas un outil validé en production.
