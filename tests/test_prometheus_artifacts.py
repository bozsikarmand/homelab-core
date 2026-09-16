#!/usr/bin/env python3
"""Validator and artifact tests for the Prometheus stack installer.

Covers the version/username/retention/host validators and the generated
observability artifacts: the Prometheus scrape config with injected
scrape targets, the Alertmanager routing defaults, the Grafana
provisioning datasource, and the hardened podman systemd unit.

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
    / "provisioner-prometheus"
    / "scripts"
    / "install-prometheus.sh"
)


def extract_functions() -> str:
    lines = INSTALLER.read_text().splitlines()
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
    code = extract_functions() + f"\n{function} " + " ".join(f"'{a}'" for a in args) + "\n"
    return subprocess.run(["bash", "-c", code], capture_output=True, text=True, timeout=10)


def extract_tee_heredoc(path_fragment: str) -> str:
    lines = INSTALLER.read_text().splitlines()
    start = next(
        i for i, line in enumerate(lines) if "tee" in line and path_fragment in line and "EOF" in line
    )
    tag = lines[start].rsplit("<<", 1)[1].strip().strip("'")
    end = start + 1
    while end < len(lines) and lines[end].strip() != tag:
        end += 1
    return "\n".join(lines[start + 1 : end])


class TestValidators(unittest.TestCase):
    def assertAccepted(self, function: str, *args: str):
        result = run_function(function, list(args))
        self.assertEqual(result.returncode, 0, f"{function}{args}: {result.stderr}")

    def assertRejected(self, function: str, *args: str):
        result = run_function(function, list(args))
        self.assertNotEqual(result.returncode, 0, f"{function}{args} must be rejected")
        self.assertIn("ERROR", result.stderr)

    def test_version_accepts_optional_v_prefix(self):
        self.assertAccepted("validate_version", "2.53.0", "version")
        self.assertAccepted("validate_version", "v2.53.0", "version")
        self.assertAccepted("validate_version", "11.1.0", "version")
        self.assertRejected("validate_version", "latest", "version")
        self.assertRejected("validate_version", "", "version")

    def test_username_is_posix_style(self):
        self.assertAccepted("validate_username", "grafana_admin", "user")
        self.assertAccepted("validate_username", "ops-viewer", "user")
        self.assertRejected("validate_username", "Admin", "user")
        self.assertRejected("validate_username", "9lives", "user")

    def test_retention_units(self):
        for value in ("15d", "12w", "6m", "1y", "900"):
            self.assertAccepted("validate_retention", value, "retention")
        self.assertRejected("validate_retention", "forever", "retention")
        self.assertRejected("validate_retention", "15x", "retention")

    def test_host_optional(self):
        self.assertAccepted("validate_host_optional", "", "host")
        self.assertAccepted("validate_host_optional", "orchestrator.internal:9100", "host")
        self.assertRejected("validate_host_optional", "bad host;rm", "host")


class TestPrometheusConfig(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.config = extract_tee_heredoc("prometheus/config/prometheus.yml").replace(
            "${SCRAPE_CONFIGS}",
            "scrape_configs:\n  - job_name: node\n    static_configs:\n      - targets: ['localhost:9100']",
        )

    def test_global_and_alertmanager_defaults(self):
        self.assertIn("scrape_interval: 30s", self.config)
        self.assertIn("evaluation_interval: 30s", self.config)
        self.assertIn("targets: ['localhost:9093']", self.config)

    def test_scrape_configs_are_injected(self):
        self.assertIn("scrape_configs:", self.config)
        self.assertIn("job_name: node", self.config)


class TestAlertmanagerConfig(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.config = extract_tee_heredoc("alertmanager/config/alertmanager.yml")

    def test_routing_defaults(self):
        self.assertIn("group_wait: 30s", self.config)
        self.assertIn("group_interval: 5m", self.config)
        self.assertIn("repeat_interval: 4h", self.config)
        self.assertIn("receiver: 'default'", self.config)


class TestGrafanaProvisioning(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.datasource = extract_tee_heredoc("provisioning/datasources/prometheus.yml")

    def test_prometheus_is_the_default_proxy_datasource(self):
        self.assertIn("type: prometheus", self.datasource)
        self.assertIn("access: proxy", self.datasource)
        self.assertIn("url: http://localhost:9090", self.datasource)
        self.assertIn("isDefault: true", self.datasource)
        self.assertIn("editable: false", self.datasource)


class TestPrometheusServiceUnit(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.unit = (
            extract_tee_heredoc("systemd/system/prometheus.service")
            .replace("${PROMETHEUS_VERSION}", "2.53.0")
            .replace("${PROMETHEUS_RETENTION}", "15d")
        )

    def test_container_invocation(self):
        self.assertIn("ExecStart=/usr/bin/podman run --name prometheus --rm", self.unit)
        self.assertIn("--network=host", self.unit)
        self.assertIn("docker.io/prom/prometheus:2.53.0", self.unit)
        self.assertIn("--storage.tsdb.retention.time=15d", self.unit)
        self.assertIn("--web.enable-lifecycle", self.unit)

    def test_volumes_are_selinux_labelled(self):
        self.assertIn("/opt/prometheus/config:/etc/prometheus:z", self.unit)
        self.assertIn("/opt/prometheus/data:/prometheus:z", self.unit)

    def test_restart_policy(self):
        self.assertIn("Restart=always", self.unit)
        self.assertIn("RestartSec=10", self.unit)


if __name__ == "__main__":
    unittest.main()
