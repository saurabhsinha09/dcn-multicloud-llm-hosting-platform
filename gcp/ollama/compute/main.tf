terraform {
  required_version = ">= 1.3.0"
  required_providers {
    google = {
      source  = "hashicorp/google"
      version = "~> 5.0"
    }
  }
}

variable "project_id"  { 
    type = string 
}
variable "region"      { 
    type = string
    default = "asia-south1" 
}
variable "zone"        { 
    type = string
    default = "asia-south1-c" 
}
variable "bucket_name" { 
    type = string 
}
variable "ssh_username" {
  type        = string
  description = "Your Google Cloud SSH username"
}
variable "ssh_public_key_path" {
  type        = string
  description = "Path to your SSH public key file"
  default     = "~/.ssh/id_rsa.pub"
}
variable "use_latest_snapshot" {
  type        = bool
  description = "Set to true after initial teardown to re-hydrate disk from llm-model-cache-latest snapshot"
  default     = true
}

provider "google" {
  project = var.project_id
  region  = var.region
  zone    = var.zone
}

# Read outputs from base-infra state
data "terraform_remote_state" "base" {
  backend = "local"
  config = {
    path = "../base-infra/terraform.tfstate"
  }
}

# 1. Look up the latest model cache disk snapshot (enabled when use_latest_snapshot = true)
data "google_compute_snapshot" "latest_snapshot" {
  count   = var.use_latest_snapshot ? 1 : 0
  name    = "llm-model-cache-latest"
  project = var.project_id
}

# 2. Dynamically Recreated Zonal Disk (Destroyed on teardown, re-hydrated from snapshot on apply)
resource "google_compute_disk" "model_cache" {
  name     = "llm-model-cache-disk"
  type     = "pd-balanced"
  size     = 150
  zone     = var.zone
  snapshot = var.use_latest_snapshot ? data.google_compute_snapshot.latest_snapshot[0].self_link : null
}

# 3. Ephemeral Spot GPU VM Instance with Public IP
resource "google_compute_instance" "gpu_vm" {
  name         = "llm-gpu-workspace"
  machine_type = "g2-standard-8" # 1x NVIDIA L4 (24GB VRAM)
  zone         = var.zone
  tags         = ["llm-gpu-node"]

  boot_disk {
    initialize_params {
      image = "projects/deeplearning-platform-release/global/images/family/common-cu129-ubuntu-2404-nvidia-580"
      size  = 50
      type  = "pd-ssd"
    }
  }

  attached_disk {
    source      = google_compute_disk.model_cache.id
    device_name = "model-cache"
  }

  guest_accelerator {
    type  = "nvidia-l4"
    count = 1
  }

  /*scheduling {
    provisioning_model          = "SPOT"
    preemptible                 = true
    automatic_restart           = false
    on_host_maintenance         = "TERMINATE"
    instance_termination_action = "STOP"
  }*/

  network_interface {
    subnetwork = data.terraform_remote_state.base.outputs.subnetwork_id
    access_config {} # Assigns ephemeral Public IP
  }

  service_account {
    email  = data.terraform_remote_state.base.outputs.service_account
    scopes = ["cloud-platform"]
  }

  metadata = {
    BUCKET_NAME    = var.bucket_name
    startup-script = file("${path.module}/startup.sh")
    ssh-keys       = "${var.ssh_username}:${file(pathexpand(var.ssh_public_key_path))}"
  }
}