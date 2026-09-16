#!/usr/bin/env python3
"""Validator and artifact tests for the Infisical provisioner script.

install-infisical.sh: domain/URL validators, the .env secret contract
(0600, telemetry off, service-scoped DB/Redis URIs), the compose stack
(health-gated startup, :Z volumes), and the rootless systemd user unit.

Executed in CI by the python-tests job; also runnable locally:
    python3 -m unittest discover -s tests -v
"""

import subprocess
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SCRIPTS_DIR = (
    ROOT / "infrastructure" / "terraform" / "modules" / "provisioner-infisical" / "scripts"
)
INSTALLER = SCRIPTS_DIR / "install-infisical.sh"

VARS = {
    "SITE_URL": "https://secrets.example.com",
    "ENCRYPTION_KEY": "enc-key",
    "AUTH_SECRET": "auth-secret",
    "POSTGRES_PASSWORD": "pg-pw",
    "REDIS_PASSWORD": "redis-pw",
    "POSTGRES_USER": "infisical",
    "POSTGRES_DB": "infisical",
    "DB_CONNECTION_URI": "postgresql://infisical:pg-pw@postgres:5432/infisical",
    "REDIS_URL": "redis://default:redis-pw@redis:6379",
    "TELEMETRY_ENABLED": "false",
}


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


class TestValidators(unittest.TestCase):
    def assertAccepted(self, function: str, *args: str):
        result = run_function(INSTALLER, function, list(args))
        self.assertEqual(result.returncode, 0, f"{function}{args}: {result.stderr}")

    def assertRejected(self, function: str, *args: str):
        result = run_function(INSTALLER, function, list(args))
        self.assertNotEqual(result.returncode, 0, f"{function}{args} must be rejected")

    def test_domain(self):
        self.assertAccepted("validate_domain", "example.com", "Domain")
        self.assertAccepted("validate_domain", "secrets.sub.example.com", "Domain")
        self.assertRejected("validate_domain", "", "Domain")
        self.assertRejected("validate_domain", "Bad_Domain", "Domain")
        self.assertRejected("validate_domain", "-leading-dash", "Domain")
        self.assertRejected("validate_domain", "UPPERCASE", "Domain")

    def test_url(self):
        self.assertAccepted("validate_url", "https://secrets.example.com", "Site URL")
        self.assertRejected("validate_url", "", "Site URL")
        self.assertRejected("validate_url", "http://", "Site URL")
        self.assertRejected("validate_url", "secrets.example.com", "Site URL")


class TestEnvContract(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        lines = INSTALLER.read_text().splitlines()
        start = next(
            i
            for i, line in enumerate(lines)
            if ".env" in line and "<<" in line and line.rstrip().endswith("EOF")
        )
        end = start + 1
        while lines[end].strip() != "EOF":
            end += 1
        body = "\n".join(lines[start + 1 : end])
        for name, value in VARS.items():
            body = body.replace("$" + name, value)
        cls.env_file = body

    def test_permissions(self):
        self.assertIn("chmod 600", INSTALLER.read_text())

    def test_telemetry_disabled(self):
        self.assertIn("TELEMETRY_ENABLED=false", self.env_file)

    def test_service_scoped_database_uri(self):
        self.assertIn("DB_CONNECTION_URI=postgresql://infisical:pg-pw@postgres:5432/infisical", self.env_file)

    def test_service_scoped_redis_uri(self):
        self.assertIn("REDIS_URL=redis://default:redis-pw@redis:6379", self.env_file)


class TestComposeArtifact(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.compose = INSTALLER.read_text()

    def test_database_and_redis_images_pinned(self):
        self.assertIn("docker.io/library/postgres:14-alpine", self.compose)
        self.assertIn("docker.io/library/redis:7-alpine", self.compose)

    def test_infisical_image_pinned(self):
        self.assertIn("docker.io/infisical/infisical:v0.165.12", self.compose)
        self.assertNotIn("infisical:latest", self.compose)

    def test_redis_requires_password(self):
        self.assertIn("redis-server --requirepass ${REDIS_PASSWORD}", self.compose)

    def test_health_gated_startup(self):
        self.assertIn("pg_isready -U ${POSTGRES_USER} -d ${POSTGRES_DB}", self.compose)
        self.assertIn('["CMD", "redis-cli", "-a", "${REDIS_PASSWORD}", "ping"]', self.compose)
        self.assertIn("condition: service_healthy", self.compose)

    def test_volumes_use_selinux_private_label(self):
        self.assertIn("./postgres-data:/var/lib/postgresql/data:Z", self.compose)
        self.assertIn("./redis-data:/data:Z", self.compose)

    def test_app_exposes_port(self):
        self.assertIn('"8080:8080"', self.compose)


class TestSystemdUserUnit(unittest.TestCase):
    def test_unit_contract(self):
        content = INSTALLER.read_text()
        self.assertIn("ExecStart=/usr/bin/podman-compose up", content)
        self.assertIn("WorkingDirectory=$INFISICAL_DIR", content)
        self.assertIn("WantedBy=default.target", content)

    def test_ownership_handed_to_deploy_user(self):
        content = INSTALLER.read_text()
        self.assertIn('chown -R deploy:deploy "$INFISICAL_DIR"', content)
        self.assertIn("chown -R deploy:deploy /home/deploy/.config", content)


if __name__ == "__main__":
    unittest.main()
