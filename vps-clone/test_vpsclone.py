import json
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch
import importlib.util
spec = importlib.util.spec_from_file_location('vpsclone', __import__('pathlib').Path(__file__).with_name('vpsclone-v2.py'))
v = importlib.util.module_from_spec(spec)
spec.loader.exec_module(v)

class Tests(unittest.TestCase):
    def test_parse_and_classify(self):
        rows = v.parse_fstab("# comment\nUUID=123 / ext4 defaults 0 1\nUUID=456 /boot/efi vfat defaults 0 2\n/swap.img none swap sw 0 0\nserver:/share /srv/media nfs defaults 0 0\n")
        ext,swap=v.classify(rows,"source")
        self.assertEqual([x["mount"] for x in ext],["/srv/media"])
        self.assertEqual(swap,["/swap.img"])
        with self.assertRaises(v.Stop): v.classify(rows,"target")
    def test_reject_separate_data_disk(self):
        rows=v.parse_fstab("UUID=a / ext4 defaults 0 1\nUUID=b /var/lib/docker ext4 defaults 0 2")
        with self.assertRaises(v.Stop): v.classify(rows,"source")
    def test_accept_separate_boot(self):
        rows=v.parse_fstab("UUID=a / ext4 defaults 0 1\nUUID=b /boot ext4 defaults 0 2")
        self.assertEqual(v.classify(rows,"source"),([],[]))
        self.assertEqual(v.classify(rows,"target"),([],[]))
    def test_reject_unsupported_boot_fs(self):
        with self.assertRaises(v.Stop):
            v.classify(v.parse_fstab("UUID=a / ext4 defaults 0 1\nUUID=b /boot vfat defaults 0 2"),"source")
    def test_remote_fstab_inactive(self):
        text=v.merged_fstab("UUID=NEW / ext4 defaults 0 1",{"external":[{"line":"//nas/share /media cifs password=FAKE 0 0"}]})
        self.assertIn("# VPSCLONE //nas/share",text)
        self.assertEqual(len(v.parse_fstab(text)),1)
    def test_boot_excluded_from_root_pass(self):
        self.assertIn("/boot/***",v.filters({"swap":[]},{"swap":[]}))
    def test_source_boot_readonly_guard(self):
        with patch.object(v,"root_required"), patch.object(v,"require"), patch.object(v,"mounted_root",side_effect=v.Stop("ro required")):
            with self.assertRaises(v.Stop): v.source_metadata("/mnt/source","a"*32)

    def test_reject_duplicate_roots(self):
        with self.assertRaises(v.Stop): v.classify(v.parse_fstab("UUID=a / ext4 defaults\nUUID=b / ext4 defaults"),"source")
    def test_fstab_merge_preserves_uuid(self):
        root="UUID=NEW / ext4 defaults 0 1\n"
        source={"external":[{"line":"nas:/media /media/nas nfs defaults 0 0"}]}
        merged=v.merged_fstab(root,source)
        self.assertIn("UUID=NEW",merged)
        self.assertIn("nas:/media",merged)
        self.assertEqual(merged.count("nas:/media"),1)
    def test_filters_protect_critical(self):
        patterns=v.filters({"swap":["/old-swap"]},{"swap":["/new-swap"]})
        for item in ["/etc/fstab","/boot/grub/***","/boot/efi/***","/etc/netplan/***","/etc/machine-id","/etc/ssh/ssh_host_*","/.vpsclone-backup/***","/old-swap","/new-swap"]:
            self.assertIn(item,patterns)
        self.assertNotIn("/var/lib/docker/***",patterns)
        self.assertNotIn("/var/lib/postgresql/***",patterns)
    def test_rsync_safety_and_dry_run(self):
        command=v.rsync_args("root@source:/mnt/source/",Path("/mnt/target"),["/etc/fstab"],dry=True,checksum=True)
        for arg in ("-aHAXSx","--dry-run","--checksum","--numeric-ids","--delete-delay"):
            self.assertIn(arg,command)
        self.assertIn("StrictHostKeyChecking=yes",command[command.index("-e")+1])
        self.assertNotIn("--delete-excluded",command)
        self.assertEqual(command[-2:],["root@source:/mnt/source/","/mnt/target/"])
    def test_ssh_alias_reject_injection(self):
        for bad in ["-oProxyCommand=bad","root@foo;touch","root@foo bar","foo:123"]:
            with self.assertRaises(v.Stop): v.ssh_host(bad)
        self.assertEqual(v.ssh_host("root@192.0.2.1")[-1],"root@192.0.2.1")
    def test_mount_ack(self):
        a={"mounts_review":[{"target":"/mnt/media","local_block":False}]}
        with self.assertRaises(v.Stop): v.check_mount_ack(a,{"external":[]},False)
        self.assertEqual(v.check_mount_ack(a,{"external":[]},True),["/mnt/media"])
        a["mounts_review"][0]["local_block"]=True
        with self.assertRaises(v.Stop): v.check_mount_ack(a,{"external":[]},True)
    def test_mount_guard_active_root_rejected(self):
        with self.assertRaises(v.Stop): v.mounted_root("/",False)
    def test_hosts_merge(self):
        target="127.0.0.1 localhost\n192.0.2.2 newhost\n"
        source="127.0.0.1 localhost app.local\n192.0.2.1 oldhost\n198.51.100.4 nas.local\n"
        result,review=v.merge_hosts(target,source,{"ip_addresses":"eth0 UP 192.0.2.1/24"})
        self.assertIn("192.0.2.2 newhost",result)
        self.assertIn("app.local",result); self.assertIn("nas.local",result)
        self.assertNotIn("192.0.2.1 oldhost",result)
        self.assertTrue(any("oldhost" in item for item in review))
    def test_json_private_no_overwrite(self):
        with tempfile.TemporaryDirectory() as d:
            p=Path(d)/"audit.json"
            v.json_write(p,{"a":1})
            self.assertEqual(p.stat().st_mode & 0o777,0o600)
            self.assertEqual(json.loads(p.read_text()),{"a":1})
            with self.assertRaises(FileExistsError): v.json_write(p,{"a":2})
    def test_decline_poweroff_wrong_id(self):
        with patch.object(v,"root_required"), patch.object(v,"load_audit",return_value={"machine_id":"a"*32}), patch.object(v,"machine_id",return_value="b"*32),patch.object(v,"cmd") as run:
            with self.assertRaises(v.Stop): v.stop_source(object_with_audit())
            run.assert_not_called()
    def test_decline_poweroff_no_confirmation(self):
        with patch.object(v,"root_required"), patch.object(v,"load_audit",return_value={"machine_id":"a"*32}), patch.object(v,"machine_id",return_value="a"*32),patch.object(v,"cmd") as run:
            with self.assertRaises(v.Stop): v.stop_source(object_with_audit())
            run.assert_not_called()
    def test_requires_ack_for_unsupported_fstab(self):
        with self.assertRaises(v.Stop): v.check_mount_ack({"unsupported_fstab":"separate disk"},{"external":[]},True)

def object_with_audit():
    class Fake:
        audit="fake.json"
        confirm=""
        ack_backup=False
    return Fake()

if __name__=="__main__": unittest.main(verbosity=2)
