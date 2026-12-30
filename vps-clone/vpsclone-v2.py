#!/usr/bin/env python3
"""Offline VPS filesystem clone. Requires GNU/Linux, Python >=3.8, root for disk work."""
import argparse
import datetime as dt
import csv
import hashlib
import gzip
import ipaddress
import json
import os
from pathlib import Path
import re
import shlex
import shutil
import stat
import subprocess as sp
import sys
import tempfile

VERSION = "2.0"
REMOTE_FS = {"nfs", "nfs4", "cifs", "smb3", "fuse.sshfs", "sshfs", "fuse.rclone", "rclone", "davfs", "fuse.davfs", "ceph", "fuse.ceph"}
ROOT_FS = {"ext4", "xfs"}
PROTECTED = [
    "/dev/***", "/proc/***", "/sys/***", "/run/***", "/tmp/***",
    "/lost+found", "/boot/efi/***", "/boot/grub/***",
    "/etc/fstab", "/etc/crypttab", "/etc/default/grub", "/etc/default/grub.d/***",
    "/etc/initramfs-tools/conf.d/resume", "/etc/machine-id", "/var/lib/dbus/machine-id",
    "/var/lib/systemd/random-seed", "/etc/hostname", "/etc/hosts",
    "/etc/resolv.conf", "/etc/netplan/***", "/etc/network/***",
    "/etc/systemd/network/***", "/etc/NetworkManager/***", "/var/lib/NetworkManager/***",
    "/etc/cloud/***", "/var/lib/cloud/***", "/etc/ssh/ssh_host_*",
    "/etc/udev/rules.d/70-persistent-net.rules",
    "/swapfile", "/swap.img", "/.vpsclone-target.json", "/.vpsclone-backup/***",
    "/.vpsclone-partial/***",
]
SSH = ["ssh", "-o", "BatchMode=yes", "-o", "StrictHostKeyChecking=yes", "-o", "ConnectTimeout=15", "-o", "ServerAliveInterval=30", "-o", "ServerAliveCountMax=4"]

class Stop(Exception):
    pass

def need(ok, msg):
    if not ok:
        raise Stop(msg)

def root_required():
    need(os.geteuid() == 0, "Exécuter en root (sudo).")

def cmd(args, check=True, **kw):
    return sp.run(args, check=check, **kw)

def get(args, required=True):
    try:
        return cmd(args, stdout=sp.PIPE, stderr=sp.PIPE, text=True).stdout.strip()
    except (OSError, sp.CalledProcessError) as exc:
        if required:
            raise Stop("Commande impossible : " + shlex.join(args)) from exc
        return None

def require(*names):
    for name in names:
        need(shutil.which(name), "Commande manquante : " + name)

def read(root, rel):
    p = root / rel
    need(p.is_file() and not p.is_symlink(), "Fichier absent ou lien inattendu : " + str(p))
    return p.read_text(errors="strict")

def machine_id(root):
    value = read(root, "etc/machine-id").strip()
    need(re.fullmatch(r"[a-f0-9]{32}", value), "machine-id vide ou invalide")
    return value

def os_release(root):
    p = root / "etc/os-release"
    if p.is_symlink():
        link = os.readlink(p)
        p = root / link.lstrip("/") if link.startswith("/") else p.parent / link
        p = p.resolve()
        need(p.is_relative_to(root) if hasattr(p, "is_relative_to") else os.path.commonpath([str(p), str(root)]) == str(root), "os-release hors racine")
    values = {}
    for line in p.read_text().splitlines():
        if "=" in line and not line.startswith("#"):
            key, val = line.split("=", 1)
            parts = shlex.split(val)
            values[key] = parts[0] if parts else ""
    return {"id": values.get("ID"), "version": values.get("VERSION_ID")}

def parse_fstab(content):
    records = []
    for line in content.splitlines():
        if not line.strip() or line.lstrip().startswith("#"):
            continue
        fields = line.split()
        if len(fields) < 4:
            raise Stop("Entrée fstab non reconnue ; vérification manuelle nécessaire")
        records.append({"src": fields[0], "mount": fields[1], "fs": fields[2],
                        "opts": fields[3], "line": line})
    return records

def fstab(root):
    return parse_fstab(read(root, "etc/fstab"))

def classify(records, role):
    roots = [r for r in records if r["mount"] == "/"]
    need(len(roots) == 1, "fstab : une seule entrée racine / obligatoire")
    external, swap = [], []
    for rec in records:
        mp, fs, src = rec["mount"], rec["fs"], rec["src"]
        opts = set(rec["opts"].split(","))
        if fs == "swap":
            if src.startswith("/") and not src.startswith("/dev/"):
                need(re.fullmatch(r"/[A-Za-z0-9_./-]+", src) and ".." not in Path(src).parts,
                     "Chemin de swap non reconnu")
                swap.append(src)
        elif mp in ("/", "/boot", "/boot/efi"):
            if mp == "/boot": need(fs in ROOT_FS, "/boot doit être ext4/xfs")
            continue
        elif fs in REMOTE_FS or "bind" in opts or "rbind" in opts:
            need(role == "source", "Le VPS cible doit être vierge, sans montage externe")
            # Preserve remote/bind entries: user explicitly acknowledges endpoint accessibility.
            external.append(rec)
        else:
            raise Stop("fstab : montage non pris en charge automatiquement : " + mp + " (" + fs + ")")
    return external, swap

def mount_data():
    raw = json.loads(get(["findmnt", "--json", "--list", "-o", "TARGET,SOURCE,FSTYPE,OPTIONS"]))
    return raw.get("filesystems", [])

def under(path, base):
    return path == base or path.startswith(base.rstrip("/") + "/")

def mounted_root(value, readonly):
    base = Path(value)
    need(base.is_absolute() and not base.is_symlink(), "Utiliser un chemin absolu sans lien symbolique")
    root = base.resolve(strict=True)
    name = str(root)
    need(re.fullmatch(r"/[A-Za-z0-9_./-]+", name), "Chemin de montage non standard")
    need(name.startswith("/mnt/") or name == "/mnt" or name.startswith("/target/") or name == "/target",
         "Racine hors ligne attendue sous /mnt ou /target ; jamais /")
    need(root != Path("/"), "INTERDIT : racine du système actif")
    mounts = mount_data()
    entries = [m for m in mounts if m["target"] == name]
    need(len(entries) == 1, "Le chemin doit être un point de montage exact")
    entry = entries[0]
    need(entry["fstype"] in ROOT_FS and entry["source"].startswith("/dev/"),
         "Seules racines ext4/xfs sur périphérique bloc supportées")
    active = next((m for m in mounts if m["target"] == "/"), {})
    need(entry["source"] != active.get("source") and root.stat().st_dev != Path("/").stat().st_dev,
         "Le disque monté doit être distinct du système rescue actif")
    children = [m["target"] for m in mounts if m["target"] not in (name, name+"/boot") and under(m["target"], name)]
    need(not children, "Démonter d'abord les sous-montages (dont EFI) : " + ", ".join(children))
    opts = set(entry["options"].split(","))
    need(("ro" if readonly else "rw") in opts, "Source requise en lecture seule" if readonly else "Cible requise en lecture/écriture")
    return root, entry

def verify_root_fstab(root, entry, records, mountpoint="/"):
    spec = next(r["src"] for r in records if r["mount"] == mountpoint)
    if spec.startswith("/dev/"):
        device = spec
    elif spec.startswith(("UUID=", "LABEL=", "PARTUUID=", "PARTLABEL=")):
        device = get(["findfs", spec])
    else:
        raise Stop("Racine fstab non identifiable : " + spec)
    need(os.path.realpath(device) == os.path.realpath(entry["source"]),
         "Le périphérique fstab ne correspond pas au disque monté")

def check_disk(root, entry, role, archive_copy=False):
    rel = os_release(root)
    need(rel["id"] == "ubuntu" and rel["version"], "Kit v1 : Ubuntu uniquement")
    records = fstab(root)
    # A previous copy may already have merged remote mounts into fstab. Read
    # the original target fstab from the guarded checkpoint for retry.
    if role == "target" and (root / ".vpsclone-backup/target.json").exists():
        info = json.loads(read(root, ".vpsclone-backup/target.json"))
        need(info.get("machine_id") == machine_id(root), "Checkpoint cible incohérent")
        records = parse_fstab(read(root, ".vpsclone-backup/fstab.original"))
    if not archive_copy:
        verify_root_fstab(root, entry, records)
    external, swap = classify(records, role)
    crypt = root / "etc/crypttab"
    if crypt.exists():
        need(not any(l.strip() and not l.lstrip().startswith("#") for l in crypt.read_text().splitlines()),
             "crypttab active : chiffrement non pris en charge")
    boot_rows = [r for r in records if r["mount"] == "/boot"]
    boot_entries = [m for m in mount_data() if m["target"] == str(root/"boot")]
    need(len(boot_rows) <= 1 and len(boot_entries) <= 1, "/boot ambigu")
    if not archive_copy:
        need(bool(boot_rows) == bool(boot_entries), "/boot séparé : montage hors ligne obligatoire")
        if boot_entries:
            b = boot_entries[0]
            need(b["fstype"] in ROOT_FS and b["source"].startswith("/dev/"), "/boot invalide")
            need(("ro" if role=="source" else "rw") in b["options"].split(","), "Mode de montage /boot incorrect")
            verify_root_fstab(root,b,records,"/boot")
    # Target GRUB/EFI stay intact; source kernels are copied separately.
    kernels = sorted(p.name[8:] for p in (root / "boot").glob("vmlinuz-*")
                     if p.is_file() and (root / "lib/modules" / p.name[8:]).is_dir()
                     and (root / "boot" / ("initrd.img-"+p.name[8:])).is_file())
    need(kernels, "Aucun noyau et modules assortis trouvés dans la racine")
    if role == "target":
        need((root / "boot/grub").is_dir(), "Cible sans GRUB standard")
    # architecture is based on the actual root executable, not rescue OS
    elf = (root / "usr/bin/bash").read_bytes()[:20]
    need(elf[:4] == b"\x7fELF" and elf[4:6] == b"\x02\x01" and elf[18:20] == b"\x3e\x00",
         "Kit v1 : Ubuntu amd64 seulement")
    return {"machine_id": machine_id(root), "os": rel, "kernels": kernels,
            "external": external, "swap": swap, "has_efi": any(r["mount"] == "/boot/efi" for r in records),
            "root_fs": entry["fstype"], "device": entry["source"], "boot_separate": bool(boot_entries), "boot_used": int(get(["du","-sx","--block-size=1",str(root/"boot")]).split()[0])}

def json_write(path, data):
    path = Path(path)
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    with os.fdopen(fd, "w") as f:
        json.dump(data, f, indent=2, ensure_ascii=False)
        f.write("\n")

def audit(args):
    root_required()
    r = Path("/")
    require("findmnt", "df", "du")
    records = fstab(r)
    unsupported = None
    try:
        external, swap = classify(records, "source")
    except Stop as exc:
        unsupported = str(exc)
        external, swap = [], []
    mounted = mount_data()
    mounts = []
    root_dev = next((m["source"].split("[")[0] for m in mounted if m["target"] == "/"), "")
    for m in mounted:
        mp, fs, source = m["target"], m["fstype"], m["source"]
        if mp == "/" or mp in ("/boot", "/boot/efi") or under(mp, "/run") or under(mp, "/proc") or under(mp, "/sys") or under(mp, "/dev"):
            continue
        if fs in ("overlay", "tmpfs", "nsfs", "cgroup", "cgroup2", "squashfs", "tracefs", "debugfs", "securityfs", "autofs", "fusectl"):
            continue
        if source.startswith("/dev/loop"):
            continue
        mounts.append({"target": mp, "fs": fs, "local_block": source.startswith("/dev/") and source.split("[")[0] != root_dev})
    packages = get(["dpkg-query", "-W", "-f=${Package} ${Version}\n"], False)
    unit = get(["systemctl", "list-units", "--type=service", "--state=running", "--no-pager", "--no-legend", "--plain"], False)
    enabled = get(["systemctl", "list-unit-files", "--type=service,timer", "--state=enabled", "--no-pager", "--no-legend"], False)
    containers = get(["docker", "ps", "-a", "--format", "{{.Names}}\t{{.Image}}\t{{.Status}}"], False) if shutil.which("docker") else None
    compose = get(["docker", "compose", "ls", "--all", "--format", "json"], False) if shutil.which("docker") else None
    docker_details = []
    if shutil.which("docker"):
        ids = get(["docker","ps","-aq"],False) or ""
        if ids:
            raw = get(["docker","inspect"]+ids.split(),False)
            if raw:
                for c in json.loads(raw):
                    docker_details.append({"name":c.get("Name","").lstrip("/"),
                        "running":c.get("State",{}).get("Running",False),
                        "health":c.get("State",{}).get("Health",{}).get("Status"),
                        "image":c.get("Config",{}).get("Image"),
                        "mounts":[{k:m.get(k) for k in ("Type","Source","Destination","RW")} for m in c.get("Mounts",[])]})
    dns = []
    if shutil.which("nginx"):
        # Only the names, not the full config (could include secrets).
        result = sp.run(["nginx", "-T"], stdout=sp.PIPE, stderr=sp.PIPE, text=True)
        if result.returncode == 0:
            dns = sorted(set(n for stanza in re.findall(r"(?m)^\s*server_name\s+([^;]+);", result.stdout)
                             for n in stanza.split() if n not in ("_", "localhost") and not n.startswith(("$", "~"))))
    q = shutil.disk_usage("/")
    out = {"version": VERSION, "timestamp_utc": dt.datetime.now(dt.timezone.utc).isoformat(),
           "machine_id": machine_id(r), "os": os_release(r), "arch": get(["uname","-m"]),
           "hostname": get(["hostname"]), "kernel": get(["uname","-r"]), "boot_mode": "uefi" if Path("/sys/firmware/efi").exists() else "bios", "failed_units": get(["systemctl","--failed","--no-legend","--plain"],False),
           "disk_used_bytes": q.used, "disk_total_bytes": q.total,
           "mounts_review": mounts, "unsupported_fstab": unsupported, "fstab_external": [{"target": x["mount"], "fs": x["fs"]} for x in external],
           "swap_paths": swap, "ip_addresses": get(["ip","-br","address"], False),
           "listening_ports": get(["ss","-lntup"], False), "active_services": unit,
           "enabled_units": enabled, "timers": get(["systemctl","list-timers","--all","--no-pager"], False),
           "containers": containers, "docker_details":docker_details, "compose_projects": compose,
           "docker_root": get(["docker","info","--format","{{.DockerRootDir}}"], False) if shutil.which("docker") else None,
           "nginx_names": dns, "packages": packages}
    json_write(args.output, out)
    print("Inventaire privé créé : " + args.output)
    print("Aucun service arrêté ; aucune configuration modifiée.")
    if unsupported: print("Point bloquant à résoudre avant clonage : "+unsupported)
    if mounts or external:
        print("Montages non copiés automatiquement : vérifier mounts_review / fstab_external.")

def load_audit(path):
    data = json.loads(Path(path).read_text())
    need(re.fullmatch(r"[a-f0-9]{32}", data.get("machine_id","")), "Inventaire invalide")
    need(data.get("os",{}).get("id") == "ubuntu" and data.get("arch") == "x86_64", "Inventaire incompatible")
    return data

def source_metadata(rootstr, expected, archive_copy=False):
    root_required()
    require("findmnt", "findfs", "du", "rsync")
    root, entry = mounted_root(rootstr, True)
    data = check_disk(root, entry, "source", archive_copy=archive_copy)
    need(data["machine_id"] == expected, "Ce disque n'est pas le Hostinger audité")
    data["used_bytes"] = int(get(["du", "-sx", "--block-size=1", str(root)]).split()[0])
    data["root"] = str(root)
    data["hosts"] = read(root,"etc/hosts")
    return data

def ssh_host(host):
    need(re.fullmatch(r"(?:[a-zA-Z0-9_.-]+@)?[a-zA-Z0-9][a-zA-Z0-9_.-]*", host), "Utilisez un alias SSH ou root@IPv4, pas d'options ni de mot de passe.")
    return SSH + [host]

def remote_meta(args, audit_data):
    # Execute exact same checked source code over SSH, no remote install or mutation.
    command = shlex.join(["python3", "-", "_source", "--root", args.source_root,
                           "--expected", audit_data["machine_id"]])
    p = cmd(ssh_host(args.source) + [command], input=Path(__file__).read_bytes(), stdout=sp.PIPE)
    return json.loads(p.stdout)

def check_mount_ack(audit_data, source, ack):
    mounts = audit_data.get("mounts_review", [])
    local = [x["target"] for x in mounts if x.get("local_block")]
    need(not local, "Disque local distinct détecté : copie séparée nécessaire : " + ", ".join(local))
    external = source.get("external", [])
    if mounts or external:
        need(ack, "Montages externes/bind détectés : vérifier inventaire puis --ack-external-mounts (contenus distants non copiés).")
    need(not audit_data.get("unsupported_fstab"), "Inventaire fstab bloquant ; corriger ou faire examiner la configuration et refaire audit")
    # Compare visible fstab mounts at audit time, if any live mounted outside fstab report for manual reactivation.
    return sorted(set([m["target"] for m in mounts] + [e["mount"] for e in external]))

def filters(source, target):
    return PROTECTED + ["/boot/***"] + sorted(set(source["swap"] + target["swap"]))

def merged_fstab(current, source):
    rows = current.rstrip() + "\n"
    if source["external"]:
        rows += "\n# Montages externes de la source : désactivés au boot, activation explicite\n"
        rows += "\n".join("# VPSCLONE " + r["line"] for r in source["external"]) + "\n"
    return rows

def merge_hosts(target_text, source_text, audit_data):
    # Preserve new machine hostname/IP and standard entries. Append unambiguous
    # custom names from source. Old machine address aliases demand explicit review.
    def parse(text):
        for line in text.splitlines():
            raw=line.split("#",1)[0].split()
            if len(raw)<2: continue
            try: ip=ipaddress.ip_address(raw[0])
            except ValueError: continue
            yield ip,raw[1:]
    known={n.lower():ip for ip,names in parse(target_text) for n in names}
    oldips=set()
    for addr in re.findall(r"(?<!\S)([0-9A-Fa-f:.]+/\d+)(?!\S)",audit_data.get("ip_addresses") or ""):
        try:
            ip=ipaddress.ip_interface(addr).ip
            if not ip.is_loopback: oldips.add(ip)
        except ValueError: pass
    additions=[]; review=[]
    for ip,names in parse(source_text):
        pending=[]
        for n in names:
            key=n.lower()
            if key in known:
                if known[key] != ip and key not in {"localhost","ip6-localhost","ip6-loopback"}:
                    review.append(f"{ip} {n} (cible conserve {known[key]})")
                continue
            if ip in oldips:
                review.append(f"{ip} {n} (ancienne IP ; adapter si nécessaire)")
                continue
            pending.append(n); known[key]=ip
        if pending: additions.append(str(ip)+" "+ " ".join(pending))
    return target_text.rstrip()+"\n"+("\n# Alias conservés de Hostinger\n"+"\n".join(additions)+"\n" if additions else ""),review

def write_atomic(path, text):
    mode = stat.S_IMODE(path.stat().st_mode)
    with tempfile.NamedTemporaryFile(mode="w", dir=path.parent, delete=False) as f:
        name = f.name
        os.fchmod(f.fileno(), mode)
        f.write(text)
        f.flush()
        os.fsync(f.fileno())
    os.replace(name, path)

def checkpoint(root):
    # Survives rescue reboot, on destination only. Protected against rsync.
    path = root / ".vpsclone-backup"
    need(not path.is_symlink(), "Checkpoint cible est un lien")
    path.mkdir(mode=0o700, exist_ok=True)
    need(path.is_dir(), "Répertoire de checkpoint invalide")
    return path

def save_target(root, target, source):
    path = checkpoint(root)
    meta = path / "target.json"
    if meta.exists():
        old = json.loads(meta.read_text())
        need(old["machine_id"] == target["machine_id"] and old["source_id"] == source["machine_id"], "Checkpoint d'un autre clonage")
        saved = read(path, "fstab.original")
        need((path/"boot-network.tar").is_file() and (path/"hosts.original").is_file(), "Checkpoint incomplet : examen manuel")
        return path, saved
    # Keep original target fstab so repeat runs do not duplicate remote mounts.
    saved = read(root, "etc/fstab")
    json_write(meta, {"machine_id": target["machine_id"], "source_id": source["machine_id"], "os": target["os"]})
    (path / "fstab.original").write_text(saved)
    (path / "hosts.original").write_text(read(root,"etc/hosts"))
    # Capture target protected config in independent archive inside root, no secrets exposed.
    config = ["etc/fstab", "etc/hosts", "etc/hostname", "etc/netplan", "etc/network",
              "etc/systemd/network", "etc/cloud", "etc/ssh", "etc/machine-id", "boot/grub"]
    config = [x for x in config if (root / x).exists()]
    cmd(["tar","-C",str(root),"-cpf",str(path / "boot-network.tar")] + config)
    os.chmod(path / "boot-network.tar", 0o600)
    return path, saved

def rsync_args(source_location, root, excluded, dry=False, checksum=False):
    a = ["rsync","-aHAXSx","--protect-args","--numeric-ids","--delete-delay","--partial-dir=.vpsclone-partial",
         "--info=progress2,stats2"]
    if dry:
        a += ["--dry-run","--itemize-changes"]
    if checksum:
        a += ["--checksum"]
    # /etc/hosts & network reproducibility: source differences report, never overwritten.
    for pattern in excluded:
        a.extend(["--exclude",pattern])
    a += ["-e",shlex.join(SSH), "--", source_location, str(root)+"/"]
    return a

def bind_chroot(root):
    mounted = []
    try:
        for directory in ("dev","proc","sys"):
            dest = root / directory
            need(dest.is_dir() and not dest.is_symlink(), "Répertoire chroot invalide : " + str(dest))
            cmd(["mount","--rbind","/"+directory,str(dest)])
            mounted.append(dest)
            cmd(["mount","--make-rslave",str(dest)])
        run_dir = root / "run"
        need(run_dir.is_dir() and not run_dir.is_symlink(), "Répertoire run invalide")
        cmd(["mount","-t","tmpfs","-o","mode=755,nosuid,nodev","tmpfs",str(run_dir)])
        mounted.append(run_dir)
        (run_dir / "sshd").mkdir(mode=0o755)
        cmd(["chroot",str(root),"/usr/sbin/update-initramfs","-u","-k","all"])
        # Avoid os-prober accidentally detecting the rescue OS; GRUB_DISABLE_OS_PROBER default can differ.
        cfg = root / "etc/default/grub.d"
        cfg.mkdir(exist_ok=True)
        temp = cfg / "99-vpsclone-no-os-prober.cfg"
        need(not temp.exists(), "Le fichier temporaire grub existe déjà")
        temp.write_text("GRUB_DISABLE_OS_PROBER=true\n")
        try:
            cmd(["chroot",str(root),"/usr/sbin/update-grub"])
        finally:
            temp.unlink(missing_ok=True)
        cmd(["chroot",str(root),"/usr/sbin/sshd","-t"])
    finally:
        errors = []
        for dest in reversed(mounted):
            if cmd(["umount","-R",str(dest)],check=False).returncode:
                errors.append(str(dest))
        need(not errors, "Sous-montages à démonter manuellement : " + ", ".join(errors))

def clone(args):
    root_required()
    require("rsync","findmnt","findfs","du","mount","umount","chroot","tar","ssh")
    a = load_audit(args.audit)
    # Source may be an independently restored tree on an offline read-only partition.
    need(not (args.local_source and args.source), "Choisir une seule source (locale ou SSH)")
    need(not args.apply or not args.dry_run, "Ne pas combiner --apply et --dry-run")
    if args.local_source:
        source = source_metadata(args.local_source, a["machine_id"], archive_copy=True)
        location = source["root"] + "/"
    else:
        need(args.source and args.source_root, "Indiquer --source et --source-root")
        source = remote_meta(args,a)
        location = args.source + ":" + source["root"] + "/"
    if args.local_source:
        need(Path(args.local_source).resolve() != Path(args.target_root).resolve(), "Source et cible identiques")
    root, entry = mounted_root(args.target_root, False)
    target = check_disk(root, entry, "target")
    need(source["machine_id"] != target["machine_id"], "INTERDIT : identités source/cible identiques")
    need(source["os"] == a["os"] == target["os"], "Installer exactement la même version Ubuntu sur la cible")
    need(source["used_bytes"] + 1024**3 <= shutil.disk_usage(root).free or (root / ".vpsclone-backup/target.json").is_file(),
         "Espace libre sur la cible insuffisant (marge de 1 Gio exigée)")
    # Actual boot mode from normal boots, not existence of an EFI partition.
    marker = json.loads(read(root,".vpsclone-target.json"))
    need(marker.get("machine_id") == target["machine_id"], "Cible non préparée ou identité incorrecte")
    need(marker.get("boot_mode") == a.get("boot_mode") == "bios", "Ce kit valide uniquement BIOS → BIOS")
    need(marker.get("root_uuid") == get(["blkid","-s","UUID","-o","value",target["device"]]), "UUID cible différent")
    need(source["boot_used"] + 128*1024**2 <= shutil.disk_usage(root/"boot").free + target["boot_used"], "Espace /boot insuffisant")
    need(source["used_bytes"] + (source["boot_used"] if source["boot_separate"] and not target["boot_separate"] else 0) + 1024**3 <= shutil.disk_usage(root).free or (root/".vpsclone-backup/target.json").is_file(), "Racine cible trop petite")

    mounts = check_mount_ack(a, source, args.ack_external_mounts)
    token = "CLONE-" + target["machine_id"][:12]
    print("Source audité : " + a["hostname"] + " ; données allouées %.2f Gio" % (source["used_bytes"]/1024**3))
    print("Cible hors ligne : " + str(root) + " (" + target["device"] + ")")
    print("Ubuntu " + target["os"]["version"] + " ; montages à vérifier : " + (", ".join(mounts) or "aucun"))
    print("Le contenu cible sera remplacé (source intacte).")
    print("Jeton cible : " + token, flush=True)
    excluded = filters(source,target)
    if not args.apply:
        print("SIMULATION : pas de modification. Ajoutez --apply --confirm " + token, flush=True)
        if args.dry_run:
            cmd(rsync_args(location,root,excluded,dry=True))
            cmd(rsync_args(location+"boot/",root/"boot",["/grub/***","/efi/***","/lost+found"],dry=True))
        return
    need(args.confirm == token, "Confirmation incorrecte : copier le jeton du plan")
    need(args.ack_backup, "Confirmer la sauvegarde indépendante/snapshot vérifiée et console rescue : --ack-backup")
    # Readable source and target identity checked again; only destination disk is mutated.
    path, orig = save_target(root,target,source)
    need(not list(path.glob("complete-*.json")), "Ce disque contient déjà un clonage terminé ; ne pas écraser")
    if args.local_source:
        need(Path(source["root"]).stat().st_dev != root.stat().st_dev, "Source et cible sur même filesystem")
    # Separate passes even when /boot is integrated into the root.
    # This avoids crossing another filesystem with -x, or copying source GRUB/EFI.
    for src,dst,patterns in ((location,root,excluded),
                             (location+"boot/",root/"boot",["/grub/***","/efi/***","/lost+found"])):
        cmd(rsync_args(src,dst,patterns))
        verify = rsync_args(src,dst,patterns,dry=True,checksum=args.checksum)
        verify = [x for x in verify if x not in ("--info=progress2,stats2","--itemize-changes")]
        verify[1:1] = ["--out-format=VPSCLONE_DIFF:%i %n%L"]
        result = cmd(verify,stdout=sp.PIPE,text=True)
        diffs = [ln for ln in result.stdout.splitlines() if ln.startswith(("*deleting","VPSCLONE_DIFF:"))]
        need(not diffs, "La vérification rsync signale encore des différences (relancer)")
    # Retain original target network and root UUID. Preserve only explicitly supported external fstab entries.
    write_atomic(root / "etc/fstab", merged_fstab(orig,source))
    hosts, review = merge_hosts(read(path,"hosts.original"), source["hosts"], a)
    write_atomic(root/"etc/hosts",hosts)
    if review:
        (path/"hosts-review.txt").write_text("\n".join(review)+"\n")
        print("ATTENTION : correspondances /etc/hosts à vérifier : /.vpsclone-backup/hosts-review.txt")
    # Install nothing and do not overwrite source SSH authorized_keys.
    print("Clés hôte SSH cible conservées ; accès utilisateurs issu de Hostinger.")
    need(machine_id(root) == target["machine_id"], "Identité cible altérée")
    print("Copie contrôlée ; reconstruction initramfs et menu GRUB...",flush=True)
    bind_chroot(root)
    install_media_hold(root, source, a)
    json_write(path / ("complete-"+dt.datetime.now(dt.timezone.utc).strftime("%Y%m%dT%H%M%SZ")+".json"),
               {"source":source["machine_id"],"target":target["machine_id"],"checksum":args.checksum})
    os.sync()
    print("OK : clonage hors ligne terminé. Désactiver rescue, démarrer et lancer postcheck.")
    print("Ne pas redémarrer Hostinger en production en parallèle ; basculer DNS après contrôle.")

def backup(args):
    a = load_audit(args.audit)
    require("ssh", "tar")
    source = remote_meta(args,a)
    check_mount_ack(a,source,args.ack_external_mounts)
    out = Path(args.out).expanduser().resolve()
    need(not out.exists() and not out.with_suffix(out.suffix+".sha256").exists(), "Destination existe déjà")
    need(shutil.disk_usage(out.parent).free > source["used_bytes"] + source["boot_used"] + 1024**3,
         "Espace insuffisant pour une archive non compressée (estimation conservatrice)")
    # GNU tar, preserving ACLs, xattrs (including security.capability), numeric IDs and sparse files.
    remote = shlex.join(["tar","--one-file-system","--acls","--xattrs","--xattrs-include=*","--numeric-owner",
                         "--sparse","--exclude=./boot/efi/*","-C",source["root"],"-cpf","-","."] + (["./boot"] if source["boot_separate"] else []))
    partial = out.with_name(out.name+".partial")
    fd = os.open(partial,os.O_WRONLY|os.O_CREAT|os.O_EXCL,0o600)
    try:
        with os.fdopen(fd,"wb") as file:
            cmd(ssh_host(args.source)+[remote],stdout=file)
            file.flush()
            os.fsync(file.fileno())
        cmd(["tar","-tf",str(partial)],stdout=sp.DEVNULL)
        h = hashlib.sha256()
        with partial.open("rb") as file:
            for block in iter(lambda:file.read(8*1024**2),b""):
                h.update(block)
        os.replace(partial,out)
        side = out.with_suffix(out.suffix+".sha256")
        fd = os.open(side,os.O_WRONLY|os.O_CREAT|os.O_EXCL,0o600)
        with os.fdopen(fd,"w") as file:
            file.write(h.hexdigest()+"  "+out.name+"\n")
        print("Archive vérifiée par lecture tar + SHA256 : "+str(out))
    except BaseException:
        print("Sauvegarde incomplète : ne pas utiliser "+str(partial),file=sys.stderr)
        raise

def pg_backup(args):
    """Online logical PostgreSQL safety copy, streamed off source, no DB changes."""
    a=load_audit(args.audit)
    host=ssh_host(args.source)
    # Check live machine identity first (not rescue).
    live=get(host+["cat /etc/machine-id"])
    need(live==a["machine_id"], "Ce n'est pas le Hostinger actif audité")
    names={x["name"] for x in a.get("docker_details",[]) if x.get("running")}
    need(args.container in names and re.fullmatch(r"[A-Za-z0-9_.-]+",args.container), "Conteneur non présent dans l'inventaire actif")
    out=Path(args.out).expanduser().resolve()
    need(out.name.endswith(".sql.gz") and not out.exists(), "Choisir un nouveau fichier .sql.gz")
    partial=out.with_name(out.name+".partial")
    script='export LC_ALL=C; export PGPASSWORD="${POSTGRES_PASSWORD:-}"; exec pg_dumpall --clean --if-exists --no-password -U "${POSTGRES_USER:-postgres}"'
    remote=shlex.join(["docker","exec",args.container,"sh","-c",script])
    fd=os.open(partial,os.O_WRONLY|os.O_CREAT|os.O_EXCL,0o600)
    proc=None
    try:
        with os.fdopen(fd,"wb") as file:
            proc=sp.Popen(host+[remote],stdout=sp.PIPE)
            with gzip.GzipFile(fileobj=file,mode="wb",compresslevel=3,mtime=0) as zipped:
                shutil.copyfileobj(proc.stdout,zipped,1024*1024)
            need(proc.wait()==0,"pg_dumpall en échec")
            file.flush(); os.fsync(file.fileno())
        tail=b""
        with gzip.open(partial,"rb") as file:
            for block in iter(lambda:file.read(1024*1024),b""):
                tail=(tail+block)[-4096:]
        need(b"PostgreSQL database cluster dump complete" in tail,"Fin de dump PostgreSQL non confirmée")
        os.replace(partial,out)
        print("Dump PostgreSQL compressé vérifié : "+str(out))
    except BaseException:
        if proc and proc.poll() is None: proc.terminate(); proc.wait()
        print("Dump incomplet : ne pas utiliser "+str(partial),file=sys.stderr)
        raise

def dns_plan(args):
    a=load_audit(args.audit)
    require("dig")
    old=ipaddress.ip_address(args.old_ip)
    new=ipaddress.ip_address(args.new_ip)
    need(old.version==new.version, "Comparer deux adresses de même famille")
    typ="A" if old.version==4 else "AAAA"
    path=Path(args.out)
    fd=os.open(path,os.O_WRONLY|os.O_CREAT|os.O_EXCL,0o600)
    with os.fdopen(fd,"w",newline="") as file:
        writer=csv.writer(file)
        writer.writerow(["nom","type","resolution_actuelle","ancienne_ip","nouvelle_ip","proposition"])
        for name in a.get("nginx_names",[]):
            if not re.fullmatch(r"[a-zA-Z0-9][a-zA-Z0-9.-]*\.[a-zA-Z0-9-]+",name):
                continue
            result=get(["dig","+short","+time=3","+tries=1",name,typ],False) or ""
            answers=[]
            for row in result.splitlines():
                try: answers.append(ipaddress.ip_address(row))
                except ValueError: pass
            action="Vérifier puis remplacer uniquement cette ancienne IP dans la zone DNS" if old in answers else "Contrôle manuel (CNAME, CDN/proxy ou DNS différent)"
            writer.writerow([name,typ,"; ".join(result.splitlines()),str(old),str(new),action])
    print("Plan DNS créé : "+str(path)+" ; aucune modification DNS.")

def ip_review(args):
    a=load_audit(args.audit)
    ip=ipaddress.ip_address(args.old_ip)
    require("grep")
    # Print filenames only; never values or contents.
    paths=[str(p) for p in (Path("/etc/nginx"),Path("/etc/ssh"),Path("/etc/systemd/system"),
           Path("/etc/ufw"),Path("/etc/openvpn"),Path("/etc/hosts")) if p.exists()]
    if paths:
        cmd(["grep","-rlIF","--",str(ip)]+paths,check=False)
    print("Vérifier également les configurations applicatives, listes d'autorisation et webhooks externes.")

def postcheck(args):
    root_required()
    a = load_audit(args.audit)
    failed = []
    targetid=machine_id(Path("/"))
    need(targetid != a["machine_id"], "Vous êtes sur Hostinger, pas sur la nouvelle machine")
    marker=json.loads(read(Path("/"),".vpsclone-backup/target.json"))
    need(marker["machine_id"]==targetid and marker["source_id"]==a["machine_id"], "Pas la cible clonée identifiée")
    need(list(Path("/.vpsclone-backup").glob("complete-*.json")), "Clonage non marqué terminé")
    tests = [
      ("système",["systemctl","is-system-running"]),
      ("unités en échec",["systemctl","--failed","--no-pager"]),
      ("disques",["df","-hT"]),("montages",["findmnt","-t","nfs,nfs4,cifs,fuse.rclone,fuse.sshfs,ceph"]),
      ("réseau",["ip","-br","address"]),("routes",["ip","route"]),("ports",["ss","-lntup"]),
      ("timers",["systemctl","list-timers","--all","--no-pager"]),
    ]
    if shutil.which("nginx"): tests.append(("Nginx",["nginx","-t"]))
    if shutil.which("docker"): tests.extend([("Docker",["docker","ps","-a"]),("Compose",["docker","compose","ls","--all"])])
    for name, command in tests:
        print("\n### "+name,flush=True)
        p = cmd(command,check=False)
        if p.returncode and name not in ("montages","système"):
            failed.append(name)
    if shutil.which("docker"):
        running = set((get(["docker","ps","--format","{{.Names}}"],False) or "").splitlines())
        missing=[x["name"] for x in a.get("docker_details",[]) if x.get("running") and x["name"] not in running]
        if missing:
            failed.append("conteneurs source manquants")
            print("Conteneurs attendus non démarrés : "+", ".join(missing))
    failed_units=get(["systemctl","--failed","--no-legend","--plain"],False) or ""
    before={line.split()[0].lstrip("●") for line in (a.get("failed_units") or "").replace("● ","").splitlines() if line.split()}
    after={line.split()[0] for line in failed_units.replace("● ","").splitlines() if line.split()}
    if after-before: failed.append("nouvelles unités systemd en échec : "+", ".join(sorted(after-before)))
    if after & before: print("Échecs déjà présents sur source : "+", ".join(sorted(after & before)))
    for m in a.get("fstab_external",[]):
        if not get(["findmnt","-n","-M",m["target"]],False):
            failed.append("montage absent "+m["target"])
            print("Montage attendu absent : "+m["target"])
    if a.get("active_services"):
        print("\n### Services qui tournaient sur Hostinger mais ne tournent plus")
        for line in a["active_services"].splitlines():
            name=line.split()[0] if line.split() else ""
            if name.endswith(".service") and cmd(["systemctl","is-active","--quiet",name],check=False).returncode:
                print(name)
                failed.append("service absent "+name)
    print("\n### Domaines Nginx à tester avant bascule")
    for n in a.get("nginx_names",[]): print(n)
    if args.target_ip:
        require("curl")
        ip=ipaddress.ip_address(args.target_ip)
        ip_str=f"[{ip}]" if ip.version==6 else str(ip)
        print("### Sondes HTTP(S) directes sur la nouvelle IP, DNS inchangé")
        for name in a.get("nginx_names",[]):
            if not re.fullmatch(r"[a-zA-Z0-9][a-zA-Z0-9.-]*\.[a-zA-Z0-9-]+",name):
                continue
            result=get(["curl","--silent","--show-error","--max-time","15","--output","/dev/null",
                        "--write-out","%{http_code}", "--resolve",f"{name}:443:{ip_str}","https://"+name+"/"],False)
            print(name+": "+(result if result else "échec HTTPS ; vérifier certificat/routage"))
            if not result or result.startswith("5"): failed.append("HTTPS "+name)
    print("### Conteneurs source attendus\n"+(a.get("containers") or "(non inventoriés)"))
    print("Vérifications non concluantes : "+(", ".join(failed) or "aucune commande en échec"))
    print("Contrôler comptes et bibliothèque Immich/Jellyfin, DNS A/AAAA, accès externes et clés de déploiement. Aucun DNS changé.")
    return 2 if failed else 0

def stop_source(args):
    root_required()
    a=load_audit(args.audit)
    need(machine_id(Path("/")) == a["machine_id"], "Pas le Hostinger audité")
    need(args.confirm == "STOP-"+a["machine_id"][:12], "Confirmation attendue : STOP-"+a["machine_id"][:12])
    need(args.ack_backup, "Confirmer sauvegarde/snapshot et accès hPanel --ack-backup")
    print("Arrêt normal systemd ; réactiver ensuite le mode urgence depuis hPanel.",flush=True)
    cmd(["systemctl","poweroff"])

def rescue_mount(args):
    """Discover the prepared system, never choose a disk only by its size/name."""
    root_required()
    require("lsblk","findmnt","findfs","mount","umount","blkid")
    role=args.role
    marker_rel="root/vpsclone/audit.json" if role=="source" else ".vpsclone-target.json"
    default=Path("/target/vps-"+role)
    need(not default.is_symlink(),"Point de montage ambigu")
    default.mkdir(mode=0o700,parents=True,exist_ok=True)
    records=json.loads(get(["lsblk","-J","-p","-o","NAME,FSTYPE,TYPE"]))["blockdevices"]
    def flatten(rows):
        for row in rows:
            yield row
            yield from flatten(row.get("children",[]))
    candidates=[]
    for row in flatten(records):
        if row.get("fstype") not in ROOT_FS: continue
        dev=row["name"]
        mounted=[m for m in mount_data() if os.path.realpath(m["source"])==os.path.realpath(dev)]
        if mounted:
            if len(mounted)!=1 or not (mounted[0]["target"]=="/mnt" or mounted[0]["target"].startswith(("/mnt/","/target/"))): continue
            probe=Path(mounted[0]["target"])
            if probe.is_symlink(): continue
            own=False
        else:
            probe=default
            need(not any(probe.iterdir()),"Point de montage non vide")
            opt="ro,noload" if row["fstype"]=="ext4" else "ro,norecovery"
            if cmd(["mount","-o",opt,dev,str(probe)],check=False).returncode: continue
            own=True
        try:
            if (probe/marker_rel).is_file():
                try:
                    mark=json.loads(read(probe,marker_rel))
                    if mark.get("machine_id")==machine_id(probe):
                        candidates.append((dev,str(probe),row["fstype"],own))
                except (Stop,OSError,ValueError): pass
        finally:
            if own: cmd(["umount",str(probe)])
    need(len(candidates)==1,"Système préparé non trouvé ou ambigu : aucun disque sélectionné")
    dev,path,fs,own=candidates[0]
    root=Path(path)
    existing=[m for m in mount_data() if m["target"]==path]
    mode="ro" if role=="source" else "rw"
    if not existing:
        opt=("ro,noload" if fs=="ext4" else "ro,norecovery") if mode=="ro" else "rw"
        cmd(["mount","-o",opt,dev,path])
    elif mode not in existing[0]["options"].split(","):
        cmd(["mount","-o","remount,"+mode,path])
    # EFI is deliberately untouched; only /boot may be mounted.
    boot=next((x for x in fstab(root) if x["mount"]=="/boot"),None)
    if boot:
        need(boot["fs"] in ROOT_FS,"Type /boot non pris en charge")
        spec=boot["src"]
        block=spec if spec.startswith("/dev/") else get(["findfs",spec])
        need(os.path.realpath(block)!=os.path.realpath(dev),"/boot identique à la racine")
        need(not (root/"boot").is_symlink(),"/boot est un lien")
        (root/"boot").mkdir(exist_ok=True)
        existing=[m for m in mount_data() if m["target"]==str(root/"boot")]
        if not existing:
            need(not any(os.path.realpath(m["source"])==os.path.realpath(block) for m in mount_data()),"/boot déjà monté ailleurs")
            opt=("ro,noload" if boot["fs"]=="ext4" else "ro,norecovery") if mode=="ro" else "rw"
            cmd(["mount","-o",opt,block,str(root/"boot")])
        elif mode not in existing[0]["options"].split(","):
            cmd(["mount","-o","remount,"+mode,str(root/"boot")])
    root,entry=mounted_root(str(root),role=="source")
    check_disk(root,entry,role)
    print(str(root))

def backup_db_local(args):
    root_required()
    r=Path("/root/vpsclone")
    a=load_audit(r/"audit.json")
    need(machine_id(Path("/"))==a["machine_id"],"Exécuter sur la source active")
    require("docker")
    selected=[x["name"] for x in a.get("docker_details",[]) if x.get("running")
              and re.search(r"postgres|pgvecto|pgvector|postgis",x.get("image",""),re.I)]
    need(selected,"Aucun conteneur PostgreSQL actif détecté")
    outdir=r/"database-backups"
    outdir.mkdir(mode=0o700,exist_ok=True)
    for name in selected:
        need(re.fullmatch(r"[A-Za-z0-9_.-]+",name),"Nom conteneur invalide")
        need(shutil.disk_usage(outdir).free > 2*1024**3,"Moins de 2 Gio libres : arrêt")
        out=outdir/(name+"-"+dt.datetime.now(dt.timezone.utc).strftime("%Y%m%dT%H%M%SZ")+".sql.gz")
        partial=out.with_suffix(".partial")
        script='export LC_ALL=C; export PGPASSWORD="${POSTGRES_PASSWORD:-}"; exec pg_dumpall --no-password -U "${POSTGRES_USER:-postgres}"'
        fd=os.open(partial,os.O_WRONLY|os.O_CREAT|os.O_EXCL,0o600)
        proc=None
        try:
            with os.fdopen(fd,"wb") as file:
                proc=sp.Popen(["docker","exec",name,"sh","-c",script],stdout=sp.PIPE)
                with gzip.GzipFile(fileobj=file,mode="wb",compresslevel=3,mtime=0) as zipped:
                    # Bound disk usage; periodically verify 2 GiB remain for services.
                    while True:
                        block=proc.stdout.read(1024**2)
                        if not block: break
                        need(shutil.disk_usage(outdir).free>2*1024**3,"Marge disque épuisée")
                        zipped.write(block)
                need(proc.wait()==0,"pg_dumpall en échec")
                file.flush(); os.fsync(file.fileno())
            tail=b""
            with gzip.open(partial,"rb") as file:
                for block in iter(lambda:file.read(1024**2),b""):
                    tail=(tail+block)[-4096:]
            need(b"PostgreSQL database cluster dump complete" in tail,"Dump incomplet")
            os.replace(partial,out)
            print("Dump local vérifié :",out)
        except BaseException:
            if proc and proc.poll() is None: proc.terminate(); proc.wait()
            partial.unlink(missing_ok=True)
            raise
    print("Copier ces dumps sur un stockage indépendant chiffré. Le dump local seul n'est pas indépendant.")

def prepare_source(args):
    root_required()
    r=Path("/root/vpsclone")
    r.mkdir(mode=0o700,exist_ok=True)
    p=r/"audit.json"
    # Refresh safely; audit.json is used as the offline source marker.
    temp=r/("audit-"+dt.datetime.now(dt.timezone.utc).strftime("%Y%m%dT%H%M%SZ")+".json")
    audit(argparse.Namespace(output=str(temp)))
    data=load_audit(temp)
    need(not data.get("unsupported_fstab"),"Inventaire fstab bloquant")
    need(data.get("boot_mode")=="bios" and data["os"]["version"]=="24.04","Ce kit exige Ubuntu 24.04 BIOS")
    need(not any(m.get("local_block") for m in data["mounts_review"]),"Disque de données séparé : arrêt")
    os.replace(temp,p)
    print("Préparation source terminée ; aucun service arrêté. Audit privé :",p)
    print("Vérifiez les sauvegardes indépendantes avant arrêt.")

def transfer(args):
    root_required()
    ssh_host(args.source)
    # Both rescues must already have mounted their prepared systems.
    source_path=args.source_root
    need(re.fullmatch(r"/(?:mnt|target)(?:/[A-Za-z0-9_./-]+)?",source_path) and ".." not in Path(source_path).parts,"Chemin source invalide")
    audit_file=Path("/root/vpsclone-source-audit.json")
    remote=shlex.join(["cat",source_path+"/root/vpsclone/audit.json"])
    data=cmd(ssh_host(args.source)+[remote],stdout=sp.PIPE).stdout
    private=json.loads(data)
    if audit_file.exists():
        need(json.loads(audit_file.read_text())["machine_id"]==private["machine_id"],"Inventaire précédent différent")
        audit_file.unlink()
    json_write(audit_file,private)
    target=Path(args.target_root)
    _,entry=mounted_root(str(target),False)
    mid=machine_id(target)
    options=argparse.Namespace(audit=str(audit_file),source=args.source,source_root=source_path,
        local_source=None,target_root=str(target),apply=False,dry_run=False,
        confirm="",ack_backup=args.ack_backup,ack_external_mounts=args.ack_external_mounts,checksum=True)
    clone(options)
    if not args.apply: return
    need(args.ack_backup,"Sauvegarde indépendante vérifiée nécessaire")
    need(input("Recopier CLONE-"+mid[:12]+" pour écraser la cible vierge : ").strip()=="CLONE-"+mid[:12],"Annulé")
    options.apply=True; options.confirm="CLONE-"+mid[:12]
    clone(options)

def prepare_target(args):
    root_required()
    r=Path("/")
    need(os_release(r)["id"]=="ubuntu" and os_release(r)["version"]=="24.04","Installer Ubuntu 24.04 amd64")
    need(get(["uname","-m"])=="x86_64","Architecture incorrecte")
    need(not Path("/sys/firmware/efi").exists(),"Cible UEFI : procédure BIOS non compatible")
    need(args.blank,"Confirmer que cette nouvelle installation est vierge (--blank)")
    source=get(["findmnt","-n","-o","SOURCE","-M","/"])
    need(source.startswith("/dev/"),"Racine bloc nécessaire")
    classify(fstab(r),"target")
    need((r/"boot/grub/grub.cfg").is_file(),"GRUB absent")
    json_write(r/".vpsclone-target.json",{"machine_id":machine_id(r),"boot_mode":"bios",
              "root_uuid":get(["blkid","-s","UUID","-o","value",source])})
    print("Cible enregistrée. Tester console et rescue avant l'arrêt de la source.")

def install_media_hold(root, source, audit_data):
    # Hold dependent services if remote storage is present. Never start a database
    # or media writer against empty directories after a clone.
    mounts = sorted(set(r["mount"] for r in source["external"]))
    if not mounts: return
    units = {"docker.service","jellyfin.service","run-immich.service","qbittorrent.service",
             "radarr.service","sonarr.service"}
    for unit in units:
        # Only protect units which actually exist in the source installation.
        if not any((root/d/unit).exists() for d in ("etc/systemd/system","usr/lib/systemd/system","lib/systemd/system")): continue
        d=root/"etc/systemd/system"/(unit+".d")
        d.mkdir(parents=True,exist_ok=True)
        f=d/"95-vpsclone-media-hold.conf"
        need(not f.is_symlink(),"Drop-in inattendu")
        f.write_text("[Unit]\nConditionPathExists=/run/vpsclone-media-ready\n")
    # Private list of mount targets; raw credentials remain in private fstab.
    (root/".vpsclone-backup"/"media-mounts.json").write_text(json.dumps(mounts))
    print("Services média/Docker protégés : activer les montages avant redémarrage de ces services.")

def activate_media(args):
    root_required()
    r=Path("/")
    marker=json.loads(read(r,".vpsclone-backup/target.json"))
    need(marker["machine_id"]==machine_id(r),"Cette commande doit être exécutée sur la cible clonée")
    need(list((r/".vpsclone-backup").glob("complete-*.json")),"Clonage non terminé")
    mounts=json.loads(read(r,".vpsclone-backup/media-mounts.json"))
    need(args.apply,"Ajouter --apply après vérification de l'accès au NAS")
    f=r/"etc/fstab"
    original=read(r,"etc/fstab")
    def activate_line(line):
        if not line.startswith("# VPSCLONE "): return line
        columns=line[len("# VPSCLONE "):].split()
        opts=columns[3].split(",")
        if "nofail" not in opts: opts.append("nofail")
        if not any(x.startswith("x-systemd.mount-timeout=") for x in opts): opts.append("x-systemd.mount-timeout=30s")
        columns[3]=",".join(opts)
        return "\t".join(columns)
    new="\n".join(activate_line(l) for l in original.splitlines())+"\n"
    write_atomic(f,new)
    cmd(["systemctl","daemon-reload"])
    try:
        for m in mounts:
            if not get(["findmnt","-n","-M",m],False):
                cmd(["timeout","60","mount",m])
            record=next((x for x in parse_fstab(new) if x["mount"]==m),None)
            need(record,"Montage absent de fstab : "+m)
            visible=get(["findmnt","-n","-M",m,"-o","FSTYPE,SOURCE"],False)
            need(visible,"Montage absent : "+m)
            if record["fs"] in REMOTE_FS:
                actual=visible.split(None,1)
                need(len(actual)==2 and actual[0]==record["fs"] and actual[1]==record["src"],
                     "Le montage ne correspond pas au stockage prévu : "+m)
    except BaseException:
        write_atomic(f,original)
        cmd(["systemctl","daemon-reload"],check=False)
        raise
    for d in (r/"etc/systemd/system").glob("*.service.d"):
        hold=d/"95-vpsclone-media-hold.conf"
        if hold.is_file():
            # Persist mount dependency for later boots.
            hold.write_text("[Unit]\nRequiresMountsFor="+" ".join(mounts)+"\n")
    (r/"run/vpsclone-media-ready").touch()
    cmd(["systemctl","daemon-reload"])
    for u in ("docker.service","run-immich.service","jellyfin.service","qbittorrent.service","radarr.service","sonarr.service"):
        if cmd(["systemctl","is-enabled","--quiet",u],check=False).returncode==0:
            cmd(["systemctl","start",u],check=False)
    print("Montages activés. Relancer postcheck ; aucune mise à jour des images.")

def parser():
    p=argparse.ArgumentParser(description=__doc__)
    subs=p.add_subparsers(dest="action",required=True)
    s=subs.add_parser("audit",help="Inventaire privé sur Hostinger actif (lecture seule)")
    s.add_argument("--output",default="hostinger-audit.json")
    s=subs.add_parser("stop-source",help="Arrêt propre de Hostinger, explicite uniquement")
    s.add_argument("--audit",required=True); s.add_argument("--confirm",default="")
    s.add_argument("--ack-backup",action="store_true")
    s=subs.add_parser("_source",help=argparse.SUPPRESS)
    s.add_argument("--root",required=True); s.add_argument("--expected",required=True)
    s=subs.add_parser("backup",help="Archive froide indépendante via SSH (sur PC/Linux)")
    s.add_argument("--source",required=True); s.add_argument("--source-root",required=True); s.add_argument("--audit",required=True)
    s.add_argument("--out",required=True); s.add_argument("--ack-external-mounts",action="store_true")
    s=subs.add_parser("pg-backup",help="Dump logique PostgreSQL Docker sur PC/Linux, avant migration")
    s.add_argument("--source",required=True); s.add_argument("--container",required=True)
    s.add_argument("--audit",required=True); s.add_argument("--out",required=True)
    s=subs.add_parser("clone",help="Plan sans écriture par défaut, puis copie vers la cible rescue")
    s.add_argument("--source"); s.add_argument("--source-root"); s.add_argument("--local-source")
    s.add_argument("--target-root",required=True); s.add_argument("--audit",required=True)
    s.add_argument("--ack-external-mounts",action="store_true"); s.add_argument("--ack-backup",action="store_true")
    s.add_argument("--apply",action="store_true"); s.add_argument("--confirm",default="")
    s.add_argument("--dry-run",action="store_true"); s.add_argument("--checksum",action="store_true")
    s=subs.add_parser("dns-plan",help="Proposition de changements DNS, sans écriture DNS")
    s.add_argument("--audit",required=True); s.add_argument("--old-ip",required=True); s.add_argument("--new-ip",required=True)
    s.add_argument("--out",required=True)
    s=subs.add_parser("postcheck",help="Contrôles après démarrage")
    s.add_argument("--audit",required=True); s.add_argument("--target-ip")
    subs.add_parser("prepare-source")
    subs.add_parser("backup-db-local")
    s=subs.add_parser("rescue-mount"); s.add_argument("role",choices=["source","target"])
    s=subs.add_parser("transfer"); s.add_argument("--source",required=True); s.add_argument("--source-root",required=True)
    s.add_argument("--target-root",required=True); s.add_argument("--apply",action="store_true")
    s.add_argument("--ack-backup",action="store_true"); s.add_argument("--ack-external-mounts",action="store_true")
    s=subs.add_parser("ip-review"); s.add_argument("--audit",required=True); s.add_argument("--old-ip",required=True)
    s=subs.add_parser("prepare-target"); s.add_argument("--blank",action="store_true")
    s=subs.add_parser("activate-media"); s.add_argument("--apply",action="store_true")
    return p

def main():
    args=parser().parse_args()
    try:
        if args.action == "_source":
            print(json.dumps(source_metadata(args.root,args.expected)))
        elif args.action == "audit": audit(args)
        elif args.action == "prepare-target": prepare_target(args)
        elif args.action == "prepare-source": prepare_source(args)
        elif args.action == "backup-db-local": backup_db_local(args)
        elif args.action == "rescue-mount": rescue_mount(args)
        elif args.action == "transfer": transfer(args)
        elif args.action == "activate-media": activate_media(args)
        elif args.action == "stop-source": stop_source(args)
        elif args.action == "backup": backup(args)
        elif args.action == "pg-backup": pg_backup(args)
        elif args.action == "clone": clone(args)
        elif args.action == "dns-plan": dns_plan(args)
        elif args.action == "postcheck": return postcheck(args)
        elif args.action == "ip-review": ip_review(args)
    except (Stop, OSError, ValueError, sp.CalledProcessError) as exc:
        print("ARRÊT : "+str(exc),file=sys.stderr)
        return 1
    return 0
if __name__=="__main__":
    sys.exit(main())
