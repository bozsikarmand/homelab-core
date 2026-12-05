# homelab-core

OpenTofu modules and cloud-init payloads that [homelab-orchestrator](https://github.com/bozsikarmand/homelab-orchestrator) uses to provision services on Proxmox VE. The orchestrator API renders a workspace per deployment, points it at these modules and runs `tofu apply`; this repository holds no environment-specific values.

Two module flavours per service:

- `cloud-init-<service>/` renders the user-data that the VM runs on first boot.
- `provisioner-<service>/` runs after the VM is reachable (`null_resource` with `remote-exec` or a local script) and installs and configures the service.

`proxmox-vm/` creates the VM itself (cloud image or kickstart install, optional full-disk encryption).

## Layout

```
infrastructure/terraform/
  modules/          38 modules: proxmox-vm, cloud-init-*, provisioner-*
    <module>/scripts/   installer and helper scripts shipped to the VM
  environments/     backend.tf.example templates (encrypted remote state)
scripts/
  validate-terraform.sh          tofu fmt -check + tofu validate for every module
  verify-*.mjs                   provider pinning, image checksums, remote-exec safety, backend template
  lint-provisioners.py           deploy-path pitfalls in provisioner modules
tests/              Python unittest suite (~330 tests) for installer scripts and repo conventions
Makefile            test / lint / validate entry points
.gitlab-ci.yml      primary pipeline (self-hosted GitLab runners)
.github/workflows/  public CI for the GitHub mirror (same checks as the Makefile)
```

## Prerequisites

| Tool | Needed for | Version used in CI |
| --- | --- | --- |
| Python 3.10+ | `make test`, `make lint` | 3.12 |
| bash, jq | `make test` (installer scripts run under bash) | distro packages |
| Node.js 20+ | `make lint`, some tests (skipped if missing) | 22 |
| OpenTofu | `make validate`, `make lint` | 1.13.11 |
| shellcheck, tflint | optional; `make lint` skips them if not installed | shellcheck from the runner image |

`make validate` downloads the pinned providers from the OpenTofu registry, so it needs network access. Nothing else does.

## Reviewer quick start

None of these commands needs Proxmox, OpenBao, Cloudflare or any credentials.

```bash
git clone https://github.com/bozsikarmand/homelab-core.git
cd homelab-core

make test       # python3 -m unittest discover -s tests
make lint       # tofu fmt -check, pinning/safety checks, provisioner lint
make validate   # tofu init -backend=false + tofu validate, every module
```

Expected result: `make test` reports `OK` (one test is skipped when shellcheck is not installed), `make lint` and `make validate` end without errors (`==> All validation checks passed`).

If OpenTofu is not on your `PATH`, install the standalone binary from the [OpenTofu releases](https://github.com/opentofu/opentofu/releases) or pass its location: `make validate TOFU=/path/to/tofu`.

What the tests cover: they run the installer scripts with missing or malformed inputs and check that they fail before changing anything, extract the generated config files (compose files, policies, systemd units) from the scripts and check pinned versions and hardening settings, and enforce repository conventions (`bash -n` on every script, no `wget`, no floating image tags).

## Requires real infrastructure

The following cannot be run from a clone and are not part of the reviewer path:

- **`tofu plan` / `tofu apply` on any module.** Requires a Proxmox VE API endpoint and token, SSH access to the hypervisor and the target VMs, and the remote state backend from `environments/*/backend.tf.example`. In normal operation the orchestrator runs these, not a person.
- **Provisioner modules** (`provisioner-*`) connect over SSH to a freshly created VM and, depending on the service, to OpenBao, Keycloak or Cloudflare.
- **The GitLab pipeline** runs on self-hosted runners; the GitHub workflow covers the same lint, validate and test checks.

Real variable values (`*.tfvars`) and state are never committed; `.gitignore` excludes them.

## Related repositories

- [homelab-orchestrator](https://github.com/bozsikarmand/homelab-orchestrator): the API and web UI that drive these modules
- [homelab-docs](https://github.com/bozsikarmand/homelab-docs): user and operator documentation
- [homelab-architecture](https://github.com/bozsikarmand/homelab-architecture): architecture overview and decision records
