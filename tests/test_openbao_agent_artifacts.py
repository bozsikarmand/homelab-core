#!/usr/bin/env python3
"""Validator and artifact tests for the OpenBao Agent provisioner scripts.

install-agent.sh: version validation (semver with optional prerelease,
no leading 'v') and the binary download/permissions contract.
configure-agent.sh: URL/bool validators, the base64 role/secret-id decode
failure mode, and the rendered agent.hcl + systemd unit (AppRole paths,
token sink mode, hardening directives).

Executed in CI by the python-tests job; also runnable locally:
    python3 -m unittest discover -s tests -v
"""

import subprocess
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SCRIPTS_DIR = (
    ROOT / "infrastructure" / "terraform" / "modules" / "provisioner-openbao-agent" / "scripts"
)
INSTALLER = SCRIPTS_DIR / "install-agent.sh"
CONFIGURER = SCRIPTS_DIR / "configure-agent.sh"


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


def run_script(script: Path, env: dict[str, str]) -> subprocess.CompletedProcess:
    import os

    full_env = {k: v for k, v in os.environ.items() if k != "ENV_FILE"}
    full_env.update(env)
    return subprocess.run(
        ["bash", str(script)],
        capture_output=True,
        text=True,
        timeout=10,
        env=full_env,
    )


class TestInstallValidators(unittest.TestCase):
    def assertAccepted(self, function: str, *args: str):
        result = run_function(INSTALLER, function, list(args))
        self.assertEqual(result.returncode, 0, f"{function}{args}: {result.stderr}")

    def assertRejected(self, function: str, *args: str):
        result = run_function(INSTALLER, function, list(args))
        self.assertNotEqual(result.returncode, 0, f"{function}{args} must be rejected")

    def test_version(self):
        self.assertAccepted("validate_version", "2.1.0", "OpenBao version")
        self.assertAccepted("validate_version", "2.1", "OpenBao version")
        self.assertAccepted("validate_version", "2.1.0-beta1", "OpenBao version")
        self.assertAccepted("validate_version", "2.1.0-rc.1", "OpenBao version")
        self.assertRejected("validate_version", "", "OpenBao version")
        self.assertRejected("validate_version", "v2.1.0", "OpenBao version")
        self.assertRejected("validate_version", "2.x", "OpenBao version")
        self.assertRejected("validate_version", "latest", "OpenBao version")
        self.assertRejected("validate_version", "2.1.0 extra", "OpenBao version")


class TestInstallArtifact(unittest.TestCase):
    def test_release_download_url(self):
        content = INSTALLER.read_text()
        self.assertIn(
            "https://github.com/openbao/openbao/releases/download/v${OPENBAO_VERSION}/"
            "bao_${OPENBAO_VERSION}_linux_${BAO_ARCH}.tar.gz",
            content,
        )

    def test_architecture_mapping(self):
        content = INSTALLER.read_text()
        self.assertIn('x86_64)  BAO_ARCH="amd64" ;;', content)
        self.assertIn('aarch64) BAO_ARCH="arm64" ;;', content)
        self.assertIn("Unsupported architecture", content)

    def test_binary_installed_root_owned_executable(self):
        self.assertIn(
            "sudo install -o root -g root -m 0755", INSTALLER.read_text()
        )

    def test_agent_user_is_system_account(self):
        content = INSTALLER.read_text()
        self.assertIn("--system", content)
        self.assertIn("--shell /usr/sbin/nologin", content)

    def test_state_directories_restricted(self):
        content = INSTALLER.read_text()
        self.assertIn("sudo chmod 750 /etc/openbao-agent /var/lib/openbao-agent", content)


class TestConfigureValidators(unittest.TestCase):
    def assertAccepted(self, function: str, *args: str):
        result = run_function(CONFIGURER, function, list(args))
        self.assertEqual(result.returncode, 0, f"{function}{args}: {result.stderr}")

    def assertRejected(self, function: str, *args: str):
        result = run_function(CONFIGURER, function, list(args))
        self.assertNotEqual(result.returncode, 0, f"{function}{args} must be rejected")

    def test_url(self):
        self.assertAccepted("validate_url", "https://openbao.example.com:8200", "OpenBao address")
        self.assertAccepted("validate_url", "http://10.0.0.10", "OpenBao address")
        self.assertRejected("validate_url", "", "OpenBao address")
        self.assertRejected("validate_url", "http://", "OpenBao address")
        self.assertRejected("validate_url", "ftp://openbao.example.com", "OpenBao address")
        self.assertRejected("validate_url", "openbao.example.com:8200", "OpenBao address")

    def test_bool(self):
        self.assertAccepted("validate_bool", "true", "skip-tls-verify")
        self.assertAccepted("validate_bool", "false", "skip-tls-verify")
        self.assertRejected("validate_bool", "yes", "skip-tls-verify")
        self.assertRejected("validate_bool", "", "skip-tls-verify")


class TestConfigureDecodeContract(unittest.TestCase):
    # The script tees stdout+stderr into /var/log; when the log is not
    # writable the error text still reaches stdout, so assert on the
    # combined output.

    def test_undecodable_role_id_rejected_before_privileged_steps(self):
        result = run_script(
            CONFIGURER,
            {
                "OPENBAO_ADDR": "https://openbao.example.com:8200",
                "SKIP_TLS_VERIFY": "false",
                "ROLE_ID_B64": "!!!not-base64!!!",
                "SECRET_ID_B64": "c2VjcmV0",
            },
        )
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Failed to decode Role ID", result.stdout + result.stderr)

    def test_undecodable_secret_id_rejected(self):
        result = run_script(
            CONFIGURER,
            {
                "OPENBAO_ADDR": "https://openbao.example.com:8200",
                "SKIP_TLS_VERIFY": "false",
                "ROLE_ID_B64": "cm9sZQ==",
                "SECRET_ID_B64": "!!!not-base64!!!",
            },
        )
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Failed to decode Secret ID", result.stdout + result.stderr)


class TestAgentHclTemplate(unittest.TestCase):
    def setUp(self):
        content = CONFIGURER.read_text()
        lines = content.splitlines()
        start = next(i for i, line in enumerate(lines) if "agent.hcl" in line and "EOHCL" in line)
        end = start + 1
        while lines[end].strip() != "EOHCL":
            end += 1
        self.template = "\n".join(lines[start + 1 : end])

    def test_vault_address_interpolated(self):
        self.assertIn('address = "${OPENBAO_ADDR}"', self.template)

    def test_tls_skip_verify_only_emitted_when_requested(self):
        self.assertIn('${TLS_CONFIG}', self.template)
        content = CONFIGURER.read_text()
        self.assertIn("TLS_CONFIG='tls_skip_verify = true'", content)

    def test_approle_files_and_persistence(self):
        self.assertIn('role_id_file_path   = "${AGENT_DIR}/role-id"', self.template)
        self.assertIn('secret_id_file_path = "${AGENT_DIR}/secret-id"', self.template)
        # the secret-id file must survive the first read — agents restart cleanly
        self.assertIn("remove_secret_id_file_after_reading = false", self.template)

    def test_token_sink_mode_0600(self):
        self.assertIn('path = "${AGENT_DIR}/token"', self.template)
        self.assertIn("mode = 0600", self.template)

    def test_credentials_written_0600(self):
        content = CONFIGURER.read_text()
        self.assertIn('sudo chmod 600 "${AGENT_DIR}/role-id" "${AGENT_DIR}/secret-id"', content)
        self.assertIn('sudo chmod 640 "${AGENT_DIR}/agent.hcl"', content)


class TestSystemdUnitTemplate(unittest.TestCase):
    def setUp(self):
        content = CONFIGURER.read_text()
        lines = content.splitlines()
        start = next(
            i for i, line in enumerate(lines) if "openbao-agent.service" in line and "EOSERVICE" in line
        )
        end = start + 1
        while lines[end].strip() != "EOSERVICE":
            end += 1
        self.template = "\n".join(lines[start + 1 : end])

    def test_runs_as_agent_user(self):
        self.assertIn("User=openbao-agent", self.template)
        self.assertIn("Group=openbao-agent", self.template)

    def test_hardening_directives(self):
        for directive in (
            "ProtectSystem=full",
            "ProtectHome=true",
            "NoNewPrivileges=true",
            "PrivateDevices=true",
            "PrivateTmp=true",
        ):
            self.assertIn(directive, self.template)

    def test_service_identity_and_reload(self):
        self.assertIn('Environment="SERVICE_ID=${SERVICE_ID}"', self.template)
        self.assertIn("ExecStart=/usr/local/bin/bao agent -config=${AGENT_DIR}/agent.hcl", self.template)
        self.assertIn("ExecReload=/bin/kill -HUP \\$MAINPID", self.template)


if __name__ == "__main__":
    unittest.main()
