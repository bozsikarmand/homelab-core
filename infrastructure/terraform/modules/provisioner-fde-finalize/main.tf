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

# Wait for cloud-init to complete (also covers the kickstart install + first
# boot, which is finished by the time the proxmox-vm wait_for_vm succeeds)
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
      "echo 'Cloud-init finished'",
    ]
  }
}

# Upload the verification script
resource "null_resource" "upload_scripts" {
  depends_on = [null_resource.wait_for_cloud_init]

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

# Verify the installed system: LUKS root, TPM token, enrollment marker
resource "null_resource" "fde_verify_install" {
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

  provisioner "remote-exec" {
    inline = [
      "sudo bash /opt/fde/verify.sh",
    ]
  }
}

# Flip boot to the disk, eject the installer + OEMDRV (passphrase!) ISOs
resource "null_resource" "fde_finalize_host" {
  depends_on = [null_resource.fde_verify_install]

  provisioner "local-exec" {
    command = "${path.module}/scripts/host-finalize-install.sh"
    environment = {
      FDE_VM_ID        = tostring(var.vm_id)
      OEMDRV_ISO       = var.oemdrv_iso
      PROXMOX_HOST     = var.proxmox_host
      PROXMOX_USER     = var.proxmox_ssh_user
      PROXMOX_KEY_PATH = local.proxmox_key_path
    }
  }
}

# Unattended-reboot proof: the VM must come back from a host-side reboot with
# the TPM unlocking the disk and no console interaction.
resource "null_resource" "fde_reboot_unattended" {
  depends_on = [null_resource.fde_finalize_host]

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

resource "null_resource" "fde_wait_reboot" {
  depends_on = [null_resource.fde_reboot_unattended]

  provisioner "local-exec" {
    command = "${path.module}/scripts/wait-for-ssh.sh"
    environment = {
      SSH_USER             = var.ssh_user
      VM_IP                = var.ssh_host
      SSH_PRIVATE_KEY_PATH = var.ssh_private_key_path
      SSH_JUMP_HOST        = var.bastion_host != null ? var.bastion_host : ""
      SSH_BASTION_USER     = var.bastion_user
      SSH_BASTION_KEY_PATH = local.bastion_key_path
      SSH_WAIT_ATTEMPTS    = "90"
    }
  }
}

resource "null_resource" "fde_verify_reboot" {
  depends_on = [null_resource.fde_wait_reboot]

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

# Escrow the recovery passphrase into OpenBao (opt-in via openbao_addr +
# vm_name). Retries: the vault service may still be starting on fresh VMs.
resource "null_resource" "fde_store_recovery_key" {
  count      = var.openbao_addr != "" && var.vm_name != "" ? 1 : 0
  depends_on = [null_resource.fde_verify_reboot]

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
