#!/usr/bin/env python3
"""Validator and artifact tests for the MySQL provisioner script.

install-mysql.sh: version/non-empty validators, the base64 root-password
decode failure mode, the idempotency marker, the 0600 credential file and
the systemd unit (root password passed via EnvironmentFile, never on the
command line).

Executed in CI by the python-tests job; also runnable locally:
    python3 -m unittest discover -s tests -v
"""

import subprocess
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SCRIPTS_DIR = (
    ROOT / "infrastructure" / "terraform" / "modules" / "provisioner-mysql" / "scripts"
)
INSTALLER = SCRIPTS_DIR / "install-mysql.sh"


def extract_functions(script: Path) -> str:
    lines = script.read_text().splitlines()
    blocks = []
    i = 0
    prefixes = ("validate_", "log_")
    while i < len(lines):
        line = lines[i]
        if line.startswith(prefixes) and "() {" in line:
            if line.rstrip().endswith("}"):
                blocks.append(line)
            else:
                end = i + 1
                while end < len(lines) and lines[end] != "}":
                    end += 1
                blocks.append("\n".join(lines[i : end + 1]))
                i = end
        i += 1
    return "\n\n".join(blocks)


def run_function(script: Path, function: str, args: list[str]) -> subprocess.CompletedProcess:
    code = extract_functions(script) + f"\n{function} " + " ".join(f"'{a}'" for a in args) + "\n"
    return subprocess.run(["bash", "-c", code], capture_output=True, text=True, timeout=10)


def run_installer(env: dict[str, str]) -> subprocess.CompletedProcess:
    import os

    full_env = {k: v for k, v in os.environ.items() if k != "ENV_FILE"}
    full_env.update(env)
    return subprocess.run(
        ["bash", str(INSTALLER)],
        capture_output=True,
        text=True,
        timeout=10,
        env=full_env,
    )


class TestValidators(unittest.TestCase):
    def assertAccepted(self, function: str, *args: str):
        result = run_function(INSTALLER, function, list(args))
        self.assertEqual(result.returncode, 0, f"{function}{args}: {result.stderr}")

    def assertRejected(self, function: str, *args: str):
        result = run_function(INSTALLER, function, list(args))
        self.assertNotEqual(result.returncode, 0, f"{function}{args} must be rejected")

    def test_version(self):
        self.assertAccepted("validate_version", "8.4", "MySQL version")
        self.assertAccepted("validate_version", "8.4.3", "MySQL version")
        self.assertRejected("validate_version", "", "MySQL version")
        self.assertRejected("validate_version", "latest", "MySQL version")
        self.assertRejected("validate_version", "8.4.3; rm -rf", "MySQL version")


class TestDecodeContract(unittest.TestCase):
    def test_missing_password_rejected(self):
        result = run_installer({"ROOT_PASSWORD_B64": ""})
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("required", result.stdout + result.stderr)

    def test_undecodable_password_rejected_before_any_mutation(self):
        result = run_installer({"ROOT_PASSWORD_B64": "!!!not-base64!!!"})
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Failed to decode MySQL root password", result.stdout + result.stderr)


class TestArtifacts(unittest.TestCase):
    def test_credential_file_permissions(self):
        content = INSTALLER.read_text()
        self.assertIn("sudo install -m 600 /dev/null /opt/mysql/env", content)
        self.assertIn("sudo chmod 600 /opt/mysql/env", content)

    def test_password_never_on_command_line(self):
        content = INSTALLER.read_text()
        self.assertIn("EnvironmentFile=/opt/mysql/env", content)
        self.assertIn("-e MYSQL_ROOT_PASSWORD", content)
        self.assertNotIn("-e MYSQL_ROOT_PASSWORD=", content)

    def test_systemd_unit(self):
        content = INSTALLER.read_text()
        self.assertIn("--network=host", content)
        self.assertIn("docker.io/library/mysql:${MYSQL_VERSION}", content)
        self.assertIn("sudo firewall-cmd --permanent --add-port=3306/tcp", content)

    def test_idempotency_marker(self):
        content = INSTALLER.read_text()
        self.assertIn('IDEMPOTENCY_MARKER="/var/lib/.homelab-mysql-${MYSQL_VERSION}"', content)


if __name__ == "__main__":
    unittest.main()
