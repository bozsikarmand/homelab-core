#!/usr/bin/env python3
"""Repo-wide convention tests for homelab-core modules and scripts.

Static, fixture-free checks that run against the real tree (read-only):
  * every shell script parses (bash -n) and is shellcheck-error-clean
  * known provisioning pitfalls from CLAUDE.md stay banned (wget on OL9,
    interactive `cloudflared service install`)
  * cloud-init modules expose the user_data output the orchestrator bakes
  * provisioner script files and main.tf references stay in sync
  * no plaintext secret defaults in variables.tf

Executed in CI by the python-tests job; also runnable locally:
    python3 -m unittest discover -s tests -v
"""

import importlib.util
import re
import shutil
import subprocess
import sys
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
MODULES_DIR = ROOT / "infrastructure" / "terraform" / "modules"

# Reuse the sensitive-name logic from the provisioner linter.
spec = importlib.util.spec_from_file_location(
    "lint_provisioners", ROOT / "scripts" / "lint-provisioners.py"
)
lint = importlib.util.module_from_spec(spec)
sys.modules["lint_provisioners"] = lint
spec.loader.exec_module(lint)

# Scripts invoked from OUTSIDE this repo (documented cross-repo contracts).
# provisioner-gitlab-ce/scripts/create-runner-token.sh is executed by the
# orchestrator's packages/services/gitlab-ce/service.yaml post-deploy hook.
EXTERNAL_SCRIPT_REFS = {
    "provisioner-gitlab-ce/scripts/create-runner-token.sh": (
        "orchestrator packages/services/gitlab-ce/service.yaml post-deploy ssh step"
    ),
    "provisioner-openbao/scripts/harden-openbao.sh": (
        "manual operator hardening tool (audit/P6); invoked ad hoc over SSH"
    ),
    "provisioner-fde-finalize/scripts/rotate-recovery-key.sh": (
        "manual operator rotation tool; invoked ad hoc over SSH per the FDE runbook section"
    ),
}


def shell_scripts() -> list[Path]:
    return sorted((ROOT / "infrastructure").rglob("*.sh"))


def module_dirs() -> list[Path]:
    return sorted(p for p in MODULES_DIR.iterdir() if p.is_dir())


def non_comment_lines(path: Path) -> list[str]:
    return [
        line
        for line in path.read_text().splitlines()
        if line.strip() and not line.lstrip().startswith("#")
    ]


class TestShellScripts(unittest.TestCase):
    def test_all_scripts_parse(self):
        failures = []
        for script in shell_scripts():
            result = subprocess.run(
                ["bash", "-n", str(script)], capture_output=True, text=True
            )
            if result.returncode != 0:
                failures.append(f"{script.relative_to(ROOT)}: {result.stderr.strip()}")
        self.assertEqual(failures, [])

    @unittest.skipUnless(shutil.which("shellcheck"), "shellcheck not installed")
    def test_shellcheck_error_level_clean(self):
        scripts = shell_scripts()
        if not scripts:
            self.skipTest("no shell scripts")
        result = subprocess.run(
            ["shellcheck", "-S", "error", *map(str, scripts)],
            capture_output=True,
            text=True,
        )
        self.assertEqual(
            result.returncode,
            0,
            f"shellcheck found errors:\n{result.stdout}{result.stderr}",
        )

    def test_no_wget_in_provisioning_scripts(self):
        # OL9 cloud images ship without wget — CLAUDE.md mandates curl -fSL.
        offenders = []
        for script in shell_scripts():
            for lineno, line in enumerate(non_comment_lines(script), 1):
                if re.search(r"\bwget\b", line) and "no wget" not in line:
                    offenders.append(f"{script.relative_to(ROOT)}:{lineno}: {line.strip()}")
        self.assertEqual(offenders, [])

    def test_no_interactive_cloudflared_service_install(self):
        # `cloudflared service install` hangs under remote-exec (no tty);
        # units must be written by hand. Mentioning it in comments is fine.
        offenders = []
        for script in shell_scripts():
            for lineno, line in enumerate(non_comment_lines(script), 1):
                if "cloudflared service install" in line:
                    offenders.append(f"{script.relative_to(ROOT)}:{lineno}: {line.strip()}")
        self.assertEqual(offenders, [])

    def test_no_floating_container_tags(self):
        # Container images must be pinned to an exact version — floating tags
        # (:latest et al.) make deployments non-reproducible and pull
        # unreviewed code onto fresh VMs. Same rule as the orchestrator's
        # scripts/verify-pinning.mjs for the service catalogue.
        FLOATING = {"latest", "stable", "edge", "main", "master", "nightly", "head", "dev", "slim"}
        # compound forms too: latest-pacific, debian-stable, nightly-build, ...
        FLOATING_PREFIXES = ("latest-", "stable-", "edge-", "nightly-")
        FLOATING_SUFFIXES = ("-latest", "-stable", "-edge")
        image_re = re.compile(
            r"(docker\.io/|ghcr\.io/|registry\.gitlab\.com/)?([\w.-]+/[\w.-]+):([\w][\w.-]*)"
        )
        offenders = []
        files = list(shell_scripts()) + sorted(MODULES_DIR.rglob("*.tf"))
        for path in files:
            for lineno, line in enumerate(non_comment_lines(path), 1):
                if not re.search(r"\bimage\b|docker\.io|ghcr\.io", line, re.I):
                    continue
                if "@sha256:" in line:
                    continue  # digest-pinned references are fully reproducible
                for match in image_re.finditer(line):
                    tag = match.group(3)
                    if tag.startswith("$") or tag.startswith("{"):
                        continue  # pinned via an input variable (validated elsewhere)
                    tag_l = tag.lower()
                    if (
                        tag_l in FLOATING
                        or tag_l.startswith(FLOATING_PREFIXES)
                        or tag_l.endswith(FLOATING_SUFFIXES)
                    ):
                        offenders.append(
                            f"{path.relative_to(ROOT)}:{lineno}: floating tag '{tag}': {line.strip()}"
                        )
        self.assertEqual(offenders, [])


class TestModuleStructure(unittest.TestCase):
    def test_modules_have_main_tf(self):
        missing = [
            module.name
            for module in module_dirs()
            if not (module / "main.tf").exists()
        ]
        self.assertEqual(missing, [])

    def test_cloud_init_modules_expose_user_data(self):
        missing = []
        for module in module_dirs():
            if not module.name.startswith("cloud-init-"):
                continue
            combined = "".join(
                tf.read_text() for tf in module.glob("*.tf")
            )
            if 'output "user_data"' not in combined:
                missing.append(module.name)
        self.assertEqual(missing, [])

    def test_provisioner_scripts_are_referenced(self):
        # Every script on disk must be invoked (by filename) from the module's
        # terraform — catches dead files left behind after refactors.
        dead = []
        for module in module_dirs():
            scripts_dir = module / "scripts"
            if not module.name.startswith("provisioner-") or not scripts_dir.is_dir():
                continue
            combined = "".join(tf.read_text() for tf in module.glob("*.tf"))
            # scripts may also be invoked cross-script (copied/called by a
            # sibling), so search the module's terraform AND its scripts
            combined += "".join(s.read_text() for s in scripts_dir.glob("*.sh"))
            for script in sorted(scripts_dir.glob("*.sh")):
                rel = f"{module.name}/scripts/{script.name}"
                haystack = combined.replace(script.read_text(), "")
                if script.name not in haystack and rel not in EXTERNAL_SCRIPT_REFS:
                    dead.append(rel)
        self.assertEqual(dead, [])

    def test_referenced_provisioner_scripts_exist(self):
        missing = []
        for module in module_dirs():
            combined = "".join(tf.read_text() for tf in module.glob("*.tf"))
            for match in re.findall(r'(?<![\w.])([\w-]+\.sh)(?![\w])', combined):
                if not (module / "scripts" / match).exists() and not re.match(
                    r"^https?://", match
                ):
                    # container-internal binaries (e.g. /opt/keycloak/bin/kc.sh)
                    # are paths inside the image, not module scripts
                    if f"bin/{match}" in combined or f"/{match}" in combined:
                        continue
                    # only flag scripts expected inside this module's scripts dir
                    if (module / "scripts").is_dir():
                        missing.append(f"{module.name}: {match}")
        self.assertEqual(missing, [])


    def test_cloud_init_user_data_is_marked_and_hardened(self):
        offenders = []
        for module in module_dirs():
            if not module.name.startswith("cloud-init-"):
                continue
            combined = "".join(tf.read_text() for tf in module.glob("*.tf"))
            if 'output "user_data"' not in combined:
                continue
            if "#cloud-config" not in combined:
                offenders.append(f"{module.name}: user_data missing the #cloud-config header")
            # password login must stay disabled wherever a password hash is set
            if "password_hash" in combined and "ssh_pwauth" not in combined:
                offenders.append(f"{module.name}: password_hash without ssh_pwauth control")
        self.assertEqual(offenders, [])

    def test_no_plaintext_secret_defaults(self):
        offenders = []
        default_re = re.compile(r'default\s*=\s*"([^"]+)"')
        for module in module_dirs():
            variables = module / "variables.tf"
            if not variables.exists():
                continue
            content = variables.read_text()
            # pair each variable block with its name to detect sensitive names
            for block in re.findall(r'variable\s+"([^"]+)"\s*\{(.*?)\n\}', content, re.S):
                name, body = block
                # client IDs are public identifiers, not secrets; version
                # strings are certainly not
                if name.endswith("_id") or "client_id" in name or name.endswith("_version"):
                    continue
                if not lint.is_sensitive_var(name):
                    continue
                match = default_re.search(body)
                if not match:
                    continue
                value = match.group(1).strip()
                # paths (absolute or ~/ relative) and empty defaults are not
                # secrets
                if value and "/" not in value:
                    offenders.append(f"{module.name}: {name}")
        self.assertEqual(offenders, [])


if __name__ == "__main__":
    unittest.main()
