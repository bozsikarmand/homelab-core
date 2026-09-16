#!/usr/bin/env python3
"""Artifact and failure-contract tests for the Redis Cluster node
provisioner script.

install-redis-cluster.sh: required inputs and decode failure modes, the
minimum-3-nodes gate (checked before any mutation), the obfuscated
defaults, the per-node redis.conf template (cluster announce, masterauth)
and the compose + systemd user unit.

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
SCRIPTS_DIR = (
    ROOT / "infrastructure" / "terraform" / "modules" / "provisioner-redis-cluster" / "scripts"
)
INSTALLER = SCRIPTS_DIR / "install-redis-cluster.sh"

VARS = {
    "SELF_IP": "10.0.0.31",
    "REDIS_PASSWORD": "cluster-pw",
    "NODE_NAME": "redis-1",
}

NODES_2 = base64.b64encode(
    b'[{"name":"redis-1","ip":"10.0.0.31"},{"name":"redis-2","ip":"10.0.0.32"}]'
).decode()
NODES_3 = base64.b64encode(
    b'[{"name":"redis-1","ip":"10.0.0.31"},{"name":"redis-2","ip":"10.0.0.32"},{"name":"redis-3","ip":"10.0.0.33"}]'
).decode()


def render(body: str) -> str:
    for name, value in VARS.items():
        body = body.replace("${" + name + "}", value)
    return body


def extract_functions(script: Path) -> str:
    lines = script.read_text().splitlines()
    blocks = []
    i = 0
    while i < len(lines):
        line = lines[i]
        if line.startswith(("wait_for_", "ensure_", "write_")) and "() {" in line:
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


def render_conf(port: str, bus_port: str, name: str) -> str:
    """Run write_redis_conf with its absolute output path redirected to a
    temp dir so the test needs no root and leaves no traces."""
    import tempfile

    funcs = extract_functions(INSTALLER)
    funcs = funcs.replace(
        'cat > "/opt/redis/config/${name}.conf"', 'cat > "${name}.conf"'
    ).replace('chown deploy:deploy "/opt/redis/config/${name}.conf"', ":")
    with tempfile.TemporaryDirectory() as tmp:
        code = (
            f"cd {tmp}\n"
            + funcs
            + f'\nexport REDIS_PASSWORD="{VARS["REDIS_PASSWORD"]}" SELF_IP="{VARS["SELF_IP"]}"\n'
            + f"write_redis_conf '{port}' '{bus_port}' '{name}'\n"
        )
        result = subprocess.run(["bash", "-c", code], capture_output=True, text=True, timeout=10)
        if result.returncode != 0:
            raise RuntimeError(f"write_redis_conf failed: {result.stderr}")
        return (Path(tmp) / f"{name}.conf").read_text()


class TestRequiredInputs(unittest.TestCase):
    def test_missing_inputs_rejected(self):
        result = run_installer({"REDIS_PASSWORD_B64": "", "CLUSTER_NODES": ""})
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("required", result.stderr)

    def test_undecodable_password_rejected(self):
        result = run_installer(
            {"REDIS_PASSWORD_B64": "!!!not-base64!!!", "CLUSTER_NODES": NODES_3}
        )
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Failed to decode REDIS_PASSWORD", result.stderr)

    def test_undecodable_nodes_rejected(self):
        import base64 as b64

        result = run_installer(
            {
                "REDIS_PASSWORD_B64": b64.b64encode(b"pw").decode(),
                "CLUSTER_NODES": "!!!not-base64!!!",
            }
        )
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Failed to decode CLUSTER_NODES", result.stderr)


class TestMinimumNodeGate(unittest.TestCase):
    def test_two_node_cluster_rejected_before_any_mutation(self):
        import base64 as b64

        result = run_installer(
            {
                "REDIS_PASSWORD_B64": b64.b64encode(b"pw").decode(),
                "CLUSTER_NODES": NODES_2,
            }
        )
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("at least 3 nodes", result.stderr)


class TestObfuscatedDefaults(unittest.TestCase):
    def decoded_default(self, var: str) -> str:
        content = INSTALLER.read_text()
        match = re.search(
            var + r"=\"\$\{" + var + r":-\$\(printf '%s' '([A-Za-z0-9+/=]+)'", content
        )
        self.assertIsNotNone(match, f"{var} default must stay base64-obfuscated")
        return base64.b64decode(match.group(1)).decode()

    def test_defaults(self):
        self.assertEqual(self.decoded_default("NODE_NAME"), "redis-1")
        self.assertEqual(self.decoded_default("NODE_INDEX"), "0")
        self.assertEqual(self.decoded_default("SELF_IP"), "127.0.0.1")
        self.assertEqual(self.decoded_default("MASTER_PORT"), "6379")
        self.assertEqual(self.decoded_default("REPLICA_PORT"), "6380")
        self.assertEqual(self.decoded_default("BUS_OFFSET"), "10000")


class TestNodeConfigTemplate(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.conf = render_conf("6379", "16379", "master")

    def test_cluster_settings(self):
        self.assertIn("cluster-enabled yes", self.conf)
        self.assertIn("cluster-announce-ip 10.0.0.31", self.conf)
        self.assertIn("cluster-announce-port 6379", self.conf)
        self.assertIn("cluster-announce-bus-port 16379", self.conf)

    def test_auth_and_policy(self):
        self.assertIn("requirepass cluster-pw", self.conf)
        self.assertIn("masterauth cluster-pw", self.conf)
        self.assertIn("maxmemory-policy allkeys-lru", self.conf)
        self.assertIn("protected-mode no", self.conf)


class TestComposeAndUnit(unittest.TestCase):
    def test_compose(self):
        content = INSTALLER.read_text()
        self.assertIn("docker.io/library/redis:7-alpine", content)
        self.assertIn("/opt/redis/config/master.conf:/usr/local/etc/redis/redis.conf:ro,Z", content)
        self.assertIn("${MASTER_BUS_PORT}:${MASTER_BUS_PORT}", content)

    def test_systemd_user_unit(self):
        content = INSTALLER.read_text()
        self.assertIn("Type=oneshot", content)
        self.assertIn("RemainAfterExit=yes", content)
        self.assertIn("WantedBy=default.target", content)
        self.assertIn('systemctl --user enable "redis-${NODE_NAME}-compose.service"', content)


if __name__ == "__main__":
    unittest.main()
