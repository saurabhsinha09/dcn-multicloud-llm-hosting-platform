terraform {
  required_version = ">= 1.3.0"
  required_providers {
    google = {
      source  = "hashicorp/google"
      version = "~> 5.0"
    }
  }
  backend "gcs" {
    prefix = "compute"
  }
}

variable "project_id" {
  type = string
}

variable "region" {
  type    = string
  default = "asia-south1"
}

variable "zone" {
  type    = string
  default = "asia-south1-c"
}

variable "model_id" {
  type        = string
  description = "Hugging Face model to load in vLLM (AWQ quantized for 24GB L4)"
  default     = "Qwen/Qwen2.5-Coder-14B-Instruct-AWQ"
}

variable "state_bucket_name" {
  type        = string
  description = "GCS bucket containing the Terraform state"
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

provider "google" {
  project = var.project_id
  region  = var.region
  zone    = var.zone
}

# 1. Pull Base Infrastructure Outputs from GCS Remote State
data "terraform_remote_state" "base" {
  backend = "gcs"
  config = {
    bucket = var.state_bucket_name
    prefix = "base-infra"
  }
}

# 2. 150GB Persistent Secondary Disk
resource "google_compute_disk" "model_cache" {
  name = "vllm-model-cache-disk"
  type = "pd-balanced"
  zone = var.zone
  size = 150

  labels = {
    workload = "vllm-cache"
  }
}

# 3. Compute Engine Instance with NVIDIA L4 (g2-standard-8)
resource "google_compute_instance" "gpu_vm" {
  name         = "vllm-g2-workspace"
  machine_type = "g2-standard-8"
  zone         = var.zone

  tags                      = ["vllm-gpu-node"]
  allow_stopping_for_update = true

  boot_disk {
    initialize_params {
      image = "ubuntu-os-cloud/ubuntu-2204-lts"
      size  = 100
      type  = "pd-balanced"
    }
  }

  guest_accelerator {
    type  = "nvidia-l4"
    count = 1
  }

  scheduling {
    on_host_maintenance = "TERMINATE"
    automatic_restart   = true
  }

  network_interface {
    subnetwork = data.terraform_remote_state.base.outputs.subnet_id
    access_config {
      // Ephemeral public NAT IP
    }
  }

  service_account {
    email  = data.terraform_remote_state.base.outputs.service_account_email
    scopes = ["cloud-platform"]
  }

  metadata = {
    BUCKET_NAME = data.terraform_remote_state.base.outputs.bucket_name
    MODEL_ID    = var.model_id
    ssh-keys    = "${var.ssh_username}:${file(pathexpand(var.ssh_public_key_path))}"

    # Bootstrap copies the script into /usr/local/bin without running it
    startup-script = <<-EOT
      #!/bin/bash
      curl -s -f -H "Metadata-Flavor: Google" "http://metadata.google.internal/computeMetadata/v1/instance/attributes/run_startup_script_payload" > /usr/local/bin/run_startup.sh
      chmod +x /usr/local/bin/run_startup.sh
      echo "Staged /usr/local/bin/run_startup.sh successfully. Not executed."
    EOT

    run_startup_script_payload = file("${path.module}/startup.sh")
  }
}

# 4. Attach Persistent Disk to Instance
resource "google_compute_attached_disk" "attach_model_cache" {
  disk        = google_compute_disk.model_cache.id
  instance    = google_compute_instance.gpu_vm.id
  device_name = "vllm-model-cache-disk"
}