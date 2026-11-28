output "public_ip"     { value = google_compute_instance.gpu_vm.network_interface[0].access_config[0].nat_ip }
output "instance_name" { value = google_compute_instance.gpu_vm.name }
output "zone"          { value = google_compute_instance.gpu_vm.zone }
output "disk_name"     { value = google_compute_disk.model_cache.name }
output "bucket_name"     { value = var.bucket_name }