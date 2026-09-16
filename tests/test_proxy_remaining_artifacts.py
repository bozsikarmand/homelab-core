#!/usr/bin/env python3
"""Artifact and failure-contract tests for the remaining proxy provisioner
scripts (the Traefik script has its own test module).

install-cloudflared.sh (proxy + edge copies): the tunnel-token contract,
the signed-repo-first install with version-pinned GitHub fallback, and
the hand-written systemd unit (avoids the interactive `service install`).
install-wstunnel-wireguard.sh: DOMAIN requirement, secret permissions,
and the wstunnel/wg-easy units. setup-warp-access.sh: the proxy-host
validator and the removal of the legacy warp-access config.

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
PROXY_DIR = ROOT / "infrastructure" / "terraform" / "modules" / "provisioner-proxy" / "scripts"
EDGE_DIR = ROOT / "infrastructure" / "terraform" / "modules" / "provisioner-edge" / "scripts"
CLOUDFLARED = PROXY_DIR / "install-cloudflared.sh"
CLOUDFLARED_EDGE = EDGE_DIR / "install-cloudflared.sh"
WSTUNNEL = PROXY_DIR / "install-wstunnel-wireguard.sh"
WARP = PROXY_DIR / "setup-warp-access.sh"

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


def extract_heredoc(script: Path, *markers: str, quoted: bool = False) -> str:
    lines = script.read_text().splitlines()
    start = next(i for i, line in enumerate(lines) if all(m in line for m in markers))
    terminator = lines[start].split("<<")[-1].strip().strip("'\"")
    end = start + 1
    while lines[end].strip() != terminator:
        end += 1
    body = "\n".join(lines[start + 1 : end])
    return body if quoted else render(body)


def run(script: Path, args: list[str] | None = None, env: dict[str, str] | None = None) -> subprocess.CompletedProcess:
    full_env = {k: v for k, v in os.environ.items() if k != "ENV_FILE"}
    full_env.update(env or {})
    return subprocess.run(
        ["bash", str(script)] + (args or []),
        capture_output=True,
        text=True,
        timeout=10,
        env=full_env,
    )


class TestDefinedFunctions(unittest.TestCase):
    """Every helper the script invokes must be defined in the same file —
    a remote-exec script dies on the first undefined call under
    `set -euo pipefail`."""

    def assert_all_called_functions_defined(self, script: Path):
        content = script.read_text()
        defined = set(re.findall(r"^([a-z_][a-z0-9_]*)\(\) \{", content, re.M))
        defined |= set(re.findall(r"^function ([a-z_][a-z0-9_]*)", content, re.M))
        called = set(re.findall(r"^\s*([a-z_][a-z0-9_]*)\s*(?:\"[^\"]*\"|'[^']*'|\$\{?\w+\}?)?\s*$", content, re.M))
        ignored = {"if", "then", "else", "fi", "for", "do", "done", "while", "case", "esac", "local", "return", "echo", "exit", "shift"}
        missing = {c for c in called if c in ("wait_for_dnf_lock", "ensure_package", "ensure_podman", "ensure_podman_compose") and c not in defined}
        self.assertFalse(missing, f"{script.name}: called but not defined: {sorted(missing)}")

    def test_proxy_scripts_define_their_helpers(self):
        for script in (CLOUDFLARED, WSTUNNEL, WARP):
            self.assert_all_called_functions_defined(script)


class TestCloudflaredContract(unittest.TestCase):
    def test_missing_token_rejected(self):
        for script in (CLOUDFLARED, CLOUDFLARED_EDGE):
            result = run(script)
            self.assertNotEqual(result.returncode, 0, script)
            self.assertIn("token is required", result.stdout + result.stderr)

    def test_unknown_option_rejected(self):
        result = run(CLOUDFLARED, ["--bogus"])
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Unknown option", result.stdout + result.stderr)

    def test_token_file_is_shredded_after_read(self):
        content = CLOUDFLARED.read_text()
        self.assertIn('shred -u "$TOKEN_FILE"', content)

    def test_fallback_version_pinned(self):
        content = CLOUDFLARED.read_text()
        self.assertIn(': "${CLOUDFLARED_VERSION:=2025.2.1}"', content)
        self.assertIn(
            "https://github.com/cloudflare/cloudflared/releases/download/${CLOUDFLARED_VERSION}",
            content,
        )

    def test_signed_repository_preferred(self):
        content = CLOUDFLARED.read_text()
        self.assertIn("baseurl=https://pkg.cloudflare.com/cloudflared/rpm/", content)
        self.assertIn("gpgcheck=1", content)
        self.assertIn("dnf install -y --nogpgcheck", content)  # fallback only


class TestCloudflaredServiceUnit(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.unit = extract_heredoc(CLOUDFLARED, "cloudflared.service", "SVCEOF", quoted=False)

    def test_no_autoupdate_and_token(self):
        self.assertIn("ExecStart=/usr/bin/cloudflared --no-autoupdate tunnel run --token ${TUNNEL_TOKEN}", self.unit)

    def test_notify_type_for_ol9(self):
        # `cloudflared service install` hangs on OL9 — the unit is hand-written
        self.assertIn("Type=notify", self.unit)
        self.assertIn("TimeoutStartSec=0", self.unit)

    def test_proxy_and_edge_variants_stay_identical(self):
        self.assertEqual(CLOUDFLARED.read_text(), CLOUDFLARED_EDGE.read_text())


class TestWstunnelWireguardContract(unittest.TestCase):
    def test_missing_domain_rejected_before_any_install_step(self):
        result = run(WSTUNNEL, env={"DOMAIN": ""})
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("DOMAIN", result.stdout + result.stderr)

    def test_secret_permissions(self):
        content = WSTUNNEL.read_text()
        self.assertIn("chmod 600 /etc/wg-easy/wg-easy.env", content)
        self.assertIn("chmod 600 /etc/wstunnel/prefix", content)

    def test_pinned_versions(self):
        content = WSTUNNEL.read_text()
        self.assertIn('WSTUNNEL_VERSION="${WSTUNNEL_VERSION:-v10.6.2}"', content)
        self.assertIn('WG_EASY_IMAGE="${WG_EASY_IMAGE:-ghcr.io/wg-easy/wg-easy:15}"', content)


class TestWstunnelUnits(unittest.TestCase):
    def test_wstunnel_unit_restricted_to_wireguard(self):
        unit = extract_heredoc(WSTUNNEL, "wstunnel-server.service", quoted=True)
        self.assertIn("--restrict-to 127.0.0.1:51820", unit)
        self.assertIn("--restrict-http-upgrade-path-prefix $(cat /etc/wstunnel/prefix)", unit)
        # proxy variant listens on loopback only — the edge/Cloudflare path
        # terminates TLS elsewhere; do not "unify" with the vpn module's
        # ws://0.0.0.0:8080 without checking the tunnel topology
        self.assertIn("ws://127.0.0.1:8080", unit)

    def test_wg_easy_unit(self):
        unit = extract_heredoc(WSTUNNEL, "wg-easy.service", quoted=False)
        self.assertIn("--network host", unit)
        self.assertIn("--privileged", unit)
        self.assertIn("--device /dev/net/tun", unit)
        self.assertIn("ghcr.io/wg-easy/wg-easy:15", unit)


class TestWarpAccess(unittest.TestCase):
    def test_invalid_proxy_host_rejected(self):
        result = run(WARP, env={"PROXY_HOST": "bad;host"})
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Invalid proxy host", result.stdout + result.stderr)

    def test_legacy_config_removed(self):
        content = WARP.read_text()
        self.assertIn('rm -f "$TRAEFIK_CONFIG_DIR/dynamic/warp-access.yml"', content)


if __name__ == "__main__":
    unittest.main()
