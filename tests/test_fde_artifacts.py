#!/usr/bin/env python3
"""Validator tests for the provisioner-fde module (ADR-005).

Covers the security-critical contracts of the FDE conversion:
  * convert.sh: required env, recovery key piped via stdin (never argv),
    idempotency guard (never touches an already-encrypted root), target-disk
    overwrite protection
  * verify.sh: asserts encrypted root + active mapper + systemd-tpm2 token
  * host-wipe-disk.sh: env validation, shape check on the Proxmox volume
    reference before pvesm free
  * main.tf: recovery_passphrase is sensitive; wipe depends on verify_2

Executed in CI by the python-tests job; also runnable locally:
    python3 -m unittest discover -s tests -v
"""

import os
import subprocess
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
MODULE = ROOT / "infrastructure" / "terraform" / "modules" / "provisioner-fde"
CONVERT = MODULE / "scripts" / "convert.sh"
VERIFY = MODULE / "scripts" / "verify.sh"
WIPE = MODULE / "scripts" / "host-wipe-disk.sh"
FLIP = MODULE / "scripts" / "host-flip-boot.sh"
REBOOT = MODULE / "scripts" / "host-reboot-vm.sh"
STORE = MODULE / "scripts" / "store-recovery-key.sh"
ROTATE = MODULE / "scripts" / "rotate-recovery-key.sh"
MAIN_TF = (MODULE / "main.tf").read_text()
VARIABLES_TF = (MODULE / "variables.tf").read_text()

STORE_ENV = {
    "FDE_VM_NAME": "fde-pilot",
    "FDE_RECOVERY_KEY_B64": "A" * 43,
    "OPENBAO_ADDR": "https://192.168.100.101:8200",
    "OPENBAO_TOKEN_SSH_TARGET": "deploy@192.168.100.101",
    "SSH_PRIVATE_KEY_PATH": "/tmp/key",
}


class TestConvertScript(unittest.TestCase):
    def setUp(self):
        self.content = CONVERT.read_text()

    def test_requires_root_and_target_disk_env(self):
        self.assertIn("FDE_TARGET_DISK:?FDE_TARGET_DISK is required", self.content)
        self.assertIn("FDE_RECOVERY_KEY_B64:?FDE_RECOVERY_KEY_B64 missing", self.content)

    def test_recovery_key_never_on_command_line(self):
        # the key must reach cryptsetup via stdin (--key-file -), and the
        # plaintext env file is removed after conversion
        self.assertIn("--key-file -", self.content)
        self.assertNotIn("RECOVERY_KEY_B64 \" | cryptsetup", self.content.replace("'", ""))
        self.assertIn("rm -f \"$ENV_FILE\"", self.content)

    def test_idempotent_when_already_encrypted(self):
        # the guard keys on OUR mapper name, not a generic /dev/mapper/ check —
        # the stock OL9 image boots from an LVM mapper (vg_main/lv_root)
        self.assertIn('== "/dev/mapper/$MAP_NAME"', self.content)

    def test_refuses_to_overwrite_partitioned_target(self):
        self.assertIn('fail "$TARGET_DISK already has partitions', self.content)

    def test_tpm_enrollment_uses_pcr_binding(self):
        self.assertIn("--tpm2-pcrs", self.content)
        self.assertIn('systemd-cryptenroll "$LUKS_DEV" | grep -q "tpm2"', self.content)

    def test_unencrypted_boot_partition_layout(self):
        # GRUB cannot do TPM unlock: ESP + /boot stay unencrypted, only the
        # root is LUKS (ADR-005)
        self.assertIn("-t3:8300", self.content)
        self.assertIn("crypttab", self.content)

    def test_parses_cleanly(self):
        result = subprocess.run(
            ["bash", "-n", str(CONVERT)], capture_output=True, text=True
        )
        self.assertEqual(result.returncode, 0, result.stderr)


class TestVerifyScript(unittest.TestCase):
    def setUp(self):
        self.content = VERIFY.read_text()

    def test_asserts_mapper_root_and_tpm_token(self):
        self.assertIn("/dev/mapper/", self.content)
        self.assertIn("cryptsetup status fde-root", self.content)
        self.assertIn("systemd-tpm2", self.content)
        self.assertIn("/etc/crypttab", self.content)


class TestHostWipeScript(unittest.TestCase):
    def setUp(self):
        self.content = WIPE.read_text()

    def test_required_env(self):
        for var in ("FDE_VM_ID", "FDE_ORIG_BOOT_IFACE", "PROXMOX_HOST", "PROXMOX_KEY_PATH"):
            self.assertIn(f"{var}:?", self.content)

    def test_env_validation(self):
        self.assertIn('! "$FDE_VM_ID" =~ ^[0-9]+$', self.content)
        self.assertIn('! "$FDE_ORIG_BOOT_IFACE" =~ ^[a-z]+[0-9]+$', self.content)
        self.assertIn('! "$PROXMOX_HOST" =~ ^[a-zA-Z0-9_.-]+$', self.content)

    def test_volume_reference_shape_guard(self):
        # only vm-<id>-disk-N style references may reach pvesm free
        self.assertIn("*:vm-*)", self.content)
        self.assertIn("refusing unexpected volume reference", self.content)
        self.assertIn("pvesm free", self.content)
        self.assertIn("qm set", self.content)

    def test_invalid_vm_id_rejected(self):
        env = {
            "FDE_VM_ID": "abc;id",
            "FDE_ORIG_BOOT_IFACE": "virtio0",
            "PROXMOX_HOST": "pve.example.com",
            "PROXMOX_USER": "root",
            "PROXMOX_KEY_PATH": "/tmp/key",
        }
        result = subprocess.run(
            ["bash", str(WIPE)], capture_output=True, text=True, timeout=10, env=env
        )
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Invalid FDE_VM_ID", result.stderr)


class TestMainTf(unittest.TestCase):
    def test_recovery_passphrase_is_sensitive(self):
        self.assertRegex(
            VARIABLES_TF,
            r'variable "recovery_passphrase"[^}]*sensitive\s*=\s*true',
        )

    def test_recovery_passphrase_min_length(self):
        self.assertIn("length(var.recovery_passphrase) >= 32", VARIABLES_TF)

    def test_wipe_runs_only_after_second_verified_reboot(self):
        self.assertIn(
            "depends_on = [null_resource.fde_verify_2]",
            MAIN_TF.split('resource "null_resource" "fde_wipe_original_disk"')[1],
        )

    def test_key_delivered_via_env_file_not_command_line(self):
        self.assertIn("destination = \"/tmp/fde.env\"", MAIN_TF)
        self.assertNotIn("recovery_passphrase)}'", MAIN_TF)


class TestStoreRecoveryKey(unittest.TestCase):
    def setUp(self):
        self.content = STORE.read_text()

    def test_required_env(self):
        for var in ("FDE_VM_NAME", "FDE_RECOVERY_KEY_B64", "OPENBAO_ADDR",
                    "OPENBAO_TOKEN_SSH_TARGET", "SSH_PRIVATE_KEY_PATH"):
            self.assertIn(f"{var}:?", self.content)

    def test_token_via_header_file_and_remote_read(self):
        # root token: read over SSH into a variable, sent as a header FILE;
        # the key value must never appear in output (sha256/length only)
        self.assertIn("X-Vault-Token: %s", self.content)
        self.assertIn('jq -r .root_token /home/deploy/.openbao/init-output.json', self.content)
        self.assertIn("orchestrator/infra/fde/", self.content)
        self.assertIn("length $LEN", self.content)

    def test_invalid_vm_name_rejected(self):
        env = dict(STORE_ENV)
        env["FDE_VM_NAME"] = "bad;name"
        result = subprocess.run(["bash", str(STORE)], capture_output=True, text=True,
                                timeout=10, env=env)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Invalid FDE_VM_NAME", result.stderr)

    def test_short_key_rejected(self):
        env = dict(STORE_ENV)
        env["FDE_RECOVERY_KEY_B64"] = "AAAA"
        result = subprocess.run(["bash", str(STORE)], capture_output=True, text=True,
                                timeout=10, env=env)
        self.assertNotEqual(result.returncode, 0)


class TestRotateRecoveryKey(unittest.TestCase):
    def setUp(self):
        self.content = ROTATE.read_text()

    def test_contract(self):
        self.assertIn("FDE_OLD_KEY_B64:?FDE_OLD_KEY_B64 is required", self.content)
        self.assertIn("luksAddKey", self.content)
        self.assertIn("luksRemoveKey", self.content)
        # add-before-remove ordering is the safety property
        self.assertLess(self.content.index("luksAddKey"), self.content.index("luksRemoveKey"))
        # keys live in trap-cleaned mktemp files only
        self.assertIn("mktemp -d", self.content)
        self.assertIn("trap 'rm -rf", self.content)
        self.assertIn("--test-passphrase", self.content)

    def test_missing_device_fails_cleanly(self):
        env = {"FDE_LUKS_DEVICE": "/dev/null",
               "FDE_OLD_KEY_B64": "A" * 43}
        result = subprocess.run(["bash", str(ROTATE)], capture_output=True, text=True,
                                timeout=10, env=env)
        self.assertNotEqual(result.returncode, 0)


class TestMainTfEscrow(unittest.TestCase):
    def test_escrow_is_opt_in_and_after_verified_boot(self):
        self.assertIn('count      = var.openbao_addr != "" && var.vm_name != "" ? 1 : 0',
                      MAIN_TF)
        self.assertIn(
            "depends_on = [null_resource.fde_verify_1]",
            MAIN_TF.split('resource "null_resource" "fde_store_recovery_key"')[1],
        )


if __name__ == "__main__":
    unittest.main()
