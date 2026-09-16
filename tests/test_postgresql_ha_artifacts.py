#!/usr/bin/env python3
"""Artifact tests for the PostgreSQL HA installer (etcd + Patroni + HAProxy).

Asserts the generated Patroni DCS configuration (failover tuning, WAL
parameters, SCRAM-only pg_hba), the etcd single/multi-node config
variants, the HAProxy read/write split with the pooled-connection
timeouts, and the secret-file permissions the installer sets.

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
    / "provisioner-postgresql-ha"
    / "scripts"
    / "install-postgresql-ha.sh"
)

VARS = {
    "SCOPE": "homelab",
    "NODE_NAME": "pg1",
    "SELF_IP": "10.0.0.11",
    "ETCD_ENDPOINTS": "10.0.0.11:2379,10.0.0.12:2379",
    "LISTEN_ADDRESS": "0.0.0.0",
    "POSTGRES_DATA_DIR": "/var/lib/pgsql/data",
    "SUPERUSER_USERNAME": "postgres",
    "SUPERUSER_PASSWORD": "superpw",
    "REPL_USERNAME": "replicator",
    "REPL_PASSWORD": "replpw",
    # computed by the installer from ETCD_ENDPOINTS: postgresql-ha-<n>=http://<ip>:2380
    "INITIAL_CLUSTER": (
        "postgresql-ha-1=http://10.0.0.11:2380,postgresql-ha-2=http://10.0.0.12:2380"
    ),
}


def extract_tee_heredoc(path_fragment: str, occurrence: int = 0) -> str:
    lines = INSTALLER.read_text().splitlines()
    starts = [
        i
        for i, line in enumerate(lines)
        if "tee" in line and path_fragment in line and "EOF" in line
    ]
    start = starts[occurrence]
    end = start + 1
    while end < len(lines) and lines[end].strip() != "EOF":
        end += 1
    return "\n".join(lines[start + 1 : end])


def render(body: str) -> str:
    for name, value in VARS.items():
        body = body.replace("${" + name + "}", value)
    return body


class TestPatroniConfig(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.config = render(extract_tee_heredoc("/etc/patroni/patroni.yml"))

    def test_identity_and_rest_api(self):
        self.assertIn("scope: homelab", self.config)
        self.assertIn("name: pg1", self.config)
        self.assertIn("listen: 0.0.0.0:7000", self.config)
        self.assertIn("connect_address: 10.0.0.11:7000", self.config)

    def test_etcd3_endpoints(self):
        self.assertIn("etcd3:", self.config)
        self.assertIn("hosts: 10.0.0.11:2379,10.0.0.12:2379", self.config)

    def test_failover_tuning(self):
        self.assertIn("ttl: 30", self.config)
        self.assertIn("loop_wait: 10", self.config)
        self.assertIn("retry_timeout: 10", self.config)
        self.assertIn("use_pg_rewind: true", self.config)
        self.assertIn("use_slots: true", self.config)
        self.assertIn("wal_level: replica", self.config)
        self.assertIn('archive_mode: "on"', self.config)

    def test_pg_hba_is_scram_only(self):
        hba_lines = [
            line for line in self.config.splitlines() if "host " in line
        ]
        self.assertGreaterEqual(len(hba_lines), 4, hba_lines)
        for line in hba_lines:
            self.assertIn("scram-sha-256", line, line)
            self.assertNotIn("md5", line, line)
            self.assertNotIn("trust", line, line)

    def test_initdb_checksums_and_users(self):
        self.assertIn("- data-checksums", self.config)
        self.assertIn("- encoding: UTF8", self.config)
        self.assertIn("password: superpw", self.config)
        self.assertIn("password: replpw", self.config)
        self.assertIn("- superuser", self.config)
        self.assertIn("- replication", self.config)

    def test_patroni_yaml_has_no_unrendered_placeholders(self):
        self.assertIsNone(
            re.search(r"\$\{[A-Z_]+\}", self.config),
            "unrendered placeholder left in patroni.yml",
        )


class TestEtcdConfigVariants(unittest.TestCase):
    def test_single_node_bootstrap(self):
        single = render(extract_tee_heredoc("etcd.conf.yml", occurrence=0))
        self.assertIn("name: pg1", single)
        self.assertIn("initial-cluster-state: new", single)
        self.assertIn("initial-cluster-token: homelab", single)
        self.assertIn("initial-cluster: pg1=http://10.0.0.11:2380", single)

    def test_multi_node_lists_all_peers(self):
        multi = render(extract_tee_heredoc("etcd.conf.yml", occurrence=1))
        self.assertIn("initial-cluster:", multi)
        # both endpoints appear in the peer string
        self.assertIn("10.0.0.11:2380", multi)
        self.assertIn("10.0.0.12:2380", multi)


class TestHaproxyConfig(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.config = render(extract_tee_heredoc("haproxy.cfg"))

    def test_write_read_split(self):
        self.assertIn("frontend postgres_write", self.config)
        self.assertIn("bind *:5433", self.config)
        self.assertIn("default_backend postgres_primary", self.config)
        self.assertIn("frontend postgres_read", self.config)
        self.assertIn("bind *:5434", self.config)

    def test_pooled_connection_timeouts(self):
        # the 1m default silently killed pooled app connections
        self.assertIn("timeout client          30m", self.config)
        self.assertIn("timeout server          30m", self.config)


class TestSecretPermissions(unittest.TestCase):
    def test_patroni_config_is_owner_read_only(self):
        content = INSTALLER.read_text()
        self.assertRegex(
            content,
            r"chmod 600 /etc/patroni/patroni\.yml",
        )
        self.assertIn("chown postgres:postgres /etc/patroni/patroni.yml", content)


if __name__ == "__main__":
    unittest.main()
