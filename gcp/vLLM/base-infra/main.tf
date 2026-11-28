terraform {
  required_version = ">= 1.3.0"
  required_providers {
    google = {
      source  = "hashicorp/google"
      version = "~> 5.0"
    }
  }
  backend "gcs" {
    prefix = "base-infra"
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

variable "bucket_name" {
  type = string
}

variable "my_ip" {
  type        = string
  description = "Your personal public IP with CIDR (e.g. 103.xxx.xxx.xxx/32)"
}

provider "google" {
  project = var.project_id
  region  = var.region
  zone    = var.zone
}

# 1. Custom VPC & Subnet
resource "google_compute_network" "vpc" {
  name                    = "vllm-workspace-vpc"
  auto_create_subnetworks = false
}

resource "google_compute_subnetwork" "subnet" {
  name          = "vllm-workspace-subnet"
  ip_cidr_range = "10.0.1.0/24"
  region        = var.region
  network       = google_compute_network.vpc.id
}

# 2. Firewall: Allow SSH strictly from your Public IP
resource "google_compute_firewall" "allow_ssh_my_ip" {
  name    = "allow-ssh-user-ip"
  network = google_compute_network.vpc.name

  allow {
    protocol = "tcp"
    ports    = ["22"]
  }

  source_ranges = [var.my_ip]
  target_tags   = ["vllm-gpu-node"]
}

# Firewall Rules: Allow vLLM (8000), Open-WebUI (8080, 3000), and Ollama (11434)
resource "google_compute_firewall" "allow_access" {
  name    = "allow-llm-access"
  network = google_compute_network.vpc.name

  allow {
    protocol = "tcp"
    ports    = ["3000", "8000", "8080", "11434"]
  }

  source_ranges = [var.my_ip]
  target_tags   = ["vllm-gpu-node"]
}

# 3. Service Account & GCS Access
resource "google_service_account" "llm_sa" {
  account_id   = "vllm-workspace-sa"
  display_name = "LLM Workspace Service Account"
}

resource "google_storage_bucket_iam_member" "storage_admin" {
  bucket = var.bucket_name
  role   = "roles/storage.objectAdmin"
  member = "serviceAccount:${google_service_account.llm_sa.email}"
}