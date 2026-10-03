#!/usr/bin/env python3
"""Validator tests for the install-time FDE model (ADR-005, revised 2026-10-02).

The VMs are installed onto LUKS by Anaconda via an OEMDRV kickstart; the vTPM
is enrolled in %%post. These tests cover the security-critical contracts:
  * proxmox-vm kickstart wiring: OEMDRV build (passphrase never in argv, ks
    comment marker), install start, vTPM attach, install_mode exclusivity
  * provisioner-fde-finalize: verification contract, OEMDRV ejection
    (the ISO carries the passphrase), unattended-reboot proof, key escrow
  * the operator rotation tool (rotate-recovery-key.sh)

Executed in CI by the python-tests job; also runnable locally:
    python3 -m unittest discover -s tests -v
"""

import os
import subprocess
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
VM = ROOT / "infrastructure" / "terraform" / "modules" / "proxmox-vm"
PVM_MAIN = (VM / "main.tf").read_text()
PVM_VARS = (VM / "variables.tf").read_text()
PVM_BUILD = (VM / "scripts" / "host-build-oemdrv.sh").read_text()
PVM_START = (VM / "scripts" / "host-start-install.sh").read_text()
FIN = ROOT / "infrastructure" / "terraform" / "modules" / "provisioner-fde-finalize"
FIN_MAIN = (FIN / "main.tf").read_text()
FIN_VARS = (FIN / "variables.tf").read_text()
FINALIZE = (FIN / "scripts" / "host-finalize-install.sh").read_text()
VERIFY = (FIN / "scripts" / "verify.sh").read_text()
STORE = FIN / "scripts" / "store-recovery-key.sh"
ROTATE = FIN / "scripts" / "rotate-recovery-key.sh"

STORE_ENV = {
    "FDE_VM_NAME": "fde-pilot",
    "FDE_RECOVERY_KEY_B64": "A" * 43,
    "OPENBAO_ADDR": "https://192.168.100.101:8200",
    "OPENBAO_TOKEN_SSH_TARGET": "deploy@192.168.100.101",
    "SSH_PRIVATE_KEY_PATH": "/tmp/key",
}


class TestProxmovVmKickstart(unittest.TestCase):
    def test_install_mode_validation(self):
        self.assertIn('contains(["cloud-image", "kickstart"], var.install_mode)', PVM_VARS)

    def test_kickstart_vm_created_stopped_and_cdrom_boot(self):
        self.assertIn('started    = var.install_mode == "kickstart" ? false : true', PVM_MAIN)
        self.assertIn('boot_order = var.install_mode == "kickstart" ? ["virtio0", "ide0", "net0"]', PVM_MAIN)

    def test_no_cloud_image_import_in_kickstart_mode(self):
        self.assertIn('var.install_mode == "cloud-image" ? proxmox_download_file.cloud_image[0].id : null', PVM_MAIN)

    def test_tpm_state_optional_independent_of_install_mode(self):
        self.assertIn("var.tpm_state_enabled", PVM_MAIN)

    def test_boot_iso_pinned_checksum(self):
        self.assertIn("boot_iso_urls", PVM_VARS)
        self.assertIn("boot_iso_checksums", PVM_VARS)
        self.assertIn("checksum_algorithm", PVM_MAIN)


class TestOemdrvBuild(unittest.TestCase):
    def test_required_env(self):
        for var in ("FDE_VM_NAME", "FDE_IP_CIDR", "FDE_ISO_NAME",
                    "FDE_PASSPHRASE_B64", "PROXMOX_HOST", "PROXMOX_KEY_PATH"):
            self.assertIn(f"{var}:?", PVM_BUILD, var)

    def test_passphrase_never_in_argv(self):
        # the ssh remote script embeds values; ssh itself gets only the script
        self.assertIn("PW_B64=%q", PVM_BUILD)
        self.assertIn("bash -s' <", PVM_BUILD)
        # ks carries the passphrase as a comment marker that %post reads back
        self.assertIn("# fde-passphrase:", PVM_BUILD)

    def test_oemdrv_volume_label(self):
        self.assertIn("genisoimage", PVM_BUILD)
        self.assertIn("-V OEMDRV", PVM_BUILD)

    def test_install_start_attaches_both_isos(self):
        self.assertIn("--ide0", PVM_START)
        self.assertIn("--ide1", PVM_START)
        self.assertIn("order=virtio0", PVM_START)
        self.assertIn("qm start", PVM_START)


class TestFinalize(unittest.TestCase):
    def test_finalize_ejects_oemdrv_and_frees_it(self):
        self.assertIn("--delete ide1", FINALIZE)
        self.assertIn("pvesm free", FINALIZE)
        self.assertIn("--boot 'order=virtio0;net0'", FINALIZE)

    def test_unattended_reboot_proof_present(self):
        self.assertIn("host-reboot-vm.sh", FIN_MAIN)
        self.assertIn("fde_verify_reboot", FIN_MAIN)
        self.assertIn("wait-for-ssh.sh", FIN_MAIN)

    def test_recovery_passphrase_sensitive(self):
        self.assertRegex(
            FIN_VARS,
            r'variable "recovery_passphrase"[^}]*sensitive\s*=\s*true',
        )

    def test_oemdrv_iso_validated(self):
        self.assertIn('variable "oemdrv_iso"', FIN_VARS)
        self.assertIn("local:iso/", FIN_VARS)


class TestVerifyScript(unittest.TestCase):
    def test_contract(self):
        self.assertIn("/dev/mapper/", VERIFY)
        self.assertIn("systemd-tpm2", VERIFY)
        self.assertIn("FDE-ENROLL-FAILED", VERIFY)
        # the anaconda ks copy must be scrubbed of the passphrase comment
        self.assertIn("anaconda-ks.cfg", VERIFY)
        self.assertIn("fde-passphrase:", VERIFY)


class TestStoreRecoveryKey(unittest.TestCase):
    def setUp(self):
        self.content = STORE.read_text()

    def test_token_via_header_file_and_remote_read(self):
        self.assertIn("X-Vault-Token: %s", self.content)
        self.assertIn("jq -r .root_token /home/deploy/.openbao/init-output.json", self.content)
        self.assertIn("orchestrator/infra/fde/", self.content)
        self.assertIn("length $LEN", self.content)
        self.assertIn("attempt", self.content)  # retry loop (vault may still be starting)

    def test_invalid_vm_name_rejected(self):
        env = dict(STORE_ENV)
        env["FDE_VM_NAME"] = "bad;name"
        result = subprocess.run(["bash", str(STORE)], capture_output=True, text=True,
                                timeout=10, env=env)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Invalid FDE_VM_NAME", result.stderr)


class TestRotateRecoveryKey(unittest.TestCase):
    def setUp(self):
        self.content = ROTATE.read_text()

    def test_contract(self):
        self.assertIn("FDE_OLD_KEY_B64:?FDE_OLD_KEY_B64 is required", self.content)
        self.assertIn("luksAddKey", self.content)
        self.assertIn("luksRemoveKey", self.content)
        self.assertLess(self.content.index("luksAddKey"), self.content.index("luksRemoveKey"))
        self.assertIn("mktemp -d", self.content)
        self.assertIn("--test-passphrase", self.content)

    def test_missing_device_fails_cleanly(self):
        env = {"FDE_LUKS_DEVICE": "/dev/null", "FDE_OLD_KEY_B64": "A" * 43}
        result = subprocess.run(["bash", str(ROTATE)], capture_output=True, text=True,
                                timeout=10, env=env)
        self.assertNotEqual(result.returncode, 0)


if __name__ == "__main__":
    unittest.main()
