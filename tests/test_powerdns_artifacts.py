#!/usr/bin/env python3
"""Artifact and failure-contract tests for the PowerDNS provisioner script.

install-powerdns.sh: required inputs and decode failure modes, the
obfuscated backend defaults, the pdns.conf contract (640 root:pdns,
gpgsql backend, API key) and the readiness/SELinux handling.

Executed in CI by the python-tests job; also runnable locally:
    python3 -m unittest discover -s tests -v
"""

import base64
import re
import subprocess
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SCRIPTS_DIR = (
    ROOT / "infrastructure" / "terraform" / "modules" / "provisioner-powerdns" / "scripts"
)
INSTALLER = SCRIPTS_DIR / "install-powerdns.sh"

VARS = {
    "DB_HOST": "10.0.0.21",
    "DB_PORT": "5432",
    "DB_NAME": "powerdns",
    "DB_USERNAME": "powerdns",
    "DB_PASSWORD": "db-pw",
    "API_KEY": "api-key",
}


def render(body: str) -> str:
    for name, value in VARS.items():
        body = body.replace("${" + name + "}", value)
    return body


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


class TestRequiredInputs(unittest.TestCase):
    def test_missing_inputs_rejected(self):
        result = run_installer({"DB_PASSWORD_B64": "", "API_KEY_B64": ""})
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("required", result.stderr)

    def test_undecodable_db_password_rejected(self):
        result = run_installer({"DB_PASSWORD_B64": "!!!not-base64!!!", "API_KEY_B64": "cHc="})
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Failed to decode DB_PASSWORD", result.stderr)

    def test_undecodable_api_key_rejected(self):
        result = run_installer({"DB_PASSWORD_B64": "cHc=", "API_KEY_B64": "!!!not-base64!!!"})
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Failed to decode API_KEY", result.stderr)


class TestObfuscatedDefaults(unittest.TestCase):
    def decoded_default(self, var: str) -> str:
        content = INSTALLER.read_text()
        match = re.search(
            var + r"=\"\$\{" + var + r":-\$\(printf '%s' '([A-Za-z0-9+/=]+)'", content
        )
        self.assertIsNotNone(match, f"{var} default must stay base64-obfuscated")
        return base64.b64decode(match.group(1)).decode()

    def test_defaults(self):
        self.assertEqual(self.decoded_default("DB_HOST"), "127.0.0.1")
        self.assertEqual(self.decoded_default("DB_PORT"), "5432")
        self.assertEqual(self.decoded_default("DB_NAME"), "powerdns")
        self.assertEqual(self.decoded_default("DB_USERNAME"), "powerdns")


class TestPdnsConfContract(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        lines = INSTALLER.read_text().splitlines()
        start = next(i for i, line in enumerate(lines) if "pdns.conf" in line and "<<" in line)
        end = start + 1
        while lines[end].strip() != "EOF":
            end += 1
        cls.conf = render("\n".join(lines[start + 1 : end]))

    def test_gpgsql_backend(self):
        self.assertIn("launch=gpgsql", self.conf)
        self.assertIn("gpgsql-host=10.0.0.21", self.conf)
        self.assertIn("gpgsql-port=5432", self.conf)
        self.assertIn("gpgsql-dbname=powerdns", self.conf)
        self.assertIn("gpgsql-user=powerdns", self.conf)
        self.assertIn("gpgsql-password=db-pw", self.conf)

    def test_api_enabled_with_key(self):
        self.assertIn("api=yes", self.conf)
        self.assertIn("api-key=api-key", self.conf)
        self.assertIn("webserver-port=8081", self.conf)

    def test_config_permissions(self):
        content = INSTALLER.read_text()
        self.assertIn("chmod 640 /etc/pdns/pdns.conf", content)
        self.assertIn("chown root:pdns /etc/pdns/pdns.conf", content)


class TestBackendReadiness(unittest.TestCase):
    def test_schema_initialised_only_when_missing(self):
        content = INSTALLER.read_text()
        self.assertIn("information_schema.tables WHERE table_schema='public' AND table_name='domains'", content)
        self.assertIn("schema.pgsql.sql", content)

    def test_selinux_network_connect(self):
        self.assertIn("pdns_can_network_connect 1", INSTALLER.read_text())

    def test_api_readiness_uses_key_header(self):
        self.assertIn(
            'curl -fsS -H "X-API-Key: ${API_KEY}" "http://localhost:8081/api/v1/servers/localhost"',
            INSTALLER.read_text(),
        )


if __name__ == "__main__":
    unittest.main()
