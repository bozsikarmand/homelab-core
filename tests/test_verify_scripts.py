#!/usr/bin/env python3
"""Fixture-based tests for the Node verification scripts.

Each verify-*.mjs resolves its target tree relative to its own file
location, so every test copies the script into a throwaway tree together
with synthetic modules and asserts the exit code:
  * verify-remote-exec-safety.mjs — bans direct ${var.x} in remote-exec
    inline blocks while allowing base64encode() wrapping
  * verify-provider-pinning.mjs — exact provider versions + lockfiles
  * verify-backend-template.mjs — encrypted, locked remote state templates
  * verify-cloud-image-checksums.mjs — SHA256 checksum verification of
    the proxmox cloud images

Executed in CI by the python-tests job; also runnable locally:
    python3 -m unittest discover -s tests -v
"""

import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

NODE_AVAILABLE = shutil.which("node") is not None

ROOT = Path(__file__).resolve().parent.parent
SCRIPTS = ROOT / "scripts"


class VerifyScriptCase(unittest.TestCase):
    script_name = ""

    def setUp(self):
        if not NODE_AVAILABLE:
            self.skipTest("node not installed")
        self.tmp = Path(tempfile.mkdtemp(prefix="hc-verify-"))
        scripts_dir = self.tmp / "scripts"
        scripts_dir.mkdir(parents=True)
        shutil.copy(SCRIPTS / self.script_name, scripts_dir / self.script_name)
        self.modules_dir = self.tmp / "infrastructure" / "terraform" / "modules"
        self.modules_dir.mkdir(parents=True)

    def tearDown(self):
        shutil.rmtree(self.tmp, ignore_errors=True)

    def run_script(self) -> subprocess.CompletedProcess:
        return subprocess.run(
            ["node", str(self.tmp / "scripts" / self.script_name)],
            capture_output=True,
            text=True,
        )

    def write_module(self, name: str, files: dict[str, str]):
        module = self.modules_dir / name
        module.mkdir(parents=True, exist_ok=True)
        for rel, content in files.items():
            target = module / rel
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_text(content)


class TestRemoteExecSafety(VerifyScriptCase):
    script_name = "verify-remote-exec-safety.mjs"

    CLEAN = """\
resource "null_resource" "setup" {
  provisioner "remote-exec" {
    inline = [
      "echo '${base64encode(var.join_token)}' | base64 -d > /tmp/token",
    ]
  }
}
"""

    def test_clean_module_passes(self):
        self.write_module("mod-clean", {"main.tf": self.CLEAN})
        result = self.run_script()
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_direct_interpolation_fails(self):
        self.write_module(
            "mod-dirty",
            {"main.tf": self.CLEAN.replace("base64encode(var.join_token)", "var.join_token")},
        )
        result = self.run_script()
        self.assertEqual(result.returncode, 1)
        self.assertIn("direct variable interpolation", result.stderr)

    def test_modules_without_main_tf_are_skipped(self):
        (self.modules_dir / "mod-empty").mkdir()
        result = self.run_script()
        self.assertEqual(result.returncode, 0, result.stderr)


class TestProviderPinning(VerifyScriptCase):
    script_name = "verify-provider-pinning.mjs"

    PINNED = """\
terraform {
  required_providers {
    proxmox = {
      source  = "bpg/proxmox"
      version = "0.70.0"
    }
  }
}
"""

    def test_pinned_module_with_lockfile_passes(self):
        self.write_module(
            "mod-pinned",
            {"main.tf": self.PINNED, ".terraform.lock.hcl": "# lockfile\n"},
        )
        result = self.run_script()
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_floating_version_fails(self):
        self.write_module(
            "mod-floating",
            {
                "main.tf": self.PINNED.replace('version = "0.70.0"', 'version = ">= 0.70.0"'),
                ".terraform.lock.hcl": "# lockfile\n",
            },
        )
        result = self.run_script()
        self.assertEqual(result.returncode, 1)
        self.assertIn("mod-floating", result.stderr)

    def test_missing_lockfile_fails(self):
        self.write_module("mod-nolock", {"main.tf": self.PINNED})
        result = self.run_script()
        self.assertEqual(result.returncode, 1)
        self.assertIn("missing .terraform.lock.hcl", result.stderr)

    def test_modules_without_providers_pass(self):
        self.write_module("mod-none", {"main.tf": "resource null_resource x {}\n"})
        result = self.run_script()
        self.assertEqual(result.returncode, 0, result.stderr)


class TestBackendTemplate(VerifyScriptCase):
    script_name = "verify-backend-template.mjs"

    GOOD = """\
terraform {
  backend "s3" {
    bucket         = "homelab-tf-state"
    key            = "bootstrap"
    encrypt        = true
    dynamodb_table = "tf-state-locks"
  }
}
"""

    def write_envs(self, bootstrap: str, prod: str):
        for env, content in (("bootstrap", bootstrap), ("prod", prod)):
            path = (
                self.tmp / "infrastructure" / "terraform" / "environments" / env
            )
            path.mkdir(parents=True, exist_ok=True)
            (path / "backend.tf.example").write_text(content)

    def test_good_templates_pass(self):
        self.write_envs(self.GOOD, self.GOOD)
        result = self.run_script()
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_missing_encryption_fails(self):
        bad = self.GOOD.replace("encrypt        = true", "# encrypt disabled")
        self.write_envs(self.GOOD, bad)
        result = self.run_script()
        self.assertEqual(result.returncode, 1)
        self.assertIn("encryption enabled", result.stderr)

    def test_missing_locking_fails(self):
        bad = self.GOOD.replace('dynamodb_table = "tf-state-locks"', "")
        self.write_envs(bad, self.GOOD)
        result = self.run_script()
        self.assertEqual(result.returncode, 1)
        self.assertIn("state locking configured", result.stderr)

    def test_missing_template_fails(self):
        self.write_envs(self.GOOD, self.GOOD)
        (self.tmp / "infrastructure/terraform/environments/prod/backend.tf.example").unlink()
        result = self.run_script()
        self.assertEqual(result.returncode, 1)
        self.assertIn("backend.tf.example not found", result.stderr)


class TestCloudImageChecksums(VerifyScriptCase):
    script_name = "verify-cloud-image-checksums.mjs"

    GOOD = """\
resource "proxmox_download_file" "cloud_image" {
  checksum_algorithm = "sha256"
  checksum           = var.cloud_image_checksums["ol9"]
}
"""

    def write_main(self, content: str):
        module = self.modules_dir / "proxmox-vm"
        module.mkdir(parents=True, exist_ok=True)
        (module / "main.tf").write_text(content)

    def test_checksum_verification_passes(self):
        self.write_main(self.GOOD)
        result = self.run_script()
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_missing_checksum_algorithm_fails(self):
        self.write_main("resource proxmox_download_file x {}\n")
        result = self.run_script()
        self.assertEqual(result.returncode, 1)
        self.assertIn("checksum", result.stderr)


if __name__ == "__main__":
    unittest.main()
