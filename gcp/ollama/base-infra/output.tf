output "network_name"    { value = google_compute_network.vpc.name }
output "subnetwork_id"   { value = google_compute_subnetwork.subnet.id }
output "service_account" { value = google_service_account.llm_sa.email }
output "bucket_name"     { value = var.bucket_name }