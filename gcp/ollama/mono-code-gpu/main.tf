terraform {
  required_version = ">= 1.3.0"
  required_providers {
    google = {
      source  = "hashicorp/google"
      version = "~> 5.0"
    }
  }
}

variable "project_id"  { type = string }
variable "region"      { 
  type = string
  default = "asia-south1" 
}
variable "zone"        { 
  type = string
  default = "asia-south1-a" 
} # Can switch to asia-south1-b / asia-south1-c based on Spot GPU availability
variable "bucket_name" { type = string }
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
  default     = false
}
variable "my_ip"       { 
  type = string 
  description = "Your local public IP (e.g. 203.0.113.25/32)" 
}

provider "google" {
  project = var.project_id
  region  = var.region
  zone    = var.zone
}

# 1. Look up the latest model cache disk snapshot (enabled when use_latest_snapshot = true)
data "google_compute_snapshot" "latest_snapshot" {
  count   = var.use_latest_snapshot ? 1 : 0
  name    = "llm-model-cache-latest" # Soft alias/tag or look up by name
  project = var.project_id
}

# 2. Ephemeral VPC & Subnet
resource "google_compute_network" "vpc" {
  name                    = "llm-combined-vpc"
  auto_create_subnetworks = false
}

resource "google_compute_subnetwork" "subnet" {
  name          = "llm-combined-subnet"
  ip_cidr_range = "10.0.1.0/24"
  region        = var.region
  network       = google_compute_network.vpc.id
}

# 3. Firewall: Allow SSH strictly from your Public IP
resource "google_compute_firewall" "allow_ssh_my_ip" {
  name    = "allow-ssh-user-ip-combined"
  network = google_compute_network.vpc.name

  allow {
    protocol = "tcp"
    ports    = ["22"]
  }

  source_ranges = [var.my_ip]
}

# Firewall Rules (Allow SSH & Web UI)
resource "google_compute_firewall" "allow_access" {
  name    = "allow-llm-access-combined"
  network = google_compute_network.vpc.name

  allow {
    protocol = "tcp"
    ports    = ["3000", "8080", "11434"]
  }

  source_ranges = [var.my_ip]
  target_tags   = ["llm-gpu-node"]
}

# 4. Service Account & S3/GCS Access
resource "google_service_account" "llm_sa" {
  account_id   = "llm-combined-sa"
  display_name = "LLM combined Service Account"
}

resource "google_storage_bucket_iam_member" "storage_admin" {
  bucket = var.bucket_name
  role   = "roles/storage.objectAdmin"
  member = "serviceAccount:${google_service_account.llm_sa.email}"
}

# 5. Dynamically Recreated Zonal Disk (Restored from snapshot if present)
resource "google_compute_disk" "model_cache" {
  name     = "llm-model-cache-disk"
  type     = "pd-balanced"
  size     = 150
  zone     = var.zone
  snapshot = var.use_latest_snapshot ? data.google_compute_snapshot.latest_snapshot[0].self_link : null
}

# 6. Ephemeral Spot GPU VM Instance with Public IP
resource "google_compute_instance" "gpu_vm" {
  name         = "llm-gpu-combined"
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
    subnetwork = google_compute_subnetwork.subnet.id
    access_config {} # Assigns ephemeral Public IP
  }

  service_account {
    email  = google_service_account.llm_sa.email
    scopes = ["cloud-platform"]
  }

  metadata = {
    BUCKET_NAME    = var.bucket_name
    startup-script = file("${path.module}/startup.sh")
    ssh-keys       = "${var.ssh_username}:${file(pathexpand(var.ssh_public_key_path))}"
  }
}

output "public_ip"     { value = google_compute_instance.gpu_vm.network_interface[0].access_config[0].nat_ip }
output "instance_name" { value = google_compute_instance.gpu_vm.name }
output "zone"          { value = google_compute_instance.gpu_vm.zone }
output "disk_name"     { value = google_compute_disk.model_cache.name }