#!/usr/bin/env python3
"""Artifact and failure-contract tests for the WireGuard provisioner script.

install-wireguard.sh: the PUBLIC_ENDPOINT/PEERS contract and base64 decode
failure mode, the obfuscated network defaults, the kernel-module fallback
(UEK vs generic cloud images), and the server/peer config templates
(key permissions, NAT rules, full-tunnel peer profile).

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
    ROOT / "infrastructure" / "terraform" / "modules" / "provisioner-wireguard" / "scripts"
)
INSTALLER = SCRIPTS_DIR / "install-wireguard.sh"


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
    def test_missing_endpoint_and_peers_rejected(self):
        result = run_installer({"PUBLIC_ENDPOINT": "", "PEERS_B64": ""})
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("required", result.stderr)

    def test_undecodable_peers_rejected(self):
        result = run_installer(
            {"PUBLIC_ENDPOINT": "vpn.example.com", "PEERS_B64": "!!!not-base64!!!"}
        )
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Failed to decode PEERS", result.stderr)


class TestObfuscatedDefaults(unittest.TestCase):
    """Defaults are base64-obfuscated; decode and pin the expected values."""

    def decoded_default(self, var: str) -> str:
        content = INSTALLER.read_text()
        match = re.search(
            var + r"=\"\$\{" + var + r":-\$\(printf '%s' '([A-Za-z0-9+/=]+)'", content
        )
        self.assertIsNotNone(match, f"{var} default must stay base64-obfuscated")
        return base64.b64decode(match.group(1)).decode()

    def test_listen_port_default(self):
        self.assertEqual(self.decoded_default("LISTEN_PORT"), "51820")

    def test_subnet_default(self):
        self.assertEqual(self.decoded_default("VPN_SUBNET"), "10.200.200.0/24")

    def test_server_ip_default(self):
        self.assertEqual(self.decoded_default("SERVER_IP"), "10.200.200.1")


class TestEnsurePackageSegfaultTolerance(unittest.TestCase):
    def test_dnf_exit_139_after_successful_transaction_is_tolerated(self):
        # dnf segfaults during teardown on OL9 UEK after big transactions;
        # the installer must trust the rpm db instead of the exit code
        content = INSTALLER.read_text()
        self.assertIn('sudo dnf install -y "$pkg" || {', content)
        self.assertIn('rpm -q "$pkg" >/dev/null 2>&1 || {', content)
        self.assertIn("ERROR: failed to install $pkg", content)


class TestKernelModuleFallback(unittest.TestCase):
    def test_uek_images_get_uek_modules(self):
        content = INSTALLER.read_text()
        self.assertIn('uname -r | grep -q \'uek\'', content)
        self.assertIn('ensure_package "kernel-uek-modules-$(uname -r)"', content)

    def test_generic_images_get_modules_extra(self):
        self.assertIn('ensure_package "kernel-modules-extra"', INSTALLER.read_text())

    def test_module_load_failure_aborts(self):
        self.assertIn("ERROR: Failed to load wireguard kernel module", INSTALLER.read_text())


class TestServerConfigTemplate(unittest.TestCase):
    def setUp(self):
        content = INSTALLER.read_text()
        start = next(i for i, line in enumerate(content.splitlines()) if "wg0.conf <<EOF" in line)
        lines = content.splitlines()
        end = start + 1
        while lines[end].strip() != "EOF":
            end += 1
        self.template = "\n".join(lines[start + 1 : end])

    def test_nat_and_forwarding_rules(self):
        self.assertIn("iptables -t nat -A POSTROUTING -o ${DEFAULT_IF} -j MASQUERADE", self.template)
        self.assertIn("ip6tables -t nat -A POSTROUTING -o ${DEFAULT_IF} -j MASQUERADE", self.template)
        self.assertIn("PostDown = iptables -D FORWARD", self.template)

    def test_config_and_directories_restricted(self):
        content = INSTALLER.read_text()
        self.assertIn("chmod 700 /etc/wireguard", content)
        self.assertIn("chmod 600 /etc/wireguard/wg0.conf", content)
        self.assertIn("chmod 700 /opt/wireguard/peers", content)
        self.assertIn('chmod 600 "/opt/wireguard/peers/${name}.conf"', content)


class TestPeerConfigTemplate(unittest.TestCase):
    def test_full_tunnel_profile(self):
        content = INSTALLER.read_text()
        self.assertIn("AllowedIPs = 0.0.0.0/0, ::/0", content)
        self.assertIn("PersistentKeepalive = 25", content)
        self.assertIn("Endpoint = ${PUBLIC_ENDPOINT}:${LISTEN_PORT}", content)
        self.assertIn("DNS = ${SERVER_IP}", content)

    def test_peers_are_indexed_from_the_subnet(self):
        content = INSTALLER.read_text()
        self.assertIn('peer_ip="${VPN_SUBNET%.*}.${PEER_INDEX}"', content)
        self.assertIn("PEER_INDEX=2", content)


if __name__ == "__main__":
    unittest.main()
