#!/bin/bash
set -euo pipefail

PUBLIC_IP="${PUBLIC_IP:-$(terraform -chdir=compute output -json public_ips | jq -r '.node_1')}"
ALB_URL=$(terraform -chdir=compute output -raw alb_dns_name 2>/dev/null || echo "N/A")
SSH_KEY_PATH="${SSH_KEY_PATH:?Set SSH_KEY_PATH to your EC2 private-key file}"

echo "Connecting to AWS Primary GPU Node (Node 1) at $PUBLIC_IP..."
echo "--------------------------------------------------------"
echo " Open-WebUI via ALB   : $ALB_URL"
echo " Open-WebUI Tunnel    : http://localhost:3000"
echo " Ollama API Tunnel    : http://localhost:11434"
echo "--------------------------------------------------------"

ssh -i "$SSH_KEY_PATH" \
  -L 3000:localhost:8080 \
  -L 11434:localhost:11434 \
  -o StrictHostKeyChecking=no \
  ubuntu@"$PUBLIC_IP"
