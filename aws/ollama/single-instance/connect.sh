#!/bin/bash
set -euo pipefail

PUBLIC_IP="${PUBLIC_IP:-$(terraform -chdir=compute output -raw public_ip)}"
SSH_KEY_PATH="${SSH_KEY_PATH:?Set SSH_KEY_PATH to your EC2 private-key file}"

echo "Connecting to AWS G5 Instance at $PUBLIC_IP..."
echo "--------------------------------------------------------"
echo " Open-WebUI Interface : http://localhost:3000"
echo " Ollama API Endpoint  : http://localhost:11434"
echo "--------------------------------------------------------"

ssh -i "$SSH_KEY_PATH" \
  -L 3000:localhost:8080 \
  -L 11434:localhost:11434 \
  -o StrictHostKeyChecking=no \
  ubuntu@"$PUBLIC_IP"
