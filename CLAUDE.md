# Homelab Core

Terraform modules + cloud-init payloads that the homelab-orchestrator API renders to provision a fresh service on Proxmox. Two flavours per service:
- `cloud-init-<name>/` — the user-data baked into the VM image at first boot
- `provisioner-<name>/` — Terraform `null_resource` + `remote-exec` (or local script) that runs AFTER the VM is up and reachable

This repo is consumed via bind-mount inside the orchestrator container (`/homelab-core:ro`). Changes here don't require an api-container rebuild — the orchestrator re-reads from disk on each terraform plan.

## Things that bite

- **Current OL9 images ship systemd built WITHOUT BPF_FRAMEWORK** (and cgroup v2 has no devices controller): privileged podman containers fail to start with "systemd failed to install eBPF device filter". Fix: `cgroup_manager = "cgroupfs"` in /etc/containers/containers.conf so crun installs the filter itself (see provisioner-ceph-rgw).
- **`grubby --set-default /boot/vmlinuz-$(rpm -q kernel ...)` breaks when the image ships multiple kernels** — the substitution prints one line per package and grubby silently fails (argocd RHCK switch stayed on UEK). Use `ls -v /boot/vmlinuz-* | grep -v rescue | tail -1` instead.
- **Embedded PostgreSQL in the gitlab-ce container can be left root-owned on fresh boot** (container gitlab-psql is uid 996 = host chrony): chef crash-loops at registry::database_migrations. The install script self-heals ownership in its wait loop — do not remove that.
- **OL9 cloud images don't have `wget` preinstalled.** Use `curl -fSL` everywhere in cloud-init / provisioner scripts.
- **Cloud images need ≥ 40G disk.** 20G is too small for OL9 + Oracle 26ai + APEX. Set `disk_size` accordingly in the variables block.
- **`cloudflared service install` hangs** when run from a remote-exec because it waits for an interactive tty. Create the systemd unit by hand:
  ```
  /etc/systemd/system/cloudflared.service  ←  ExecStart=/usr/local/bin/cloudflared tunnel run --token <X>
  ```
- **`remote-exec` provisioners suppress stdout when ANY input variable is marked `sensitive`** — debugging silently fails. Either remove `sensitive = true` while iterating, or `tee` to a known logfile on the VM and SSH in to read it.
- **OpenBao binds to `localhost` from inside the Podman container, NOT `0.0.0.0`.** The container has its own network namespace; the host IP isn't visible from inside. If you need external access, add a Traefik route or a `-p 8200:8200` (don't change the bind).
- **Keycloak runtime port is 8080 (app); 9000 is the management/health port.** Health checks must hit 9000 — 8080 returns 200 on `/` even when the app crashed.
- **Service install vs cloud-init**: things that need `podman` / `firewalld` available BEFORE the install must go in a `provisioner-*` module, NOT cloud-init — cloud-init runs before the system finishes its first boot, packages may not be ready. See `provisioner-prometheus` for the pattern (installs deps itself).
- **OpenTofu / Vault provider auth**: setting `VAULT_TOKEN=not-configured` together with `skip_child_token=true` lets the vault provider initialise without contacting OpenBao — useful when the OpenBao itself is being deployed in the same plan.
- **Proxmox `VM.GuestAgent.Audit` permission warning** in the proxmox provider output is non-blocking. The deploy proceeds.

## Per-service entry points

```
cloud-init-<svc>/main.tf      ← outputs `user_data` for the orchestrator to bake
provisioner-<svc>/main.tf     ← null_resource block(s) with remote-exec
provisioner-<svc>/scripts/*.sh ← runs on the VM via remote-exec, args from terraform vars
```

Reuse `cloud-init-base` for shared user-data (deploy user, sshd hardening, package update).

## Where the wiring lives

- The orchestrator's `apps/api/src/services/deploy-engine.ts` calls `terraform apply` against the per-service module — variables come from `service.yaml` `variableMapping`.
- The bind-mount path inside the api container is `/homelab-core` (read-only).
- The host path is configurable via `HOMELAB_CORE_PATH` in `homelab-orchestrator/.env`, default `../homelab-core`.

## Repo conventions
- English commit messages, **no `Co-Authored-By` line**.
- Two remotes: `origin` (GitHub `bozsikarmand/homelab-core`) + `gitlab` (`bozsikarmand/homelab-core`). Push to both.
- Sensitive defaults in `variables.tf` belong in OpenBao, not in this repo. The orchestrator pulls them via `getOpenBaoClient()` and threads them in as terraform vars at plan time.
