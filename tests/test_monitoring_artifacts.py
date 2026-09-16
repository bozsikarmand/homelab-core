#!/usr/bin/env python3
"""Artifact and failure-contract tests for the monitoring provisioner
script.

install-monitoring.sh: the Grafana admin password contract, the
datasource provisioning, the Loki config, the compose stack (pinned
Loki, retention, sign-up disabled) and the systemd user unit.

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
    ROOT / "infrastructure" / "terraform" / "modules" / "provisioner-monitoring" / "scripts"
)
INSTALLER = SCRIPTS_DIR / "install-monitoring.sh"

VARS = {
    "GRAFANA_ADMIN_PASSWORD": "grafana-pw",
    "DOMAIN": "example.com",
}


def render(body: str) -> str:
    for name, value in VARS.items():
        body = body.replace("${" + name + "}", value)
    return body


def extract_heredoc(*markers: str) -> str:
    lines = INSTALLER.read_text().splitlines()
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
    def test_missing_password_rejected(self):
        result = run_installer({"GRAFANA_ADMIN_PASSWORD_B64": ""})
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("required", result.stderr)

    def test_undecodable_password_rejected_before_any_mutation(self):
        result = run_installer({"GRAFANA_ADMIN_PASSWORD_B64": "!!!not-base64!!!"})
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Failed to decode GRAFANA_ADMIN_PASSWORD", result.stderr)


class TestObfuscatedDefaults(unittest.TestCase):
    def test_domain_default_decodes_to_local(self):
        content = INSTALLER.read_text()
        match = re.search(r"DOMAIN=\"\$\{DOMAIN:-\$\(printf '%s' '([A-Za-z0-9+/=]+)'", content)
        self.assertIsNotNone(match, "DOMAIN default must stay base64-obfuscated")
        self.assertEqual(base64.b64decode(match.group(1)).decode(), "local")


class TestDatasourceProvisioning(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.conf = extract_heredoc("datasources.yml")

    def test_victoriametrics_default(self):
        self.assertIn("type: prometheus", self.conf)
        self.assertIn("url: http://victoriametrics:8428", self.conf)
        self.assertIn("isDefault: true", self.conf)

    def test_loki_datasource(self):
        self.assertIn("type: loki", self.conf)
        self.assertIn("url: http://loki:3100", self.conf)


class TestComposeArtifact(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.compose = extract_heredoc("podman-compose.yml")

    def test_retention_and_listen_addr(self):
        self.assertIn("--retentionPeriod=30d", self.compose)
        self.assertIn("--httpListenAddr=:8428", self.compose)

    def test_loki_image_pinned(self):
        self.assertIn("docker.io/grafana/loki:2.9.17", self.compose)

    def test_victoriametrics_and_grafana_images_pinned(self):
        self.assertIn("docker.io/victoriametrics/victoria-metrics:v1.152.0", self.compose)
        self.assertIn("docker.io/grafana/grafana:13.2.2", self.compose)
        self.assertNotIn(":latest", self.compose)

    def test_grafana_hardening(self):
        self.assertIn("GF_SECURITY_ADMIN_PASSWORD: grafana-pw", self.compose)
        self.assertIn('GF_USERS_ALLOW_SIGN_UP: "false"', self.compose)
        self.assertIn('GF_SERVER_ROOT_URL: "https://monitoring.example.com"', self.compose)

    def test_volumes_use_selinux_private_label(self):
        self.assertIn("/opt/monitoring/loki/loki.yml:/etc/loki/loki.yml:ro,Z", self.compose)
        self.assertIn(
            "/opt/monitoring/grafana/provisioning:/etc/grafana/provisioning:ro,Z", self.compose
        )


class TestSystemdUserUnit(unittest.TestCase):
    def test_unit_contract(self):
        content = INSTALLER.read_text()
        self.assertIn("Type=oneshot", content)
        self.assertIn("RemainAfterExit=yes", content)
        self.assertIn("WantedBy=default.target", content)
        self.assertIn("systemctl --user enable monitoring-compose.service", content)

    def test_images_pre_pulled_with_retry(self):
        content = INSTALLER.read_text()
        self.assertIn("podman pull --retry 5", content)


if __name__ == "__main__":
    unittest.main()
