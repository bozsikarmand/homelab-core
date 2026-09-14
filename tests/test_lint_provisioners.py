#!/usr/bin/env python3
"""Unit tests for the lint-provisioners static analysis rules.

Runs against synthetic fixtures only — never mutates the real modules.
Executed in CI by the python-tests job; also runnable locally:
    python3 -m unittest discover -s tests -v
"""

import importlib.util
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
spec = importlib.util.spec_from_file_location(
    "lint_provisioners", ROOT / "scripts" / "lint-provisioners.py"
)
lint = importlib.util.module_from_spec(spec)
sys.modules["lint_provisioners"] = lint
spec.loader.exec_module(lint)


class TestIsSensitiveVar(unittest.TestCase):
    def test_flags_sensitive_names(self):
        for name in ("password", "DB_PASSWORD", "api_token", "ssh_private_key",
                     "role_id", "CLIENT_SECRET", "accessKey"):
            self.assertTrue(lint.is_sensitive_var(name), name)

    def test_allows_benign_names(self):
        for name in ("hostname", "domain", "ip_address", "port_range_start",
                     "runner_description", "cloud_image_datastore"):
            self.assertFalse(lint.is_sensitive_var(name), name)


class TestExtractBracketBlock(unittest.TestCase):
    def test_extracts_balanced_block(self):
        text = 'inline = ["a", "b"]'
        idx = text.index("[")
        self.assertEqual(lint.extract_bracket_block(text, idx, "[", "]"), '"a", "b"')

    def test_handles_nested_brackets(self):
        text = 'x = [ ["a"], "b" ]'
        idx = text.index("[")
        self.assertEqual(lint.extract_bracket_block(text, idx, "[", "]"), ' ["a"], "b" ')

    def test_rejects_mismatched_open_char(self):
        with self.assertRaises(ValueError):
            lint.extract_bracket_block('"a"', 0, "[", "]")

    def test_unbalanced_returns_remainder(self):
        # The scanner consumes toward the close char and excludes it; with no
        # close char the final character is still dropped (scanner quirk).
        self.assertEqual(lint.extract_bracket_block("[unclosed", 0, "[", "]"), "unclose")


class TestFindRemoteExecBlocks(unittest.TestCase):
    def test_finds_inline_blocks(self):
        text = '''
resource "null_resource" "x" {
  provisioner "remote-exec" {
    inline = [
      "echo hello",
      "echo world",
    ]
  }
}
'''
        blocks = list(lint.find_remote_exec_blocks(text))
        self.assertEqual(len(blocks), 1)
        self.assertIn("echo hello", blocks[0])
        self.assertIn("echo world", blocks[0])

    def test_returns_nothing_without_remote_exec(self):
        text = 'resource "null_resource" "x" {\n  provisioner "local-exec" {\n  }\n}\n'
        self.assertEqual(list(lint.find_remote_exec_blocks(text)), [])


class TestCheckInstallScript(unittest.TestCase):
    def _make_module(self, script_content):
        tmp = tempfile.TemporaryDirectory()
        scripts = Path(tmp.name) / "scripts"
        scripts.mkdir()
        (scripts / "install-x.sh").write_text(script_content)
        return tmp, Path(tmp.name)

    def test_passes_script_with_strict_mode(self):
        tmp, mod = self._make_module("#!/bin/bash\nset -euo pipefail\necho ok\n")
        try:
            self.assertEqual(lint.check_install_script(mod), {})
        finally:
            tmp.cleanup()

    def test_flags_missing_strict_mode(self):
        tmp, mod = self._make_module("#!/bin/bash\necho ok\n")
        try:
            result = lint.check_install_script(mod)
            self.assertIn("install-x.sh", result)
            self.assertIn("missing 'set -euo pipefail'", result["install-x.sh"])
        finally:
            tmp.cleanup()

    def test_flags_podman_compose_without_rootless_setup(self):
        tmp, mod = self._make_module(
            "#!/bin/bash\nset -euo pipefail\npodman-compose up -d\n"
        )
        try:
            result = lint.check_install_script(mod)
            issues = result.get("install-x.sh", [])
            self.assertTrue(any("XDG_RUNTIME_DIR" in i for i in issues), issues)
            self.assertTrue(any("linger" in i for i in issues), issues)
            self.assertTrue(any("ensure_podman_compose" in i for i in issues), issues)
        finally:
            tmp.cleanup()

    def test_allows_podman_compose_with_rootless_setup(self):
        tmp, mod = self._make_module(
            "#!/bin/bash\nset -euo pipefail\n"
            "loginctl enable-linger deploy\n"
            "ensure_podman_compose() { :; }\n"
            "XDG_RUNTIME_DIR=/run/user/1000 podman-compose -f x.yml up -d\n"
        )
        try:
            self.assertEqual(lint.check_install_script(mod), {})
        finally:
            tmp.cleanup()


if __name__ == "__main__":
    unittest.main()
