#!/usr/bin/env python3
"""Validator and artifact tests for the Redis provisioner script.

install-redis.sh: version/non-empty validators, the base64 password
decode failure mode, the idempotency marker, the redis.conf contract
(0600, requirepass, AOF) and the systemd unit.

Executed in CI by the python-tests job; also runnable locally:
    python3 -m unittest discover -s tests -v
"""

import subprocess
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SCRIPTS_DIR = (
    ROOT / "infrastructure" / "terraform" / "modules" / "provisioner-redis" / "scripts"
)
INSTALLER = SCRIPTS_DIR / "install-redis.sh"

VARS = {"REDIS_VERSION": "7-alpine", "REDIS_PASSWORD": "redis-pw"}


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
        self.assertAccepted("validate_version", "7-alpine", "Redis version")
        self.assertAccepted("validate_version", "7", "Redis version")
        self.assertAccepted("validate_version", "7.2.4", "Redis version")
        self.assertRejected("validate_version", "", "Redis version")
        self.assertRejected("validate_version", "latest", "Redis version")
        self.assertRejected("validate_version", "7.2 bad", "Redis version")


class TestDecodeContract(unittest.TestCase):
    def test_missing_password_rejected(self):
        result = run_installer({"REDIS_PASSWORD_B64": ""})
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("required", result.stdout + result.stderr)

    def test_undecodable_password_rejected_before_any_mutation(self):
        result = run_installer({"REDIS_PASSWORD_B64": "!!!not-base64!!!"})
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Failed to decode Redis password", result.stdout + result.stderr)


class TestArtifacts(unittest.TestCase):
    def setUp(self):
        content = INSTALLER.read_text()
        lines = content.splitlines()
        start = next(i for i, line in enumerate(lines) if "redis.conf" in line and "<<" in line)
        end = start + 1
        while lines[end].strip() != "EOF":
            end += 1
        body = "\n".join(lines[start + 1 : end])
        for name, value in VARS.items():
            body = body.replace("${" + name + "}", value)
        self.conf = body

    def test_conf_hardening(self):
        self.assertIn("protected-mode yes", self.conf)
        self.assertIn("requirepass redis-pw", self.conf)
        self.assertIn("appendonly yes", self.conf)
        self.assertIn("chmod 600 /opt/redis/config/redis.conf", INSTALLER.read_text())

    def test_systemd_unit(self):
        content = INSTALLER.read_text()
        self.assertIn("--network=host", content)
        self.assertIn("docker.io/library/redis:${REDIS_VERSION}", content)
        self.assertIn("redis-server /etc/redis/redis.conf", content)
        self.assertIn("sudo firewall-cmd --permanent --add-port=6379/tcp", content)

    def test_idempotency_marker(self):
        content = INSTALLER.read_text()
        self.assertIn('IDEMPOTENCY_MARKER="/var/lib/.homelab-redis-${REDIS_VERSION}"', content)
        self.assertIn('sudo touch "$IDEMPOTENCY_MARKER"', content)


if __name__ == "__main__":
    unittest.main()
