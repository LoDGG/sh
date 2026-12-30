# VPS clone kit v2

Kit de clonage hors ligne pour Ubuntu 24.04 amd64 BIOS. [Guide complet](README-v2.md) · [Code](vpsclone-v2.py) · [Tests](TESTS-v2.txt).

## Préparation de la source active uniquement

```bash
curl -fsSLo /tmp/vpsclone-install.sh https://raw.githubusercontent.com/LoDGG/sh/b046f120cdeb1fadbb6784261fc4331cfd81c8e4/vps-clone/install-v2.sh
bash /tmp/vpsclone-install.sh prepare-source
```

L'installateur vérifie le SHA-256 du programme. L'inventaire est privé; aucun service arrêté. Le kit v2 prend en charge /boot séparé. Le script historique audit-vps.sh a été corrigé pour omettre les options de montage sensibles.

**Ne pas démarrer la migration avant vérification des deux rescues et sauvegarde indépendante.** Le rescue SX-Heberg n'est pas confirmé par sa documentation publique. Le kit n'a pas été testé sur une VM complète ni sur les serveurs réels. Aucun audit, identifiant, secret ni donnée client ne doit être publié ici.
