#!/usr/bin/env python3
"""Integration tests for the OpenBao auto-unseal helper under a stubbed PATH.

The installer embeds the auto-unseal script as a heredoc
(`openbao-unseal.sh << 'UNSEALEOF'`). These tests extract that artifact
from the installer source and run it against a canned OpenBao API
implemented by a recording curl stub — asserting the unseal behaviour
for the three seal states without needing a VM or root.

Executed in CI by the python-tests job; also runnable locally:
    python3 -m unittest discover -s tests -v
"""

import json
import os
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
INSTALLER = (
    ROOT
    / "infrastructure"
    / "terraform"
    / "modules"
    / "provisioner-openbao"
    / "scripts"
    / "install-openbao.sh"
)

CURL_STUB = """#!/bin/bash
echo "curl $*" >> "$STUB_LOG"
args="$*"
case "$args" in
  *sys/health*) exit 0 ;;
  *sys/seal-status*) cat "$SEAL_STATUS_FILE" ;;
  *sys/unseal*)
    echo "$args" >> "$UNSEAL_CALLS"
    echo '{"sealed": false}'
    ;;
  *) exit 0 ;;
esac
exit 0
"""


def extract_unseal_script() -> str:
    lines = INSTALLER.read_text().splitlines()
    start = end = None
    for i, line in enumerate(lines):
        if "openbao-unseal.sh << 'UNSEALEOF'" in line:
            start = i + 1
        elif start is not None and line.strip() == "UNSEALEOF":
            end = i
            break
    if start is None or end is None:
        raise AssertionError("unseal heredoc not found in install-openbao.sh")
    return "\n".join(lines[start:end]) + "\n"


class AutoUnsealIntegration(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp(prefix="hc-unseal-"))
        self.home = self.tmp / "home"
        self.home.mkdir()
        self.bin = self.tmp / "bin"
        self.bin.mkdir()
        self.log = self.tmp / "stub.log"
        self.unseal_calls = self.tmp / "unseal-calls.log"
        self.seal_status = self.tmp / "seal-status.json"
        self.seal_status.write_text(json.dumps({"sealed": True}))

        curl = self.bin / "curl"
        curl.write_text(CURL_STUB)
        curl.chmod(0o755)

        self.unseal_script = self.tmp / "openbao-unseal.sh"
        self.unseal_script.write_text(extract_unseal_script())
        self.unseal_script.chmod(0o755)

    def tearDown(self):
        shutil.rmtree(self.tmp, ignore_errors=True)

    def run_unseal(self):
        env = os.environ.copy()
        env.update(
            {
                "HOME": str(self.home),
                "PATH": f"{self.bin}:/usr/bin:/bin",
                "STUB_LOG": str(self.log),
                "UNSEAL_CALLS": str(self.unseal_calls),
                "SEAL_STATUS_FILE": str(self.seal_status),
            }
        )
        return subprocess.run(
            ["bash", str(self.unseal_script)],
            capture_output=True,
            text=True,
            env=env,
            timeout=60,
        )

    def test_waits_for_missing_keys_without_calling_unseal(self):
        result = self.run_unseal()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("No unseal keys found", result.stdout)
        self.assertIn("sys/seal-status", self.log.read_text())
        self.assertFalse(self.unseal_calls.exists())

    def test_applies_exactly_the_threshold_keys(self):
        creds = self.home / ".openbao"
        creds.mkdir()
        (creds / "init-output.json").write_text(
            json.dumps({"keys_threshold": 2, "keys": ["key-zero", "key-one"]})
        )

        result = self.run_unseal()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("Unsealing OpenBao (2 keys required)", result.stdout)
        self.assertIn("OpenBao unsealed.", result.stdout)

        calls = self.unseal_calls.read_text()
        self.assertEqual(calls.count("sys/unseal"), 2, calls)
        self.assertIn("key-zero", calls)
        self.assertIn("key-one", calls)

    def test_skips_when_already_unsealed(self):
        self.seal_status.write_text(json.dumps({"sealed": False}))
        creds = self.home / ".openbao"
        creds.mkdir()
        (creds / "init-output.json").write_text(
            json.dumps({"keys_threshold": 1, "keys": ["key-zero"]})
        )

        result = self.run_unseal()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("already unsealed", result.stdout)
        self.assertFalse(self.unseal_calls.exists())


if __name__ == "__main__":
    unittest.main()
