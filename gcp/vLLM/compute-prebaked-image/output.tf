# Outputs
output "public_ip" {
  description = "Public IP of the GPU instance"
  value       = google_compute_instance.gpu_vm.network_interface[0].access_config[0].nat_ip
}

output "webui_url" {
  description = "Open-WebUI Portal"
  value       = "http://${google_compute_instance.gpu_vm.network_interface[0].access_config[0].nat_ip}:8080"
}

output "vllm_api_url" {
  description = "vLLM OpenAI API endpoint"
  value       = "http://${google_compute_instance.gpu_vm.network_interface[0].access_config[0].nat_ip}:8000/v1"
}