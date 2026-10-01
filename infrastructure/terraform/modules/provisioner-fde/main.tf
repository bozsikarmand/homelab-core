terraform {
  required_version = ">= 1.5.0"
  required_providers {
    null = {
      source  = "hashicorp/null"
      version = "3.3.0"
    }
  }
}

locals {
  bastion_key_path = coalesce(var.bastion_private_key_path, var.ssh_private_key_path)
  proxmox_key_path = coalesce(var.proxmox_ssh_key_path, var.ssh_private_key_path)
}

# Wait for cloud-init to complete before touching the system
resource "null_resource" "wait_for_cloud_init" {
  connection {
    type                = "ssh"
    host                = var.ssh_host
    user                = var.ssh_user
    private_key         = file(var.ssh_private_key_path)
    port                = var.ssh_port
    bastion_host        = var.bastion_host
    bastion_user        = var.bastion_user
    bastion_private_key = var.bastion_host != null ? file(local.bastion_key_path) : null
    timeout             = "10m"
  }

  provisioner "remote-exec" {
    inline = [
      "echo 'Waiting for cloud-init to complete...'",
      "sudo cloud-init status --wait || true",
      "echo 'Cloud-init finished; settling 120s (other provisioners may trigger reboots, e.g. ArgoCD RHCK)...'",
      "sudo bash -c 'while [ \"$(cut -d. -f1 /proc/uptime)\" -lt 120 ]; do sleep 5; done'",
      "echo 'System settled'",
    ]
  }
}

# Upload conversion + verification scripts
resource "null_resource" "upload_scripts" {
  depends_on = [null_resource.wait_for_cloud_init]

  # re-run the whole chain when the scripts change
  triggers = {
    scripts_sha256 = sha256(join("", [
      for f in sort(fileset("${path.module}/scripts", "*")) :
      filesha256("${path.module}/scripts/${f}")
    ]))
  }

  connection {
    type                = "ssh"
    host                = var.ssh_host
    user                = var.ssh_user
    private_key         = file(var.ssh_private_key_path)
    port                = var.ssh_port
    bastion_host        = var.bastion_host
    bastion_user        = var.bastion_user
    bastion_private_key = var.bastion_host != null ? file(local.bastion_key_path) : null
    timeout             = "10m"
  }

  provisioner "remote-exec" {
    inline = [
      "sudo mkdir -p /opt/fde",
      "sudo chown -R \"$(whoami):$(whoami)\" /opt/fde",
    ]
  }

  provisioner "file" {
    source      = "${path.module}/scripts/"
    destination = "/opt/fde"
  }

  provisioner "remote-exec" {
    inline = [
      "chmod +x /opt/fde/*.sh",
    ]
  }
}

# Deliver the recovery passphrase via a 0600 env file (never on a command line)
resource "null_resource" "upload_recovery_key" {
  depends_on = [null_resource.upload_scripts]

  connection {
    type                = "ssh"
    host                = var.ssh_host
    user                = var.ssh_user
    private_key         = file(var.ssh_private_key_path)
    port                = var.ssh_port
    bastion_host        = var.bastion_host
    bastion_user        = var.bastion_user
    bastion_private_key = var.bastion_host != null ? file(local.bastion_key_path) : null
    timeout             = "10m"
  }

  provisioner "file" {
    content     = <<-EOF
FDE_RECOVERY_KEY_B64=${base64encode(var.recovery_passphrase)}
EOF
    destination = "/tmp/fde.env"
  }

  provisioner "remote-exec" {
    inline = [
      "chmod 600 /tmp/fde.env",
    ]
  }
}

# Convert the running VM to a TPM-bound LUKS root on the FDE disk
resource "null_resource" "fde_convert" {
  depends_on = [null_resource.upload_recovery_key]

  # a script change must re-run the conversion attempt (idempotent in-guest)
  triggers = null_resource.upload_scripts.triggers

  connection {
    type                = "ssh"
    host                = var.ssh_host
    user                = var.ssh_user
    private_key         = file(var.ssh_private_key_path)
    port                = var.ssh_port
    bastion_host        = var.bastion_host
    bastion_user        = var.bastion_user
    bastion_private_key = var.bastion_host != null ? file(local.bastion_key_path) : null
    timeout             = "30m"
  }

  provisioner "remote-exec" {
    inline = [
      "sudo FDE_TARGET_DISK='${var.fde_target_disk}' FDE_TPM2_PCRS='${var.tpm2_pcrs}' bash /opt/fde/convert.sh",
    ]
  }
}

# Flip the Proxmox boot order to the FDE disk BEFORE the first reboot.
# OVMF garbage-collects EFI entries for disks it does not connect at boot, so
# without this the VM would silently keep booting the plaintext disk.
resource "null_resource" "fde_flip_boot" {
  depends_on = [null_resource.fde_convert]

  provisioner "local-exec" {
    command = "${path.module}/scripts/host-flip-boot.sh"
    environment = {
      FDE_VM_ID         = tostring(var.vm_id)
      FDE_BOOT_IFACE    = var.fde_boot_interface
      PROXMOX_HOST      = var.proxmox_host
      PROXMOX_USER      = var.proxmox_ssh_user
      PROXMOX_KEY_PATH  = local.proxmox_key_path
    }
  }
}

# Reboot 1 — the VM must come back from the encrypted disk.
# Host-side reboot: the guest-side nohup-reboot races the closing terraform
# SSH session and can silently never reboot.
resource "null_resource" "fde_reboot_1" {
  depends_on = [null_resource.fde_flip_boot]

  provisioner "local-exec" {
    command = "${path.module}/scripts/host-reboot-vm.sh"
    environment = {
      FDE_VM_ID        = tostring(var.vm_id)
      PROXMOX_HOST     = var.proxmox_host
      PROXMOX_USER     = var.proxmox_ssh_user
      PROXMOX_KEY_PATH = local.proxmox_key_path
    }
  }
}

resource "null_resource" "fde_wait_1" {
  depends_on = [null_resource.fde_reboot_1]

  provisioner "local-exec" {
    command = "${path.module}/scripts/wait-for-ssh.sh"
    environment = {
      SSH_USER             = var.ssh_user
      VM_IP                = var.ssh_host
      SSH_PRIVATE_KEY_PATH = var.ssh_private_key_path
      SSH_JUMP_HOST        = var.bastion_host != null ? var.bastion_host : ""
      SSH_BASTION_USER     = var.bastion_user
      SSH_BASTION_KEY_PATH = local.bastion_key_path
    }
  }
}

resource "null_resource" "fde_verify_1" {
  depends_on = [null_resource.fde_wait_1]

  connection {
    type                = "ssh"
    host                = var.ssh_host
    user                = var.ssh_user
    private_key         = file(var.ssh_private_key_path)
    port                = var.ssh_port
    bastion_host        = var.bastion_host
    bastion_user        = var.bastion_user
    bastion_private_key = var.bastion_host != null ? file(local.bastion_key_path) : null
    timeout             = "10m"
  }

  provisioner "remote-exec" {
    inline = [
      "sudo bash /opt/fde/verify.sh",
    ]
  }
}

# Reboot 2 — proves the TPM unlock is truly unattended (no console interaction)
resource "null_resource" "fde_reboot_2" {
  depends_on = [null_resource.fde_verify_1]

  provisioner "local-exec" {
    command = "${path.module}/scripts/host-reboot-vm.sh"
    environment = {
      FDE_VM_ID        = tostring(var.vm_id)
      PROXMOX_HOST     = var.proxmox_host
      PROXMOX_USER     = var.proxmox_ssh_user
      PROXMOX_KEY_PATH = local.proxmox_key_path
    }
  }
}

resource "null_resource" "fde_wait_2" {
  depends_on = [null_resource.fde_reboot_2]

  provisioner "local-exec" {
    command = "${path.module}/scripts/wait-for-ssh.sh"
    environment = {
      SSH_USER             = var.ssh_user
      VM_IP                = var.ssh_host
      SSH_PRIVATE_KEY_PATH = var.ssh_private_key_path
      SSH_JUMP_HOST        = var.bastion_host != null ? var.bastion_host : ""
      SSH_BASTION_USER     = var.bastion_user
      SSH_BASTION_KEY_PATH = local.bastion_key_path
    }
  }
}

resource "null_resource" "fde_verify_2" {
  depends_on = [null_resource.fde_wait_2]

  connection {
    type                = "ssh"
    host                = var.ssh_host
    user                = var.ssh_user
    private_key         = file(var.ssh_private_key_path)
    port                = var.ssh_port
    bastion_host        = var.bastion_host
    bastion_user        = var.bastion_user
    bastion_private_key = var.bastion_host != null ? file(local.bastion_key_path) : null
    timeout             = "10m"
  }

  provisioner "remote-exec" {
    inline = [
      "sudo bash /opt/fde/verify.sh",
    ]
  }
}

# Wipe the plaintext cloud-image disk from the Proxmox host — ONLY after both
# verified boots (unattended TPM unlock proven). The original disk stays
# attached as the rollback path until this gate passes.
resource "null_resource" "fde_wipe_original_disk" {
  depends_on = [null_resource.fde_verify_2]

  provisioner "local-exec" {
    command = "${path.module}/scripts/host-wipe-disk.sh"
    environment = {
      FDE_VM_ID           = tostring(var.vm_id)
      FDE_ORIG_BOOT_IFACE = var.original_boot_interface
      PROXMOX_HOST        = var.proxmox_host
      PROXMOX_USER        = var.proxmox_ssh_user
      PROXMOX_KEY_PATH    = local.proxmox_key_path
    }
  }
}

# Escrow the recovery passphrase into OpenBao after the first verified
# encrypted boot (the key is valid from enrollment onward; storing it only
# after the VM provably boots from the encrypted disk avoids escrowing keys
# for failed conversions). Skipped unless openbao_addr + vm_name are set.
resource "null_resource" "fde_store_recovery_key" {
  count      = var.openbao_addr != "" && var.vm_name != "" ? 1 : 0
  depends_on = [null_resource.fde_verify_1]

  provisioner "local-exec" {
    command = "${path.module}/scripts/store-recovery-key.sh"
    environment = {
      FDE_VM_NAME              = var.vm_name
      FDE_RECOVERY_KEY_B64     = base64encode(var.recovery_passphrase)
      OPENBAO_ADDR             = var.openbao_addr
      OPENBAO_TOKEN_SSH_TARGET = var.openbao_token_ssh_target
      SSH_PRIVATE_KEY_PATH     = var.ssh_private_key_path
      SSH_JUMP_HOST            = var.bastion_host != null ? var.bastion_host : ""
      SSH_BASTION_USER         = var.bastion_user
      SSH_BASTION_KEY_PATH     = local.bastion_key_path
    }
  }
}
