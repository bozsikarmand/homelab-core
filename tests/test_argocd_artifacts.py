#!/usr/bin/env python3
"""Artifact and failure-contract tests for the ArgoCD provisioner script.

install-argocd.sh: the admin-password contract (missing/undecodable exits
first), the pinned k3s/ArgoCD versions, the RHCK-kernel fallback for the
missing UEK iptables matches, the kernel-module persistence, the NodePort
exposure and the bcrypt admin-password patch for ArgoCD v3.

Executed in CI by the python-tests job; also runnable locally:
    python3 -m unittest discover -s tests -v
"""

import os
import subprocess
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SCRIPTS_DIR = (
    ROOT / "infrastructure" / "terraform" / "modules" / "provisioner-argocd" / "scripts"
)
INSTALLER = SCRIPTS_DIR / "install-argocd.sh"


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


class TestPasswordContract(unittest.TestCase):
    def test_missing_password_rejected(self):
        result = run_installer({"ARGOCD_ADMIN_PASSWORD_B64": ""})
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("required", result.stderr)

    def test_undecodable_password_rejected_before_any_mutation(self):
        result = run_installer({"ARGOCD_ADMIN_PASSWORD_B64": "!!!not-base64!!!"})
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Failed to decode ARGOCD_ADMIN_PASSWORD", result.stderr)


class TestPinnedVersions(unittest.TestCase):
    def test_k3s_version_pinned_and_traefik_disabled(self):
        content = INSTALLER.read_text()
        self.assertIn('K3S_VERSION="v1.36.3+k3s1"', content)
        self.assertIn("server --disable traefik --disable-network-policy", content)

    def test_k3s_binary_is_checksum_verified_not_piped_to_shell(self):
        # F-P4-002: the release binary is verified against the published
        # sha256 list; the old `curl get.k3s.io | sh` installer is gone
        content = INSTALLER.read_text()
        self.assertIn("releases/download/${K3S_VERSION}/k3s", content)
        self.assertIn("releases/download/${K3S_VERSION}/sha256sum-amd64.txt", content)
        self.assertIn("sha256sum -c -", content)
        code = [l for l in content.splitlines() if not l.lstrip().startswith("#")]
        self.assertFalse(any("get.k3s.io" in l for l in code))

    def test_k3s_readiness_loop_is_the_gate(self):
        # the unit restarts on a first-start hiccup (Restart=always); the
        # kubectl readiness loop decides whether provisioning continues
        content = INSTALLER.read_text()
        self.assertIn("Restart=always", content)
        self.assertIn("kubectl get nodes", content)
        self.assertIn("ERROR: k3s did not become ready", content)

    def test_argocd_version_pinned_with_server_side_apply(self):
        content = INSTALLER.read_text()
        self.assertIn('ARGOCD_VERSION="v3.5.1"', content)
        self.assertIn(
            "https://raw.githubusercontent.com/argoproj/argo-cd/${ARGOCD_VERSION}/manifests/install.yaml",
            content,
        )
        self.assertIn("kubectl apply --server-side --force-conflicts", content)


class TestKernelModuleHandling(unittest.TestCase):
    def test_required_modules_loaded_and_persisted(self):
        content = INSTALLER.read_text()
        for mod in ("br_netfilter", "overlay", "ip_vs", "nf_conntrack", "xt_multiport"):
            self.assertIn(f"sudo modprobe \"${{mod}}\"", content)
            self.assertIn(f"\n{mod}\n", content)  # also in /etc/modules-load.d/k3s.conf

    def test_rhck_fallback_reboots_once_when_multiport_missing(self):
        content = INSTALLER.read_text()
        self.assertIn("if ! sudo modprobe xt_multiport 2>/dev/null; then", content)
        self.assertIn("sudo grubby --set-default", content)
        self.assertIn("Rebooting to activate RHCK kernel. Re-run terraform apply", content)


class TestExposureAndPassword(unittest.TestCase):
    def test_nodeport_patch(self):
        content = INSTALLER.read_text()
        self.assertIn('"nodePort": 30080', content)
        self.assertIn('"nodePort": 30443', content)

    def test_admin_password_is_bcrypt_hashed_into_argocd_secret(self):
        content = INSTALLER.read_text()
        self.assertIn("import bcrypt", content)
        self.assertIn('admin.password\\":\\"${ADMIN_PASSWORD_BCRYPT}', content)
        self.assertIn("admin.passwordMtime", content)

    def test_insecure_mode_and_rollout_wait(self):
        content = INSTALLER.read_text()
        self.assertIn('"server.insecure": "true"', content)
        self.assertIn("kubectl rollout status deployment argocd-server", content)


class TestReadiness(unittest.TestCase):
    def test_waits_for_k3s_and_argocd_pods(self):
        content = INSTALLER.read_text()
        self.assertIn("ERROR: k3s did not become ready", content)
        self.assertIn("ERROR: ArgoCD did not become ready", content)
        self.assertIn("grep -vE '^([0-9]+)/\\1$'", content)


if __name__ == "__main__":
    unittest.main()
