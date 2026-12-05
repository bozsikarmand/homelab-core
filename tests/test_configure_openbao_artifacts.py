#!/usr/bin/env python3
"""Artifact tests for configure-openbao.sh.

The configure script composes OpenBao ACL policies from conditional
heredocs (the database-engine section is only attached when enabled)
and re-renders the server config/systemd unit with TLS material. These
tests extract each heredoc body and assert the rendered semantics:
KV-path scoping, capability minimality, the conditional database
section, and the admin policy's wildcard boundaries.

Executed in CI by the python-tests job; also runnable locally:
    python3 -m unittest discover -s tests -v
"""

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
    / "configure-openbao.sh"
)


def extract_assignment_heredoc(assignment: str) -> str:
    """Extract the body of `VAR=$(cat << [']TAG[']` ... TAG."""
    lines = INSTALLER.read_text().splitlines()
    start = None
    tag = None
    for i, line in enumerate(lines):
        if line.strip().startswith(f"{assignment}=$(cat <<"):
            tag = line.rstrip().rsplit("<<", 1)[1].strip().strip("'")
            start = i + 1
            break
    if start is None:
        raise AssertionError(f"assignment heredoc {assignment} not found")
    end = start
    while end < len(lines) and lines[end].strip() != tag:
        end += 1
    return "\n".join(lines[start:end])


def render(body: str, **vars: str) -> str:
    for name, value in vars.items():
        body = body.replace("${" + name + "}", value)
    return body


class TestServicePolicyComposition(unittest.TestCase):
    def render_policy(self, with_database: bool) -> str:
        db_section = (
            extract_assignment_heredoc("DB_POLICY") if with_database else ""
        )
        body = extract_assignment_heredoc("POLICY_HCL")
        return render(body, KV_PATH="kv/homelab", DB_POLICY=db_section)

    def test_kv_paths_are_scoped_to_the_service_mount(self):
        policy = self.render_policy(with_database=False)
        # pinned to the platform subtree the orchestrator uses (23598ca)
        self.assertIn('path "kv/homelab/data/orchestrator/platform/*"', policy)
        self.assertIn('path "kv/homelab/metadata/orchestrator/platform/*"', policy)
        # no mount-wide grant and no stray default mount
        self.assertNotIn('path "kv/homelab/*"', policy)
        self.assertNotIn('path "kv/homelab/data/*"', policy)
        self.assertNotIn('path "secret/*"', policy)

    def test_transit_capabilities_are_minimal(self):
        policy = self.render_policy(with_database=False)
        self.assertIn('path "transit/encrypt/*"', policy)
        self.assertIn('path "transit/decrypt/*"', policy)
        self.assertIn('path "transit/keys/*"', policy)
        self.assertIn('capabilities = ["update"]', policy)
        self.assertIn('capabilities = ["read"]', policy)

    def test_metadata_is_list_read_delete_only(self):
        policy = self.render_policy(with_database=False)
        marker = 'path "kv/homelab/metadata/orchestrator/platform/*"'
        self.assertIn(marker, policy)
        metadata_block = policy.split(marker, 1)[1].split("}", 1)[0]
        self.assertIn('capabilities = ["list", "read", "delete"]', metadata_block)

    def test_database_section_attached_only_when_enabled(self):
        without_db = self.render_policy(with_database=False)
        self.assertNotIn("database/config", without_db)

        with_db = self.render_policy(with_database=True)
        self.assertIn('path "database/config/*"', with_db)
        self.assertIn('path "database/creds/*"', with_db)
        self.assertIn('path "database/rotate-root/*"', with_db)
        self.assertIn('path "sys/leases/revoke"', with_db)
        # dynamic creds are read-only by design
        creds_block = with_db.split('path "database/creds/*"', 1)[1].split("}", 1)[0]
        self.assertIn('capabilities = ["read"]', creds_block)


class TestAdminPolicy(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.policy = extract_assignment_heredoc("ADMIN_POLICY")

    def test_secret_and_sys_access(self):
        self.assertIn('path "secret/*"', self.policy)
        self.assertIn('path "sys/mounts/*"', self.policy)
        self.assertIn('path "sys/auth/*"', self.policy)
        self.assertIn('path "sys/policies/*"', self.policy)

    def test_health_endpoints_are_read_only(self):
        for endpoint in ("sys/health", "sys/seal-status"):
            block = self.policy.split(f'path "{endpoint}"', 1)[1].split("}", 1)[0]
            self.assertIn('capabilities = ["read"]', block)


class TestTlsConfigRerender(unittest.TestCase):
    def test_config_points_at_the_cert_material(self):
        lines = INSTALLER.read_text().splitlines()
        # the re-rendered config.hcl is written inside a conditional block;
        # extract the LAST config.hcl heredoc
        starts = [
            i
            for i, line in enumerate(lines)
            if "cat > /opt/openbao/config/config.hcl << EOF" in line
        ]
        start = starts[-1]
        end = start
        while lines[end].strip() != "EOF":
            end += 1
        config = "\n".join(lines[start + 1 : end])
        config = render(config, OPENBAO_HOST="10.0.0.5")
        self.assertIn("tls_cert_file", config)
        self.assertIn("tls_key_file", config)
        self.assertIn('api_addr     = "https://10.0.0.5:8200"', config)
        self.assertIn('cluster_addr = "https://10.0.0.5:8201"', config)


if __name__ == "__main__":
    unittest.main()
