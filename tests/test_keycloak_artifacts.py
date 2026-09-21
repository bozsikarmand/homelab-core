#!/usr/bin/env python3
"""Validator and artifact tests for the Keycloak provisioner scripts.

install-keycloak.sh: the .env contract (public https hostname behind
the tunnel, 0600 permissions) and the external-DB compose variant with
the tcpKeepAlive JDBC flag and the management-port healthcheck.
configure-keycloak.sh: the realm/client identifier and redirect-URI
validators.

Executed in CI by the python-tests job; also runnable locally:
    python3 -m unittest discover -s tests -v
"""

import subprocess
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
KEYCLOAK_DIR = (
    ROOT / "infrastructure" / "terraform" / "modules" / "provisioner-keycloak" / "scripts"
)
INSTALLER = KEYCLOAK_DIR / "install-keycloak.sh"
CONFIGURER = KEYCLOAK_DIR / "configure-keycloak.sh"
MODULE_MAIN_TF = (
    ROOT / "infrastructure" / "terraform" / "modules" / "provisioner-keycloak" / "main.tf"
)

VARS = {
    "KEYCLOAK_VERSION": "26.0.5",
    "POSTGRES_HOST": "10.0.0.21",
    "POSTGRES_PORT": "5432",
    "POSTGRES_DB": "keycloak",
    "POSTGRES_USER": "keycloak",
    "POSTGRES_PASSWORD": "dbpw",
    "KC_HOSTNAME": "https://sso.example.com",
    "KC_PROXY_HEADERS": "xforwarded",
    "KC_HTTP_ENABLED": "true",
    "KC_HEALTH_ENABLED": "true",
    "KEYCLOAK_ADMIN": "admin",
    "KEYCLOAK_ADMIN_PASSWORD": "adminpw",
}


def render(body: str) -> str:
    for name, value in VARS.items():
        body = body.replace("${" + name + "}", value)
    return body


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


class TestInstallEnvContract(unittest.TestCase):
    def test_env_file_sources_and_permissions(self):
        content = INSTALLER.read_text()
        self.assertIn("KC_HOSTNAME=https://${DOMAIN}", content)
        self.assertIn("KC_PROXY_HEADERS=xforwarded", content)
        self.assertIn("chmod 600 /opt/keycloak/.env", content)


class TestExternalDbCompose(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        lines = INSTALLER.read_text().splitlines()
        # external-DB variant is the FIRST podman-compose heredoc
        start = next(i for i, line in enumerate(lines) if "podman-compose.yml << 'EOF'" in line)
        end = start + 1
        while lines[end].strip() != "EOF":
            end += 1
        cls.compose = render("\n".join(lines[start + 1 : end]))

    def test_jdbc_url_keeps_pooled_connections_alive(self):
        self.assertIn(
            "jdbc:postgresql://10.0.0.21:5432/keycloak?tcpKeepAlive=true", self.compose
        )

    def test_healthcheck_targets_the_management_port(self):
        # 9000 is the management port; 8080 answers 200 even when crashed
        self.assertIn("exec 3<>/dev/tcp/127.0.0.1/9000", self.compose)
        self.assertIn('"8080:8080"', self.compose)
        self.assertIn('"9000:9000"', self.compose)

    def test_public_hostname_and_proxy_headers(self):
        self.assertIn("KC_HOSTNAME: https://sso.example.com", self.compose)
        self.assertIn("KC_PROXY_HEADERS: xforwarded", self.compose)


class TestPermanentRealmAdminContract(unittest.TestCase):
    """Keycloak 26 removes the bootstrap admin after provisioning, so the
    provisioner itself must create the permanent realm admin that later
    sections (gitlab-ce kcadm, orchestrator auto-config) authenticate with."""

    def test_env_template_carries_the_orchestrator_admin_creds(self):
        content = MODULE_MAIN_TF.read_text()
        self.assertIn("ORCHESTRATOR_ADMIN_EMAIL=", content)
        self.assertIn("ORCHESTRATOR_ADMIN_PASSWORD_B64=", content)

    def test_configure_script_creates_the_user_and_decodes_the_password(self):
        content = CONFIGURER.read_text()
        self.assertIn('ORCHESTRATOR_ADMIN_PASSWORD=$(printf', content)
        self.assertIn('create users -r "${REALM}"', content)
        self.assertIn('add-roles -r "${REALM}"', content)


    def test_admin_password_has_no_special_chars(self):
        # special chars would be corrupted between the unquoted .env line /
        # compose env and the container (the default set contains '$') —
        # the bootstrap admin password would never match the terraform
        # output and every kcadm login fails with invalid_user_credentials.
        main_tf = MODULE_MAIN_TF.read_text()
        block = main_tf.split('resource "random_password" "admin_password"')[1].split("}")[0]
        self.assertIn("special = false", block)

    def test_keycloak_26_bootstrap_admin_env_names(self):
        # KEYCLOAK_ADMIN(_PASSWORD) env vars were REMOVED in Keycloak 26 —
        # with them the container starts with NO bootstrap admin and every
        # kcadm login fails with invalid_user_credentials.
        content = INSTALLER.read_text()
        self.assertIn("KC_BOOTSTRAP_ADMIN_USERNAME", content)
        self.assertIn("KC_BOOTSTRAP_ADMIN_PASSWORD", content)
        self.assertNotIn("KEYCLOAK_ADMIN", content)


class TestConfigureValidators(unittest.TestCase):
    def assertAccepted(self, function: str, *args: str):
        result = run_function(CONFIGURER, function, list(args))
        self.assertEqual(result.returncode, 0, f"{function}{args}: {result.stderr}")

    def assertRejected(self, function: str, *args: str):
        result = run_function(CONFIGURER, function, list(args))
        self.assertNotEqual(result.returncode, 0, f"{function}{args} must be rejected")
        self.assertIn("ERROR", result.stderr)

    def test_identifier(self):
        self.assertAccepted("validate_identifier", "", "realm")  # optional by design
        self.assertAccepted("validate_identifier", "homelab", "realm")
        self.assertAccepted("validate_identifier", "client-1_x", "client")
        self.assertRejected("validate_identifier", "bad;realm", "realm")

    def test_url_and_redirect_uris(self):
        self.assertAccepted("validate_url", "https://sso.example.com", "url")
        self.assertRejected("validate_url", "http://", "url")
        self.assertAccepted("validate_url_optional", "", "url")
        self.assertAccepted(
            "validate_redirect_uris_optional",
            "https://app.example.com/cb, https://app2.example.com/cb",
            "redirect",
        )
        self.assertRejected("validate_redirect_uris_optional", "notaurl", "redirect")


if __name__ == "__main__":
    unittest.main()
