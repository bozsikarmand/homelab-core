#!/usr/bin/env python3
"""Validator and artifact tests for the Traefik installer.

Validators are exercised like the OpenBao suite (every validate_*/log_*
block extracted into a clean bash). The generated artifacts — the static
traefik.yml, the dynamic TLS store, and the hardened systemd unit — are
extracted from their heredocs and asserted structurally, including the
conditional HTTP provider block that only appears when an orchestrator
endpoint is configured.

Executed in CI by the python-tests job; also runnable locally:
    python3 -m unittest discover -s tests -v
"""

import re
import subprocess
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
INSTALLER = (
    ROOT
    / "infrastructure"
    / "terraform"
    / "modules"
    / "provisioner-proxy"
    / "scripts"
    / "install-traefik.sh"
)

TEST_VARS = {
    "BIND_ADDRESS": "0.0.0.0",
    "TRAEFIK_CONFIG_DIR": "/etc/traefik",
    "DOMAIN": "example.com",
    "HTTP_PROVIDER_URL": "http://orchestrator.internal:8080/traefik-config",
}


def extract_functions() -> str:
    lines = INSTALLER.read_text().splitlines()
    blocks = []
    i = 0
    prefixes = ("validate_", "log_")
    while i < len(lines):
        line = lines[i]
        if line.startswith(prefixes) and "() {" in line:
            if line.rstrip().endswith("}"):
                blocks.append(line)  # single-line function
            else:
                end = i + 1
                while end < len(lines) and lines[end] != "}":
                    end += 1
                blocks.append("\n".join(lines[i : end + 1]))
                i = end
        i += 1
    return "\n\n".join(blocks)


def run_function(function: str, args: list[str]) -> subprocess.CompletedProcess:
    code = extract_functions() + f"\n{function} " + " ".join(f"'{a}'" for a in args) + "\n"
    return subprocess.run(["bash", "-c", code], capture_output=True, text=True, timeout=10)


def extract_heredoc(target_fragment: str, occurrence: int = 0) -> str:
    """Extract a `cat > ...<fragment>... << EOF` body by target-path fragment."""
    lines = INSTALLER.read_text().splitlines()
    found = 0
    start = end = None
    for i, line in enumerate(lines):
        stripped = line.lstrip()
        if stripped.startswith(("cat > ", "cat >> ")) and target_fragment in stripped and stripped.endswith("<< EOF"):
            if found == occurrence:
                start = i + 1
                break
            found += 1
    if start is None:
        raise AssertionError(f"heredoc {target_fragment}#{occurrence} not found")
    end = start
    while end < len(lines) and lines[end].strip() != "EOF":
        end += 1
    return "\n".join(lines[start:end])


def render(body: str) -> str:
    for name, value in TEST_VARS.items():
        body = body.replace("${" + name + "}", value).replace(f'"${name}"', value).replace(f"${name}", value)
    return body


class TestValidators(unittest.TestCase):
    def assertAccepted(self, function: str, *args: str):
        result = run_function(function, list(args))
        self.assertEqual(result.returncode, 0, f"{function}{args}: {result.stderr}")

    def assertRejected(self, function: str, *args: str):
        result = run_function(function, list(args))
        self.assertNotEqual(result.returncode, 0, f"{function}{args} must be rejected")
        self.assertIn("ERROR", result.stderr)

    def test_version(self):
        self.assertAccepted("validate_version", "3.2.3", "version")
        self.assertAccepted("validate_version", "3.2", "version")
        self.assertAccepted("validate_version", "3.2.3-rc1", "version")
        self.assertRejected("validate_version", "latest", "version")
        self.assertRejected("validate_version", "v3.2.3", "version")
        self.assertRejected("validate_version", "", "version")

    def test_path(self):
        self.assertAccepted("validate_path", "/etc/traefik", "path")
        self.assertAccepted("validate_path", "/opt/traefik-3.2/config.d", "path")
        self.assertRejected("validate_path", "etc/traefik", "path")
        self.assertRejected("validate_path", "/path with spaces", "path")

    def test_domain_optional(self):
        self.assertAccepted("validate_domain_optional", "", "domain")
        self.assertAccepted("validate_domain_optional", "example.com", "domain")
        self.assertAccepted("validate_domain_optional", "sub.deep.example.co.uk", "domain")
        self.assertRejected("validate_domain_optional", "Bad_Domain", "domain")
        self.assertRejected("validate_domain_optional", "-leadingdash", "domain")

    def test_bool(self):
        self.assertAccepted("validate_bool", "true", "flag")
        self.assertAccepted("validate_bool", "false", "flag")
        self.assertRejected("validate_bool", "yes", "flag")

    def test_url_optional(self):
        self.assertAccepted("validate_url_optional", "", "url")
        self.assertAccepted("validate_url_optional", "https://orchestrator:8080/cfg", "url")
        self.assertAccepted("validate_url_optional", "http://10.0.0.2/traefik", "url")
        self.assertRejected("validate_url_optional", "ftp://x", "url")
        self.assertRejected("validate_url_optional", "not a url", "url")


class TestTraefikConfigArtifact(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.config = render(extract_heredoc("traefik.yml", occurrence=0))

    def test_entrypoints(self):
        self.assertIn("websecure:", self.config)
        self.assertRegex(self.config, r'address:\s*"0\.0\.0\.0:443"')
        self.assertRegex(self.config, r'address:\s*"0\.0\.0\.0:25565"')
        # the dashboard entrypoint must stay loopback-only
        self.assertRegex(self.config, r'address:\s*"127\.0\.0\.1:8081"')
        self.assertIn("tls: {}", self.config)

    def test_telemetry_disabled(self):
        self.assertIn("checkNewVersion: false", self.config)
        self.assertIn("sendAnonymousUsage: false", self.config)

    def test_file_provider_points_at_the_dynamic_directory(self):
        self.assertIn("directory: /etc/traefik/dynamic", self.config)
        self.assertIn("watch: true", self.config)


class TestHttpProviderBlock(unittest.TestCase):
    def test_block_references_the_orchestrator_endpoint(self):
        block = render(extract_heredoc("traefik.yml", occurrence=1))
        self.assertIn("http:", block)
        self.assertIn("endpoint: http://orchestrator.internal:8080/traefik-config", block)
        self.assertIn('pollInterval: "5s"', block)


class TestTlsStoreArtifact(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tls = render(extract_heredoc("tls.yml"))

    def test_default_store_uses_the_server_certificate(self):
        self.assertIn("tls:", self.tls)
        self.assertIn("certFile: /etc/traefik/certs/server.crt", self.tls)
        self.assertIn("keyFile: /etc/traefik/certs/server.key", self.tls)
        self.assertIn("defaultCertificate:", self.tls)


class TestTraefikServiceUnit(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.unit = render(extract_heredoc("traefik.service"))

    def test_runs_as_the_dedicated_user_with_notify_type(self):
        self.assertIn("Type=notify", self.unit)
        self.assertIn("User=traefik", self.unit)
        self.assertIn("Group=traefik", self.unit)
        self.assertIn("ExecStart=/usr/local/bin/traefik --configFile=/etc/traefik/traefik.yml", self.unit)

    def test_hardening_directives(self):
        for directive in (
            "NoNewPrivileges=true",
            "PrivateTmp=true",
            "ProtectSystem=strict",
            "ProtectHome=true",
            "ReadWritePaths=/var/log/traefik /etc/traefik",
        ):
            self.assertIn(directive, self.unit)

    def test_bind_capability_is_bounded(self):
        self.assertIn("AmbientCapabilities=CAP_NET_BIND_SERVICE", self.unit)
        self.assertIn("CapabilityBoundingSet=CAP_NET_BIND_SERVICE", self.unit)

    def test_restart_policy(self):
        self.assertIn("Restart=on-failure", self.unit)
        self.assertIn("RestartSec=5", self.unit)
        self.assertIn("WantedBy=multi-user.target", self.unit)


if __name__ == "__main__":
    unittest.main()
