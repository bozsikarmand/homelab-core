#!/usr/bin/env python3
"""Validator tests for the proxmox-vm wait-for-ssh helper.

wait-for-ssh.sh: required environment contract, input validation (VM IP,
SSH user, jump host, bastion user) and the non-interactive SSH options
(BatchMode, no host-key prompting) — user-controlled values must never be
interpolated into shell command strings.

Executed in CI by the python-tests job; also runnable locally:
    python3 -m unittest discover -s tests -v
"""

import os
import subprocess
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SCRIPT = (
    ROOT / "infrastructure" / "terraform" / "modules" / "proxmox-vm" / "scripts" / "wait-for-ssh.sh"
)

BASE_ENV = {
    "SSH_USER": "deploy",
    "VM_IP": "10.0.0.15",
    "SSH_PRIVATE_KEY_PATH": "/tmp/key",
    "SSH_JUMP_HOST": "",
    "SSH_BASTION_USER": "root",
    "SSH_BASTION_KEY_PATH": "/tmp/key",
}


def run_script(overrides: dict[str, str]) -> subprocess.CompletedProcess:
    env = {k: v for k, v in os.environ.items() if k != "ENV_FILE"}
    env.update(BASE_ENV)
    env.update(overrides)
    return subprocess.run(
        ["bash", str(SCRIPT)],
        capture_output=True,
        text=True,
        timeout=10,
        env=env,
    )


class TestRequiredEnv(unittest.TestCase):
    def run_without(self, var: str) -> subprocess.CompletedProcess:
        env = {k: v for k, v in os.environ.items() if k != "ENV_FILE"}
        env.update({k: v for k, v in BASE_ENV.items() if k != var})
        return subprocess.run(
            ["bash", str(SCRIPT)], capture_output=True, text=True, timeout=10, env=env
        )

    def test_missing_vars_abort_before_any_connection_attempt(self):
        for var in ("SSH_USER", "VM_IP", "SSH_PRIVATE_KEY_PATH"):
            result = self.run_without(var)
            self.assertNotEqual(result.returncode, 0, var)
            self.assertIn(var, result.stderr)


class TestInputValidation(unittest.TestCase):
    def test_invalid_vm_ip_rejected(self):
        # semantic IPv4 validation: octet overflow and leading zeros are
        # rejected too, so ssh never burns ~10 minutes in its retry loop
        for bad in ("999.1.1.1", "256.1.1.1", "01.2.3.4", "10.0.0", "10.0.0.1;id", "example.com"):
            result = run_script({"VM_IP": bad})
            self.assertNotEqual(result.returncode, 0, bad)
            self.assertIn("Invalid VM_IP", result.stderr)

    def test_invalid_ssh_user_rejected(self):
        for bad in ("root;id", "-bad", "UPPER"):
            result = run_script({"SSH_USER": bad})
            self.assertNotEqual(result.returncode, 0, bad)
            self.assertIn("Invalid SSH_USER", result.stderr)

    def test_invalid_jump_host_rejected(self):
        result = run_script({"SSH_JUMP_HOST": "host;id"})
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Invalid SSH_JUMP_HOST", result.stderr)

    def test_empty_jump_host_accepted(self):
        # validation only runs when a jump host is set — reaching the ssh
        # attempt loop proves the inputs passed; 127.0.0.1 refuses instantly
        # so the first 'Attempt' line lands before the timeout kills the loop
        try:
            result = subprocess.run(
                ["bash", str(SCRIPT)],
                capture_output=True,
                text=True,
                timeout=5,
                env={**os.environ, **BASE_ENV, "SSH_JUMP_HOST": "", "VM_IP": "127.0.0.1"},
            )
            self.fail("expected the ssh retry loop to outlive the timeout")
        except subprocess.TimeoutExpired as e:
            stdout = e.stdout or ""
            stderr = e.stderr or ""
            if isinstance(stdout, bytes):
                stdout, stderr = stdout.decode(), (stderr or b"").decode()
            self.assertNotIn("Invalid", stderr)
            self.assertIn("Attempt", stdout + stderr)

    def test_invalid_bastion_user_rejected(self):
        result = run_script({"SSH_JUMP_HOST": "bastion.example.com", "SSH_BASTION_USER": "bad;user"})
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Invalid SSH_BASTION_USER", result.stderr)


class TestSshOptions(unittest.TestCase):
    def setUp(self):
        self.content = SCRIPT.read_text()

    def test_non_interactive_and_no_host_key_prompting(self):
        for opt in (
            "-o StrictHostKeyChecking=accept-new",
            "-o UserKnownHostsFile=/dev/null",
            "-o ConnectTimeout=10",
            "-o BatchMode=yes",
            "-o IdentitiesOnly=yes",
        ):
            self.assertIn(opt, self.content)

    def test_values_passed_as_argv_not_interpolated(self):
        self.assertIn('ssh "${SSH_OPTS[@]}" "$SSH_USER@$VM_IP"', self.content)

    def test_proxy_command_uses_validated_parts(self):
        self.assertIn(
            "ProxyCommand=ssh -o StrictHostKeyChecking=accept-new "
            "-o UserKnownHostsFile=/dev/null -o IdentitiesOnly=yes "
            "-i $SSH_BASTION_KEY_PATH -W %h:%p $SSH_BASTION_USER@$SSH_JUMP_HOST",
            self.content,
        )


if __name__ == "__main__":
    unittest.main()
