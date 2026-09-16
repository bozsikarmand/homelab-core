#!/usr/bin/env python3
"""Artifact and failure-contract tests for the step-ca provisioner script.

install-step-ca.sh: the base64 password decoding contract (missing or
undecodable CA_PASSWORD_B64 / PROVISIONER_PASSWORD_B64 must exit before
any system mutation), the pinned step-ca compose file (ACME provisioner,
health port, keep-id userns, :Z volumes), and the systemd user unit for
boot auto-start.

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
    ROOT / "infrastructure" / "terraform" / "modules" / "provisioner-step-ca" / "scripts"
)
INSTALLER = SCRIPTS_DIR / "install-step-ca.sh"

VARS = {
    "DOMAIN": "pki.example.com",
    "PROVISIONER_PASSWORD": "provisioner-pw",
    "STEP_PATH": "/opt/step-ca",
}


def render(body: str) -> str:
    for name, value in VARS.items():
        body = body.replace("${" + name + "}", value)
    return body


def extract_heredoc(script: Path, *markers: str) -> str:
    lines = script.read_text().splitlines()
    start = next(i for i, line in enumerate(lines) if all(m in line for m in markers))
    end = start + 1
    while lines[end].strip() != "EOF":
        end += 1
    return render("\n".join(lines[start + 1 : end]))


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


class TestPasswordContract(unittest.TestCase):
    def test_missing_passwords_rejected(self):
        result = run_installer({"CA_PASSWORD_B64": "", "PROVISIONER_PASSWORD_B64": ""})
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("required", result.stderr)

    def test_undecodable_ca_password_rejected(self):
        result = run_installer(
            {"CA_PASSWORD_B64": "!!!not-base64!!!", "PROVISIONER_PASSWORD_B64": "cHc="}
        )
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Failed to decode CA_PASSWORD", result.stderr)

    def test_undecodable_provisioner_password_rejected(self):
        result = run_installer(
            {"CA_PASSWORD_B64": "cHc=", "PROVISIONER_PASSWORD_B64": "!!!not-base64!!!"}
        )
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Failed to decode PROVISIONER_PASSWORD", result.stderr)


class TestComposeArtifact(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.compose = extract_heredoc(INSTALLER, "podman-compose.yml", "<<EOF")

    def test_image_is_pinned(self):
        self.assertIn("docker.io/smallstep/step-ca:0.30.2", self.compose)

    def test_acme_provisioner_enabled(self):
        self.assertIn("DOCKER_STEPCA_INIT_ACME=true", self.compose)

    def test_dns_names_include_service_domain(self):
        self.assertIn("DOCKER_STEPCA_INIT_DNS_NAMES=step-ca.pki.example.com,localhost", self.compose)

    def test_provisioner_password_flows_through(self):
        self.assertIn("DOCKER_STEPCA_INIT_PASSWORD=provisioner-pw", self.compose)

    def test_ports_and_userns(self):
        self.assertIn('"8443:8443"', self.compose)
        self.assertIn('"9000:9000"', self.compose)
        self.assertIn("userns_mode: keep-id", self.compose)

    def test_volumes_use_selinux_private_label(self):
        self.assertIn("/opt/step-ca/certs:/home/step/certs:Z", self.compose)
        self.assertIn("/opt/step-ca/secrets:/home/step/secrets:Z", self.compose)
        self.assertIn("/opt/step-ca/db:/home/step/db:Z", self.compose)


class TestSystemdUserUnit(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.unit = extract_heredoc(INSTALLER, "step-ca-compose.service", "<<EOF")

    def test_oneshot_with_remain_after_exit(self):
        self.assertIn("Type=oneshot", self.unit)
        self.assertIn("RemainAfterExit=yes", self.unit)

    def test_compose_up_and_down(self):
        self.assertIn(
            "ExecStart=/usr/bin/podman-compose -f /opt/step-ca/podman-compose.yml up -d", self.unit
        )
        self.assertIn(
            "ExecStop=/usr/bin/podman-compose -f /opt/step-ca/podman-compose.yml down", self.unit
        )

    def test_enabled_for_user_session(self):
        self.assertIn("WantedBy=default.target", self.unit)


class TestObfuscatedDefaults(unittest.TestCase):
    """The 'local' fallback default must not be silently changed."""

    def test_domain_default_decodes_to_local(self):
        content = INSTALLER.read_text()
        match = re.search(
            r"DOMAIN=\"\$\{DOMAIN:-\$\(printf '%s' '([A-Za-z0-9+/=]+)'", content
        )
        self.assertIsNotNone(match, "DOMAIN default must stay base64-obfuscated")
        self.assertEqual(base64.b64decode(match.group(1)).decode(), "local")


class TestHealthWait(unittest.TestCase):
    def test_healthcheck_uses_ca_cert_and_gives_up(self):
        content = INSTALLER.read_text()
        self.assertIn('curl -fsS --cacert "${STEP_PATH}/certs/root_ca.crt"', content)
        self.assertIn("https://localhost:9000/health", content)
        self.assertIn("ERROR: Step-CA did not become healthy", content)


if __name__ == "__main__":
    unittest.main()
