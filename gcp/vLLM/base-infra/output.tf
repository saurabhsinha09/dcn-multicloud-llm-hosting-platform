# Outputs
output "network_name" {
  description = "VPC network name"
  value       = google_compute_network.vpc.name
}

output "subnet_id" {
  description = "Subnet self-link ID"
  value       = google_compute_subnetwork.subnet.id
}

output "service_account_email" {
  description = "Dedicated compute instance service account"
  value       = google_service_account.llm_sa.email
}

output "bucket_name" {
  description = "GCS bucket for backups"
  value       = var.bucket_name
}