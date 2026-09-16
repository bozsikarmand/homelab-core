#!/usr/bin/env python3
"""Unit tests for the provisioning scripts' input validators.

The provisioning scripts execute their main flow at the top level, so
they cannot be sourced directly. Instead these tests extract the pure
validator function blocks (from `name() {` up to the closing brace at
column zero) and exercise them in a clean bash process with accept and
reject cases — locking the input contracts the orchestrator relies on
when it renders terraform variables into these scripts.

Executed in CI by the python-tests job; also runnable locally:
    python3 -m unittest discover -s tests -v
"""

import subprocess
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
MODULES = ROOT / "infrastructure" / "terraform" / "modules"


def extract_functions(script: Path, names: list[str]) -> str:
    """Pull top-level function blocks out of a bash script.

    Validator helpers delegate to each other (validate_url calls
    validate_regex, etc.), so every `validate_*` block is extracted and
    the requested entry points are invoked on top.
    """
    lines = script.read_text().splitlines()
    blocks = []
    i = 0
    while i < len(lines):
        line = lines[i]
        if line.startswith("validate_") and line.endswith("() {"):
            end = i + 1
            while end < len(lines) and lines[end] != "}":
                end += 1
            blocks.append("\n".join(lines[i : end + 1]))
            i = end
        i += 1
    return "\n\n".join(blocks)


def run_function(script: Path, function: str, args: list[str]) -> subprocess.CompletedProcess:
    code = (
        extract_functions(script, [function])
        + f"\n{function} "
        + " ".join(f"'{a}'" for a in args)
        + "\n"
    )
    return subprocess.run(
        ["bash", "-c", code], capture_output=True, text=True, timeout=10
    )


class ValidatorSuite:
    script: Path

    def assertAccepted(self, function: str, *args: str):
        result = run_function(self.script, function, list(args))
        self.assertEqual(
            result.returncode,
            0,
            f"{function}{args} must be accepted; stderr: {result.stderr}",
        )

    def assertRejected(self, function: str, *args: str):
        result = run_function(self.script, function, list(args))
        self.assertNotEqual(
            result.returncode,
            0,
            f"{function}{args} must be rejected",
        )
        self.assertIn("ERROR", result.stderr)


class TestConfigureOpenbaoValidators(unittest.TestCase, ValidatorSuite):
    script = (
        MODULES / "provisioner-openbao" / "scripts" / "configure-openbao.sh"
    )

    def test_validate_name(self):
        self.assertAccepted("validate_name", "my-approle", "name")
        self.assertAccepted("validate_name", "Abc_123", "name")
        self.assertRejected("validate_name", "", "name")
        self.assertRejected("validate_name", "bad;name", "name")
        self.assertRejected("validate_name", "with space", "name")

    def test_validate_shamir(self):
        for digit in ("1", "5", "9"):
            self.assertAccepted("validate_shamir", digit, "shares")
        for bad in ("0", "10", "x", ""):
            self.assertRejected("validate_shamir", bad, "shares")

    def test_validate_bool(self):
        self.assertAccepted("validate_bool", "true", "flag")
        self.assertAccepted("validate_bool", "false", "flag")
        self.assertRejected("validate_bool", "yes", "flag")
        self.assertRejected("validate_bool", "1", "flag")

    def test_validate_version(self):
        self.assertAccepted("validate_version", "2.0.0")
        self.assertAccepted("validate_version", "1.14.8+ent")
        self.assertAccepted("validate_version", "2.1.0-rc1")
        self.assertRejected("validate_version", "latest")
        self.assertRejected("validate_version", "2.0")
        self.assertRejected("validate_version", "")

    def test_validate_ip(self):
        self.assertAccepted("validate_ip", "10.0.0.5")
        self.assertAccepted("validate_ip", "10.0.0.5/24")
        self.assertRejected("validate_ip", "10.0.0.5/33")
        self.assertRejected("validate_ip", "300.1.2.3")
        self.assertRejected("validate_ip", "not-an-ip")
        self.assertRejected("validate_ip", "10.0.0.5/")


class TestInstallRunnerValidators(unittest.TestCase, ValidatorSuite):
    script = (
        MODULES / "provisioner-gitlab-runner" / "scripts" / "install-runner.sh"
    )

    def test_validate_non_empty(self):
        self.assertAccepted("validate_non_empty", "x", "field")
        self.assertRejected("validate_non_empty", "", "field")

    def test_validate_url(self):
        self.assertAccepted("validate_url", "https://gitlab.com/", "url")
        self.assertAccepted("validate_url", "http://192.168.1.1:8929", "url")
        self.assertRejected("validate_url", "ftp://x", "url")
        self.assertRejected("validate_url", "not a url", "url")

    def test_validate_tags(self):
        self.assertAccepted("validate_tags", "homelab,podman")
        self.assertRejected("validate_tags", "bad tag;rm -rf")

    def test_validate_image(self):
        self.assertAccepted("validate_image", "alpine:3.21")
        self.assertRejected("validate_image", "alpine:latest;id")

    def test_validate_version_optional(self):
        self.assertAccepted("validate_version_optional", "")
        self.assertAccepted("validate_version_optional", "17.4.0")
        self.assertRejected("validate_version_optional", "v17")


if __name__ == "__main__":
    unittest.main()
