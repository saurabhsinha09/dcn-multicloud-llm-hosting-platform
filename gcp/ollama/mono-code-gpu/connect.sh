#!/bin/bash
set -euo pipefail

#PUBLIC_IP=$(terraform output -raw public_ip)
PUBLIC_IP="${PUBLIC_IP:?Set PUBLIC_IP to the instance public IP}"
SSH_KEY_PATH="${SSH_KEY_PATH:?Set SSH_KEY_PATH to your SSH private-key file}"
GCP_SSH_USERNAME="${GCP_SSH_USERNAME:?Set GCP_SSH_USERNAME to your Google Cloud SSH username}"

echo "Connecting to GCP GPU Instance at $PUBLIC_IP..."
echo "--------------------------------------------------------"
echo " Open-WebUI Web Interface : http://localhost:3000"
echo " Ollama API Endpoint     : http://localhost:11434"
echo "--------------------------------------------------------"

ssh -i "$SSH_KEY_PATH" \
  -L 127.0.0.1:3000:localhost:8080 \
  -L [::1]:3000:localhost:8080 \
  -L 127.0.0.1:11434:localhost:11434 \
  -L [::1]:11434:localhost:11434 \
  -o StrictHostKeyChecking=no \
  "${GCP_SSH_USERNAME}@${PUBLIC_IP}"