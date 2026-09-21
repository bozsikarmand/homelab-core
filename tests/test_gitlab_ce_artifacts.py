#!/usr/bin/env python3
"""Validator and artifact tests for the GitLab CE installer.

Covers the input validators (domain/email/port/bool/username/retention/
restic/decode_b64) and the generated podman-compose artifact: the
privileged+no-new-privileges container pairing Omnibus requires, the
pinned image reference, hostname wiring and secret sourcing.

Executed in CI by the python-tests job; also runnable locally:
    python3 -m unittest discover -s tests -v
"""

import subprocess
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
INSTALLER = (
    ROOT
    / "infrastructure"
    / "terraform"
    / "modules"
    / "provisioner-gitlab-ce"
    / "scripts"
    / "install-gitlab-ce.sh"
)


def extract_functions() -> str:
    lines = INSTALLER.read_text().splitlines()
    blocks = []
    i = 0
    prefixes = ("validate_", "decode_b64")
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
    code = extract_functions() + f"\n{function} " + " ".join(f"'{a}'" for a in args) + "\n"
    return subprocess.run(["bash", "-c", code], capture_output=True, text=True, timeout=10)


class TestValidators(unittest.TestCase):
    def assertAccepted(self, function: str, *args: str):
        result = run_function(function, list(args))
        self.assertEqual(result.returncode, 0, f"{function}{args}: {result.stderr}")

    def assertRejected(self, function: str, *args: str):
        result = run_function(function, list(args))
        self.assertNotEqual(result.returncode, 0, f"{function}{args} must be rejected")
        self.assertIn("ERROR", result.stderr)

    def test_domain(self):
        self.assertAccepted("validate_domain", "gitlab.example.com", "domain")
        self.assertRejected("validate_domain", "", "domain")
        self.assertRejected("validate_domain", "Bad_Domain", "domain")

    def test_email(self):
        self.assertAccepted("validate_email", "admin@example.com", "email")
        self.assertRejected("validate_email", "not-an-email", "email")
        self.assertRejected("validate_email", "a@b", "email")

    def test_port(self):
        self.assertAccepted("validate_port", "443", "port")
        self.assertAccepted("validate_port", "1", "port")
        self.assertRejected("validate_port", "0", "port")
        self.assertRejected("validate_port", "65536", "port")
        self.assertRejected("validate_port", "https", "port")

    def test_optional_variants(self):
        self.assertAccepted("validate_url_optional", "", "url")
        self.assertAccepted("validate_url_optional", "https://x.example", "url")
        self.assertRejected("validate_url_optional", "ftp://x", "url")
        self.assertAccepted("validate_username_optional", "", "user")
        self.assertAccepted("validate_username_optional", "deploy.bot-ci", "user")
        self.assertRejected("validate_username_optional", "bad;user", "user")
        self.assertAccepted("validate_restic_repo_optional", "", "repo")
        self.assertAccepted("validate_restic_repo_optional", "s3:https://minio/backups", "repo")
        self.assertRejected("validate_restic_repo_optional", "repo with spaces", "repo")

    def test_retention_and_bool(self):
        self.assertAccepted("validate_retention", "7", "retention")
        self.assertRejected("validate_retention", "seven", "retention")
        self.assertAccepted("validate_bool", "true", "flag")
        self.assertRejected("validate_bool", "yes", "flag")

    def test_decode_b64(self):
        import base64

        encoded = base64.b64encode(b"s3cr3t").decode()
        result = run_function("decode_b64", [encoded, "secret"])
        self.assertEqual(result.returncode, 0)
        self.assertEqual(result.stdout.strip(), "s3cr3t")

        self.assertEqual(run_function("decode_b64", ["", "secret"]).stdout.strip(), "")
        bad = run_function("decode_b64", ["!!!not-base64!!!", "secret"])
        self.assertNotEqual(bad.returncode, 0)
        self.assertIn("Failed to decode", bad.stderr)


class TestComposeArtifact(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        lines = INSTALLER.read_text().splitlines()
        start = next(
            i for i, line in enumerate(lines) if "cat >/opt/gitlab-ce/podman-compose.yml" in line
        )
        end = start
        while lines[end].strip() != "EOF":
            end += 1
        body = "\n".join(lines[start + 1 : end])
        cls.compose = (
            body.replace("${VERSION}", "17.4.0")
            .replace("${DOMAIN}", "gitlab.example.com")
            .replace("${ADMIN_PASSWORD}", "s3cr3t")
        )

    def test_os_release_source_preserves_the_gitlab_version(self):
        # sourcing /etc/os-release must not clobber VERSION with the OS
        # version (VERSION="9.8" on OL9.8 → gitlab/gitlab-ce:9.8)
        content = INSTALLER.read_text()
        self.assertIn('_SAVED_GITLAB_VERSION="$VERSION"', content)
        self.assertIn('VERSION="$_SAVED_GITLAB_VERSION"', content)

    def test_image_is_pinned_and_named(self):
        self.assertIn("image: gitlab/gitlab-ce:17.4.0", self.compose)
        self.assertIn("container_name: gitlab-ce", self.compose)

    def test_privileged_with_no_new_privileges(self):
        # Omnibus needs privileged; no-new-privileges caps setuid escalation
        self.assertIn("privileged: true", self.compose)
        self.assertIn("no-new-privileges:true", self.compose)

    def test_hostname_and_root_password(self):
        self.assertIn("hostname: gitlab.example.com", self.compose)
        self.assertIn("GITLAB_ROOT_PASSWORD: s3cr3t", self.compose)


if __name__ == "__main__":
    unittest.main()
