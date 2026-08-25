#!/usr/bin/env python3
"""Static analysis linter for homelab-core Terraform provisioner modules.

Runs heuristic checks on provisioner modules and their install scripts to catch
common deployment pitfalls before they fail in production.
"""

import argparse
import os
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
MODULES_DIR = ROOT / "infrastructure" / "terraform" / "modules"

# Provisioner modules that are part of the full homelab deploy path
DEPLOY_PROVISIONERS = {
    "provisioner-openbao",
    "provisioner-postgresql-ha",
    "provisioner-redis-cluster",
    "provisioner-monitoring",
    "provisioner-step-ca",
    "provisioner-powerdns",
    "provisioner-keycloak",
    "provisioner-wireguard",
    "provisioner-proxy",
    "provisioner-edge",
    "provisioner-argocd",
    "provisioner-ceph-rgw",
}

SENSITIVE_NAMES = {
    "password", "passwd", "secret", "token", "key", "api_key", "auth_key",
    "private_key", "credential", "credentials", "role_id", "secret_id",
}


def is_sensitive_var(name: str) -> bool:
    lowered = name.lower()
    return any(tok in lowered for tok in SENSITIVE_NAMES)


def get_modules(deploy_only: bool = False):
    for path in sorted(MODULES_DIR.iterdir()):
        if path.is_dir() and path.name.startswith("provisioner-"):
            if deploy_only and path.name not in DEPLOY_PROVISIONERS:
                continue
            yield path


def extract_bracket_block(text: str, start_idx: int, open_char: str, close_char: str) -> str:
    """Return the substring inside a balanced bracket pair starting at start_idx."""
    if text[start_idx] != open_char:
        raise ValueError(f"Expected '{open_char}' at index {start_idx}")
    depth = 1
    i = start_idx + 1
    while i < len(text) and depth > 0:
        if text[i] == open_char:
            depth += 1
        elif text[i] == close_char:
            depth -= 1
        i += 1
    return text[start_idx + 1 : i - 1]


def find_remote_exec_blocks(text: str):
    """Yield inline command strings from each remote-exec provisioner block."""
    for match in re.finditer(r'provisioner\s+"remote-exec"\s*\{', text):
        block_start = match.end() - 1  # position of '{'
        block_body = extract_bracket_block(text, block_start, "{", "}")
        inline_match = re.search(r'inline\s*=\s*\[', block_body)
        if not inline_match:
            continue
        inline_start = inline_match.end() - 1  # position of '['
        inline_body = extract_bracket_block(block_body, inline_start, "[", "]")
        # Each entry is a quoted string; remove surrounding quotes and escaped quotes
        # for heuristic analysis only.
        yield inline_body


def check_main_tf(module_dir: Path):
    main_tf = module_dir / "main.tf"
    if not main_tf.exists():
        return

    text = main_tf.read_text()
    issues = []

    # 1. Check for wait_for_cloud_init resource
    if 'resource "null_resource" "wait_for_cloud_init"' not in text:
        issues.append("missing wait_for_cloud_init null_resource")

    # 2. Check remote-exec inline patterns
    for block in find_remote_exec_blocks(text):
        # env sourcing pattern without ENV_FILE or sudo -E when an install script is invoked
        if re.search(r'set\s+-a\s*;\s*\.\s*/tmp/[^\s\']+\.env', block):
            has_env_file = bool(re.search(r'ENV_FILE\s*=\s*/tmp/', block))
            has_sudo_e = "sudo -E" in block
            invokes_install_script = "/opt/install/scripts/" in block
            if invokes_install_script and not has_env_file and not has_sudo_e:
                issues.append(
                    "remote-exec sources env file but does not preserve it through sudo (use ENV_FILE= or sudo -E)"
                )

        # plain sudo without -E or ENV_FILE after sourcing env
        if re.search(r'sudo\s+(?!-E\b)\S*\s*/opt/install/scripts/', block) and not re.search(
            r'ENV_FILE\s*=\s*/tmp/', block
        ):
            issues.append(
                "remote-exec runs install script with plain sudo and no ENV_FILE (env vars may be lost)"
            )

    # 3. Check file provisioner env files for base64-encoded non-sensitive vars
    for match in re.finditer(
        r'provisioner\s+"file"\s*\{[^}]*content\s*=\s*<<-?EOF\n(.*?)\nEOF',
        text,
        re.DOTALL,
    ):
        content = match.group(1)
        for line in content.splitlines():
            m = re.match(r"([A-Z_][A-Z0-9_]*)=\$\{base64encode\(([^)]+)\)\}", line)
            if m:
                var_name = m.group(1)
                expr = m.group(2)
                # extract the variable token from expr like var.foo or local.bar
                vm = re.search(r'\bvar\.([a-zA-Z0-9_]+)|\blocal\.([a-zA-Z0-9_]+)', expr)
                if vm:
                    var_token = vm.group(1) or vm.group(2)
                    if not is_sensitive_var(var_token):
                        issues.append(
                            f"env file base64-encodes non-sensitive variable '{var_token}' ({var_name}); "
                            "script may use it as raw value"
                        )

    return issues


def check_install_script(module_dir: Path):
    scripts_dir = module_dir / "scripts"
    if not scripts_dir.exists():
        return {}

    results = {}
    for script in sorted(scripts_dir.glob("*.sh")):
        text = script.read_text()
        issues = []

        # 4. podman-compose usage without XDG_RUNTIME_DIR or linger
        # Only consider actual invocations, not helper function names like ensure_podman_compose.
        runs_compose = bool(re.search(r"(?:/usr/bin/)?podman-compose\s+(?:-f|--file|up|down|pull)", text))
        if runs_compose:
            # Allow scripts to opt out of rootless checks with an inline comment.
            if "# lint-ignore: rootless" not in text:
                if "XDG_RUNTIME_DIR" not in text:
                    issues.append(
                        "runs podman-compose but does not set XDG_RUNTIME_DIR for rootless deploy user"
                    )
                if "enable-linger" not in text and "loginctl" not in text:
                    issues.append(
                        "runs podman-compose but does not enable linger for rootless deploy user"
                    )

        # 5. dnf install without lock wait
        for lineno, line in enumerate(text.splitlines(), start=1):
            if re.search(r"^\s*dnf\s+install\b", line) and not line.strip().startswith("#"):
                start = max(0, text.find(line) - 2000)
                preceding = text[start:text.find(line)]
                if "wait_for_dnf_lock" not in preceding and "ensure_package" not in preceding:
                    issues.append(f"dnf install without wait_for_dnf_lock at line {lineno}")

        # 6. podman-compose usage without ensure_podman_compose fallback
        if runs_compose and "ensure_podman_compose" not in text:
            issues.append(
                "runs podman-compose but has no ensure_podman_compose fallback"
            )

        # 7. Missing strict mode
        if "set -euo pipefail" not in text:
            issues.append("missing 'set -euo pipefail'")

        if issues:
            results[script.name] = issues

    return results


def check_cloud_init_packages(module_dir: Path):
    # Only for cloud-init-* modules that correspond to provisioner modules
    ci_name = module_dir.name.replace("provisioner-", "cloud-init-")
    ci_dir = MODULES_DIR / ci_name
    if not ci_dir.exists():
        return []

    main_tf = ci_dir / "main.tf"
    if not main_tf.exists():
        return []

    text = main_tf.read_text()
    issues = []

    # If podman-compose is listed, EPEL release should also be listed
    if '"podman-compose"' in text and '"oracle-epel-release-el9"' not in text:
        issues.append(
            "cloud-init installs podman-compose but not oracle-epel-release-el9"
        )

    return issues


def main():
    parser = argparse.ArgumentParser(
        description="Static analysis linter for homelab-core provisioner modules."
    )
    parser.add_argument(
        "--deploy-only",
        action="store_true",
        help="Only check provisioner modules that are part of the deploy path",
    )
    args = parser.parse_args()

    exit_code = 0
    checked = 0
    for module in get_modules(deploy_only=args.deploy_only):
        checked += 1
        module_issues = {}

        mt_issues = check_main_tf(module)
        if mt_issues:
            module_issues["main.tf"] = mt_issues

        script_issues = check_install_script(module)
        module_issues.update(script_issues)

        ci_issues = check_cloud_init_packages(module)
        if ci_issues:
            module_issues["cloud-init"] = ci_issues

        if module_issues:
            exit_code = 1
            print(f"\n== {module.name} ==")
            for source, issues in module_issues.items():
                print(f"  [{source}]")
                for issue in issues:
                    print(f"    - {issue}")

    if exit_code == 0:
        scope = "deploy-path " if args.deploy_only else ""
        print(f"No obvious {scope}provisioner pitfalls found ({checked} modules checked).")
    else:
        print("\nReview the issues above. Some may be false positives.")

    return exit_code


if __name__ == "__main__":
    sys.exit(main())
