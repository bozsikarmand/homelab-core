#!/usr/bin/env python3
"""Artifact and failure-contract tests for the VPN (wstunnel + wg-easy)
provisioner script.

install-vpn.sh: the DOMAIN requirement, the wg-easy env contract (secret
permissions, loopback bind), the wstunnel download URL per architecture,
and the two systemd units (WebSocket restriction to WireGuard, the
privileged wg-easy container).

Executed in CI by the python-tests job; also runnable locally:
    python3 -m unittest discover -s tests -v
"""

import subprocess
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SCRIPTS_DIR = (
    ROOT / "infrastructure" / "terraform" / "modules" / "provisioner-vpn" / "scripts"
)
INSTALLER = SCRIPTS_DIR / "install-vpn.sh"

VARS = {
    "WG_HOST": "vpn.example.com",
    "WG_PORT": "51820",
    "WG_UI_PORT": "51821",
    "WG_DEFAULT_DNS": "1.1.1.1,8.8.8.8",
    "WG_EASY_UI_PASSWORD": "ui-pw",
    "WG_EASY_IMAGE": "ghcr.io/wg-easy/wg-easy:15",
}


def render(body: str) -> str:
    for name, value in VARS.items():
        body = body.replace("${" + name + "}", value)
    return body


def extract_heredoc(marker: str, quoted: bool) -> str:
    lines = INSTALLER.read_text().splitlines()
    start = next(i for i, line in enumerate(lines) if marker in line)
    end = start + 1
    while lines[end].strip() != "EOF":
        end += 1
    body = "\n".join(lines[start + 1 : end])
    return body if quoted else render(body)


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


class TestDomainRequirement(unittest.TestCase):
    def test_missing_domain_rejected_before_any_install_step(self):
        result = run_installer({"DOMAIN": ""})
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("DOMAIN", result.stderr)


class TestWgEasyEnvContract(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.env_file = extract_heredoc("wg-easy.env <<EOF", quoted=False)

    def test_ui_bound_to_loopback(self):
        self.assertIn("HOST=127.0.0.1", self.env_file)
        self.assertIn("PORT=51821", self.env_file)

    def test_wg_endpoint_and_dns(self):
        self.assertIn("WG_HOST=vpn.example.com", self.env_file)
        self.assertIn("WG_PORT=51820", self.env_file)
        self.assertIn("WG_DEFAULT_DNS=1.1.1.1,8.8.8.8", self.env_file)

    def test_init_credentials_and_cidr(self):
        self.assertIn("INIT_ENABLED=true", self.env_file)
        self.assertIn("INIT_USERNAME=admin", self.env_file)
        self.assertIn("INIT_PASSWORD=ui-pw", self.env_file)
        self.assertIn("INIT_IPV4_CIDR=10.200.200.0/24", self.env_file)
        self.assertIn("INIT_IPV6_CIDR=fd00:cafe::/64", self.env_file)

    def test_env_and_prefix_permissions(self):
        content = INSTALLER.read_text()
        self.assertIn("chmod 600 /etc/wg-easy/wg-easy.env", content)
        self.assertIn("chmod 600 /etc/wstunnel/prefix", content)


class TestWstunnelDownload(unittest.TestCase):
    def test_images_and_version_are_pinned(self):
        content = INSTALLER.read_text()
        self.assertIn('WSTUNNEL_VERSION="${WSTUNNEL_VERSION:-v10.6.2}"', content)
        self.assertIn('WG_EASY_IMAGE="${WG_EASY_IMAGE:-ghcr.io/wg-easy/wg-easy:15}"', content)

    def test_architecture_mapping(self):
        content = INSTALLER.read_text()
        self.assertIn('x86_64) WSTUNNEL_ARCH="linux_amd64" ;;', content)
        self.assertIn('aarch64|arm64) WSTUNNEL_ARCH="linux_arm64" ;;', content)
        self.assertIn('Unsupported architecture', content)

    def test_download_url_pattern(self):
        content = INSTALLER.read_text()
        self.assertIn(
            "https://github.com/erebe/wstunnel/releases/download/${WSTUNNEL_VERSION}/"
            "wstunnel_${WSTUNNEL_VERSION#v}_${WSTUNNEL_ARCH}.tar.gz",
            content,
        )


class TestWstunnelService(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.unit = extract_heredoc("wstunnel-server.service <<'EOF'", quoted=True)

    def test_websocket_restricted_to_wireguard(self):
        self.assertIn("--restrict-to 127.0.0.1:51820", self.unit)
        self.assertIn("--restrict-http-upgrade-path-prefix $(cat /etc/wstunnel/prefix)", self.unit)
        self.assertIn("ws://0.0.0.0:8080", self.unit)

    def test_restarts_and_wants_network(self):
        self.assertIn("Restart=always", self.unit)
        self.assertIn("Requires=network.target", self.unit)


class TestWgEasyService(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.unit = extract_heredoc("wg-easy.service <<EOF", quoted=False)

    def test_privileged_container_with_net_tun(self):
        self.assertIn("--network host", self.unit)
        self.assertIn("--privileged", self.unit)
        self.assertIn("--device /dev/net/tun", self.unit)
        self.assertIn("--env-file /etc/wg-easy/wg-easy.env", self.unit)

    def test_image_flows_into_exec_start(self):
        self.assertIn("ghcr.io/wg-easy/wg-easy:15", self.unit)


class TestIpForwarding(unittest.TestCase):
    def test_forwarding_enabled_and_persisted(self):
        content = INSTALLER.read_text()
        self.assertIn("sysctl -w net.ipv4.ip_forward=1", content)
        self.assertIn("sysctl -w net.ipv6.conf.all.forwarding=1", content)
        self.assertIn('echo "net.ipv4.ip_forward = 1" >> /etc/sysctl.conf', content)


if __name__ == "__main__":
    unittest.main()
