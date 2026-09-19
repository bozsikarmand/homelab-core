#!/usr/bin/env python3
"""Artifact and failure-contract tests for the Ceph RGW provisioner script.

install-ceph-rgw.sh: the RGW password contract (missing/undecodable exits
before any mutation), the sed-safe secret sanitization, the digest-pinned
ceph/daemon image (compose + pre-pull), the rootful systemd unit and the
ready-state probe that treats 404 as "gateway is up".

Executed in CI by the python-tests job; also runnable locally:
    python3 -m unittest discover -s tests -v
"""

import base64
import os
import re
import subprocess
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SCRIPTS_DIR = (
    ROOT / "infrastructure" / "terraform" / "modules" / "provisioner-ceph-rgw" / "scripts"
)
INSTALLER = SCRIPTS_DIR / "install-ceph-rgw.sh"

VARS = {
    "RGW_USER": "homelab",
    "DEMO_SECRET_KEY": "demo-secret",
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
    full_env = {k: v for k, v in os.environ.items() if k != "ENV_FILE"}
    full_env.update(env)
    return subprocess.run(
        ["bash", str(INSTALLER)],
        capture_output=True,
        text=True,
        timeout=10,
        env=full_env,
    )


class TestDefinedFunctions(unittest.TestCase):
    def test_called_helpers_are_defined(self):
        content = INSTALLER.read_text()
        defined = set(re.findall(r"^([a-z_][a-z0-9_]*)\(\) \{", content, re.M))
        for helper in ("wait_for_dnf_lock", "ensure_package", "ensure_podman", "ensure_podman_compose"):
            if helper in content:
                self.assertIn(helper, defined, f"{helper} called but not defined")


class TestPasswordContract(unittest.TestCase):
    def test_missing_password_rejected(self):
        result = run_installer({"RGW_PASSWORD_B64": ""})
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("required", result.stderr)

    def test_undecodable_password_rejected_before_any_mutation(self):
        result = run_installer({"RGW_PASSWORD_B64": "!!!not-base64!!!"})
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Failed to decode RGW_PASSWORD", result.stderr)


class TestObfuscatedDefault(unittest.TestCase):
    def test_user_default_decodes_to_homelab(self):
        content = INSTALLER.read_text()
        match = re.search(
            r"RGW_USER=\"\$\{RGW_USER:-\$\(printf '%s' '([A-Za-z0-9+/=]+)'", content
        )
        self.assertIsNotNone(match, "RGW_USER default must stay base64-obfuscated")
        self.assertEqual(base64.b64decode(match.group(1)).decode(), "homelab")


class TestComposeArtifact(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.compose = extract_heredoc("podman-compose.yml", "<<EOF")

    def test_image_is_digest_pinned(self):
        self.assertIn(
            "docker.io/ceph/daemon@sha256:261bbe628f4b438f5bf10de5a8ee05282f2697a5a2cb7ff7668f776b61b9d586",
            self.compose,
        )
        self.assertNotIn("daemon:latest-pacific", self.compose)  # tag allowed in comments only

    def test_demo_mode_and_network(self):
        self.assertIn("privileged: true", self.compose)
        self.assertIn("CEPH_DAEMON=demo", self.compose)
        self.assertIn("MON_IP=127.0.0.1", self.compose)
        self.assertIn('"8080:8080"', self.compose)
        self.assertIn('"8443:8443"', self.compose)
        self.assertIn("/opt/ceph-rgw/etc:/opt/ceph-rgw/etc:Z", self.compose)

    def test_credentials_render(self):
        self.assertIn("CEPH_DEMO_UID=homelab", self.compose)
        self.assertIn("CEPH_DEMO_SECRET_KEY=demo-secret", self.compose)


class TestSecretSanitization(unittest.TestCase):
    def test_sed_delimiter_characters_are_sanitized(self):
        # the ceph demo entrypoint feeds the secret into sed with '/' delimiters
        content = INSTALLER.read_text()
        self.assertIn("tr '/+' '_-'", content)

    def test_sanitized_secret_is_what_gets_persisted(self):
        content = INSTALLER.read_text()
        self.assertIn('rgw_password: $pass}\' > /opt/ceph-rgw/etc/secrets.json', content)
        self.assertIn("chmod 600 /opt/ceph-rgw/etc/secrets.json", content)


class TestSystemdUnit(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        lines = INSTALLER.read_text().splitlines()
        start = next(i for i, line in enumerate(lines) if "ceph-rgw-compose.service" in line)
        end = start + 1
        while lines[end].strip() != "EOF":
            end += 1
        cls.unit = "\n".join(lines[start + 1 : end])

    def test_rootful_oneshot_unit(self):
        self.assertIn("Type=oneshot", self.unit)
        self.assertIn("RemainAfterExit=yes", self.unit)
        self.assertIn("WantedBy=multi-user.target", self.unit)
        self.assertIn("WorkingDirectory=/opt/ceph-rgw", self.unit)

    def test_enabled_with_daemon_reload(self):
        content = INSTALLER.read_text()
        self.assertIn("sudo systemctl daemon-reload", content)
        self.assertIn("sudo systemctl enable ceph-rgw-compose.service", content)


class TestReadinessProbe(unittest.TestCase):
    def test_accepts_empty_bucket_responses_as_ready(self):
        content = INSTALLER.read_text()
        self.assertIn('"$status" == "200" || "$status" == "403" || "$status" == "404"', content)

    def test_dumps_container_logs_on_timeout(self):
        self.assertIn("ERROR: Ceph RGW did not become ready", INSTALLER.read_text())
        self.assertIn("podman logs ceph-rgw --tail 50", INSTALLER.read_text())

    def test_pull_uses_the_pinned_digest_with_retries(self):
        content = INSTALLER.read_text()
        self.assertIn(
            "/usr/bin/podman pull --retry 5 docker.io/ceph/daemon@sha256:261bbe628f4b438f5bf10de5a8ee05282f2697a5a2cb7ff7668f776b61b9d586",
            content,
        )


if __name__ == "__main__":
    unittest.main()
