#!/usr/bin/env python3
"""Structural tests for the artifacts install-openbao.sh generates.

The installer writes its systemd units and the OpenBao config.hcl via
unquoted heredocs. These tests extract each heredoc body from the
installer source, render the `${VAR}` placeholders with test values the
same way the installer's shell would, and assert the unit semantics the
operational runbooks depend on (SELinux volume labels, IPC_LOCK, the
unseal service lifecycle binding, listener config).

Executed in CI by the python-tests job; also runnable locally:
    python3 -m unittest discover -s tests -v
"""

import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
INSTALLER = (
    ROOT
    / "infrastructure"
    / "terraform"
    / "modules"
    / "provisioner-openbao"
    / "scripts"
    / "install-openbao.sh"
)

TEST_VARS = {
    "IMAGE": "openbao:2.4.4",
    "API_ADDR": "http://10.0.0.5:8200",
    "CLUSTER_ADDR": "http://10.0.0.5:8201",
    "STORAGE": "file",
    "ENABLE_UI": "true",
}


def extract_heredoc(marker: str) -> str:
    """Extract the body of `cat > ... << EOF` identified by its target path."""
    lines = INSTALLER.read_text().splitlines()
    start = end = None
    for i, line in enumerate(lines):
        if f"cat > {marker} << EOF" in line:
            start = i + 1
        elif start is not None and line.strip() == "EOF":
            end = i
            break
    if start is None or end is None:
        raise AssertionError(f"heredoc for {marker} not found")
    return "\n".join(lines[start:end])


def render(body: str) -> str:
    for name, value in TEST_VARS.items():
        body = body.replace("${" + name + "}", value)
    return body


class TestOpenbaoServiceUnit(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.unit = render(extract_heredoc("~/.config/systemd/user/openbao.service"))

    def test_unit_dependency_and_restart_policy(self):
        self.assertIn("After=network-online.target", self.unit)
        self.assertIn("Wants=network-online.target", self.unit)
        self.assertIn("Restart=on-failure", self.unit)
        self.assertIn("RestartSec=5", self.unit)
        self.assertIn("Type=simple", self.unit)

    def test_container_runs_rootless_with_host_networking(self):
        self.assertIn("ExecStart=/usr/bin/podman run --name openbao", self.unit)
        self.assertIn("--replace", self.unit)
        self.assertIn("--rm", self.unit)
        self.assertIn("--network=host", self.unit)
        self.assertIn("--userns=keep-id", self.unit)
        self.assertIn("--cap-add=IPC_LOCK", self.unit)
        self.assertIn("openbao:2.4.4 server -config=/openbao/config/config.hcl", self.unit)

    def test_all_volumes_carry_selinux_labels(self):
        volumes = re.findall(r"-v ([^\s]+)", self.unit)
        self.assertEqual(len(volumes), 4, volumes)
        for volume in volumes:
            self.assertTrue(volume.endswith(":z"), volume)
        self.assertIn("/opt/openbao/data:/openbao/data:z", self.unit)

    def test_stop_and_install_sections(self):
        self.assertIn("ExecStop=/usr/bin/podman stop openbao", self.unit)
        self.assertIn("WantedBy=default.target", self.unit)


class TestUnsealServiceUnit(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.unit = render(
            extract_heredoc("~/.config/systemd/user/openbao-unseal.service")
        )

    def test_lifecycle_bound_to_the_server(self):
        self.assertIn("After=openbao.service", self.unit)
        self.assertIn("BindsTo=openbao.service", self.unit)
        self.assertIn("WantedBy=openbao.service", self.unit)

    def test_runs_the_generated_helper_once(self):
        self.assertIn("Type=oneshot", self.unit)
        self.assertIn("RemainAfterExit=yes", self.unit)
        self.assertIn("ExecStart=%h/.local/bin/openbao-unseal.sh", self.unit)
        self.assertIn("ExecStartPre=/bin/sleep 5", self.unit)


class TestOpenbaoConfig(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.config = render(extract_heredoc("/opt/openbao/config/config.hcl"))

    def test_listener_and_ui(self):
        self.assertIn('listener "tcp"', self.config)
        self.assertIn("8200", self.config)
        # TLS is unconditional: the installer always generates a bootstrap
        # self-signed certificate
        self.assertRegex(self.config, r"tls_cert_file\s+= \"/openbao/certs/openbao\.crt\"")
        self.assertRegex(self.config, r"tls_key_file\s+= \"/openbao/certs/openbao\.key\"")
        self.assertIn("ui = true", self.config)

    def test_storage_backend(self):
        self.assertIn('storage "file"', self.config)
        self.assertIn("/openbao/data", self.config)

    def test_api_and_cluster_addresses(self):
        self.assertIn("api_addr", self.config)
        self.assertIn("http://10.0.0.5:8200", self.config)
        self.assertIn("cluster_addr", self.config)


if __name__ == "__main__":
    unittest.main()
