# Outputs
output "public_ip" {
  description = "Public IP of the GPU instance"
  value       = google_compute_instance.gpu_vm.network_interface[0].access_config[0].nat_ip
}

output "instance_name" {
  description = "GCP Compute Instance Name"
  value       = google_compute_instance.gpu_vm.name
}

output "disk_name" {
  description = "Attached Persistent Disk Name"
  value       = google_compute_disk.model_cache.name
}

output "zone" {
  description = "Deployment Zone"
  value       = var.zone
}

output "bucket_name" {
  description = "GCS Backup Bucket Name"
  value       = data.terraform_remote_state.base.outputs.bucket_name
}