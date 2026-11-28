terraform {
  required_version = ">= 1.3.0"
  required_providers {
    google = {
      source  = "hashicorp/google"
      version = "~> 5.0"
    }
  }
}

variable "project_id" { 
    type = string 
}
variable "region"     { 
    type = string
    default = "asia-south1" 
}
variable "zone"       { 
    type = string
    default = "asia-south1-b" 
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

# 1. Fetch Default VPC
data "google_compute_network" "default" {
  name = "default"
}

# 2. Fetch Default Subnet in asia-south1
data "google_compute_subnetwork" "default_asia_south1" {
  name   = "default"
  region = var.region
}

/*# 3. Deep Learning Image Lookup (Ubuntu with CUDA & NVIDIA drivers)
data "google_compute_image" "ubuntu_dl" {
  family  = "common-cu129-ubuntu-2404-nvidia-580"
  project = "deeplearning-platform-release"
}*/

# 4. Secondary Zonal Persistent Disk for Model Cache & Workspaces
resource "google_compute_disk" "model_cache" {
  name = "llm-model-cache-disk"
  type = "pd-balanced"
  size = 150
  zone = var.zone

  labels = {
    env = "llm-workspace"
  }
}

# 5. Ephemeral Spot G2 GPU Instance (NVIDIA L4)
resource "google_compute_instance" "gpu_vm" {
  name         = "datafrontier-gpu"
  machine_type = "g2-standard-8" # 1x NVIDIA L4 GPU (24GB VRAM)
  zone         = var.zone
  tags         = ["llm-gpu-node"]

  boot_disk {
    initialize_params {
      /*image = data.google_compute_image.ubuntu_dl.self_link*/
      image = "projects/deeplearning-platform-release/global/images/family/common-cu129-ubuntu-2404-nvidia-580"
      size  = 50
      type  = "pd-balanced"
    }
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
    subnetwork = data.google_compute_subnetwork.default_asia_south1.id
    access_config {
      // Ephemeral public IP assigned automatically
    }
  }

  metadata = {
    startup-script = file("${path.module}/startup.sh")
    ssh-keys       = "${var.ssh_username}:${file(pathexpand(var.ssh_public_key_path))}"
  }
}

# 6. Attach Persistent Disk to Instance
resource "google_compute_attached_disk" "disk_attachment" {
  disk        = google_compute_disk.model_cache.id
  instance    = google_compute_instance.gpu_vm.self_link
  device_name = "model-cache"
}

output "public_ip" {
  value = google_compute_instance.gpu_vm.network_interface[0].access_config[0].nat_ip
}