#!/usr/bin/env python3
"""Artifact tests for the GitLab Runner installer.

Locks the operational contracts of the generated artifacts: the podman
socket access drop-in CI jobs rely on, the runner systemd unit, and the
weekly storage-prune pair (script + oneshot service + persistent timer)
that keeps the rootless podman store from filling the disk.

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
    / "provisioner-gitlab-runner"
    / "scripts"
    / "install-runner.sh"
)


def extract_heredoc(command_fragment: str, tag: str) -> str:
    lines = INSTALLER.read_text().splitlines()
    start = next(
        i
        for i, line in enumerate(lines)
        if command_fragment in line and line.rstrip().replace("'", "").endswith(f"<<{tag}")
    )
    end = start + 1
    while end < len(lines) and lines[end].strip() != tag:
        end += 1
    return "\n".join(lines[start + 1 : end])


class TestPodmanSocketAccess(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.dropin = extract_heredoc("ci-access.conf", "EOF")

    def test_reapplies_world_access_on_every_socket_start(self):
        self.assertIn("[Socket]", self.dropin)
        self.assertIn("ExecStartPost=/bin/chmod 0666 %t/podman/podman.sock", self.dropin)


class TestRunnerServiceUnit(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.unit = extract_heredoc("gitlab-runner.service", "EOF")

    def test_runs_as_the_deploy_user_with_its_config(self):
        self.assertIn("User=deploy", self.unit)
        self.assertIn("Group=deploy", self.unit)
        self.assertIn("WorkingDirectory=/home/deploy", self.unit)
        self.assertIn(
            "ExecStart=/usr/bin/gitlab-runner run --working-directory /home/deploy "
            "--config /home/deploy/.gitlab-runner/config.toml",
            self.unit,
        )

    def test_restart_policy(self):
        self.assertIn("Restart=always", self.unit)
        self.assertIn("RestartSec=10", self.unit)


class TestStoragePruneArtifacts(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.script = extract_heredoc("runner-storage-prune.sh", "SCRIPT")
        cls.service = extract_heredoc("runner-storage-prune.service", "UNIT")
        cls.timer = extract_heredoc("runner-storage-prune.timer", "UNIT")

    def test_prune_script_runs_as_deploy_with_runtime_dir(self):
        self.assertIn('set -euo pipefail', self.script)
        self.assertIn("podman system prune -a -f", self.script)
        self.assertIn('XDG_RUNTIME_DIR="/run/user/${deploy_uid}"', self.script)
        self.assertIn("df -h /", self.script)

    def test_oneshot_service_invokes_the_script(self):
        self.assertIn("Type=oneshot", self.service)
        self.assertIn("ExecStart=/usr/local/sbin/runner-storage-prune.sh", self.service)

    def test_timer_is_weekly_and_persistent(self):
        self.assertIn("OnCalendar=Sun *-*-* 04:00:00", self.timer)
        self.assertIn("Persistent=true", self.timer)
        self.assertIn("WantedBy=timers.target", self.timer)


if __name__ == "__main__":
    unittest.main()
