#!/usr/bin/env python3
"""Validator and artifact tests for the docs provisioner script.

install-docs.sh: the input validators (repo URL, branch, node versions,
optional domain), the checksum-verified pinned Node.js tarball (no
curl|bash), the nginx hardening headers + SPA fallback, and the
auto-update cron that rebuilds only when the branch moved.

Executed in CI by the python-tests job; also runnable locally:
    python3 -m unittest discover -s tests -v
"""

import subprocess
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SCRIPTS_DIR = (
    ROOT / "infrastructure" / "terraform" / "modules" / "provisioner-docs" / "scripts"
)
INSTALLER = SCRIPTS_DIR / "install-docs.sh"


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


def run_function(function: str, args: list[str]) -> subprocess.CompletedProcess:
    code = extract_functions(INSTALLER) + f"\n{function} " + " ".join(f"'{a}'" for a in args) + "\n"
    return subprocess.run(["bash", "-c", code], capture_output=True, text=True, timeout=10)


class TestValidators(unittest.TestCase):
    def assertAccepted(self, function: str, *args: str):
        result = run_function(function, list(args))
        self.assertEqual(result.returncode, 0, f"{function}{args}: {result.stderr}")

    def assertRejected(self, function: str, *args: str):
        result = run_function(function, list(args))
        self.assertNotEqual(result.returncode, 0, f"{function}{args} must be rejected")

    def test_url(self):
        self.assertAccepted("validate_url", "https://git.example.com/repo.git", "Docs repo URL")
        self.assertAccepted("validate_url", "http://10.0.0.5:3000/org/repo", "Docs repo URL")
        self.assertRejected("validate_url", "", "Docs repo URL")
        self.assertRejected("validate_url", "ftp://example.com/x", "Docs repo URL")
        self.assertRejected("validate_url", "git@example.com:org/repo.git", "Docs repo URL")

    def test_branch(self):
        self.assertAccepted("validate_branch", "main", "Docs branch")
        self.assertAccepted("validate_branch", "feature/docs-1.2", "Docs branch")
        self.assertRejected("validate_branch", "", "Docs branch")
        self.assertRejected("validate_branch", "bad;branch", "Docs branch")

    def test_node_version(self):
        self.assertAccepted("validate_node_version", "22", "Node.js major version")
        self.assertRejected("validate_node_version", "22.14", "Node.js major version")
        self.assertRejected("validate_node_version", "abc", "Node.js major version")

    def test_semver(self):
        self.assertAccepted("validate_semver", "22.14.0", "Node.js full version")
        self.assertRejected("validate_semver", "22.14", "Node.js full version")
        self.assertRejected("validate_semver", "v22.14.0", "Node.js full version")

    def test_domain_optional(self):
        self.assertAccepted("validate_domain_optional", "", "Docs domain")
        self.assertAccepted("validate_domain_optional", "docs.example.com", "Docs domain")
        self.assertRejected("validate_domain_optional", "Bad_Domain", "Docs domain")


class TestNodeInstall(unittest.TestCase):
    def test_pinned_tarball_with_checksum_verification(self):
        content = INSTALLER.read_text()
        self.assertIn('NODE_FULL_VERSION="${NODE_FULL_VERSION:-22.14.0}"', content)
        self.assertIn('NODE_URL="https://nodejs.org/dist/v${NODE_FULL_VERSION}/${NODE_TARBALL}"', content)
        self.assertIn('SHASUMS_URL="https://nodejs.org/dist/v${NODE_FULL_VERSION}/SHASUMS256.txt"', content)
        self.assertIn('sha256sum -c -', content)
        self.assertIn("Checksum verification failed", content)
        # F-P4-002: never a mutable setup script
        self.assertNotIn("setup_16.x", content)

    def test_architecture_mapping(self):
        content = INSTALLER.read_text()
        self.assertIn('x86_64) NODE_ARCH="x64" ;;', content)
        self.assertIn('aarch64) NODE_ARCH="arm64" ;;', content)
        self.assertIn("Unsupported architecture", content)

    def test_pnpm_pinned(self):
        self.assertIn("sudo npm install -g pnpm@9", INSTALLER.read_text())


class TestDeployFlow(unittest.TestCase):
    def test_repo_update_logic(self):
        content = INSTALLER.read_text()
        self.assertIn("git reset --hard origin/${DOCS_BRANCH}", content)
        self.assertIn('git clone -b "${DOCS_BRANCH}" "${DOCS_REPO}" /opt/docs', content)
        self.assertIn("pnpm install --frozen-lockfile", content)

    def test_nginx_config_hardening(self):
        lines = INSTALLER.read_text().splitlines()
        start = next(i for i, line in enumerate(lines) if "docs.conf" in line)
        end = start + 1
        while lines[end].strip() != "NGINX":
            end += 1
        conf = "\n".join(lines[start + 1 : end])
        self.assertIn('add_header X-Frame-Options "SAMEORIGIN" always;', conf)
        self.assertIn('add_header X-Content-Type-Options "nosniff" always;', conf)
        self.assertIn('add_header Referrer-Policy "strict-origin-when-cross-origin" always;', conf)
        self.assertIn("try_files $uri $uri/ $uri.html /index.html;", conf)
        self.assertIn("expires 30d;", conf)
        self.assertIn("sudo rm -f /etc/nginx/conf.d/default.conf", INSTALLER.read_text())
        self.assertIn("sudo nginx -t", INSTALLER.read_text())


class TestAutoUpdateCron(unittest.TestCase):
    def test_cron_rebuilds_only_when_branch_moved(self):
        content = INSTALLER.read_text()
        self.assertIn("*/15 * * * * /home/deploy/update-docs.sh", content)
        self.assertIn('if [ "$LOCAL" != "$REMOTE" ]; then', content)
        self.assertIn("docs-update.log", content)

    def test_updater_is_executable_and_logged(self):
        content = INSTALLER.read_text()
        self.assertIn("chmod +x /home/deploy/update-docs.sh", content)


if __name__ == "__main__":
    unittest.main()
