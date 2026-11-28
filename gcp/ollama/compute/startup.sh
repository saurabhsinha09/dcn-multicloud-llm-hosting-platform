#!/bin/bash
set -euo pipefail

# GCP startup scripts run as root with a minimal environment where $HOME 
# is undefined, which causes Ollama installations/commands to panic.
export HOME="/root"
export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"

BUCKET_NAME=$(curl -s -H "Metadata-Flavor: Google" http://metadata.google.internal/computeMetadata/v1/instance/attributes/BUCKET_NAME)
MOUNT_DIR="/mnt/disks/workspace"
DISK_DEV="/dev/disk/by-id/google-model-cache"

mkdir -p "$MOUNT_DIR"

if ! blkid "$DISK_DEV"; then
    echo "Formatting new disk..."
    mkfs.ext4 -m 0 -E lazy_itable_init=0,lazy_journal_init=0,discard "$DISK_DEV"
fi

mount -o discard,defaults "$DISK_DEV" "$MOUNT_DIR"

# 1. Install Dependencies & Google Cloud CLI
apt-get update && apt-get install -y sqlite3 curl apt-transport-https ca-certificates gnupg

if ! command -v gcloud &> /dev/null; then
    echo "Installing Google Cloud CLI..."
    echo "deb [signed-by=/usr/share/keyrings/cloud.google.gpg] https://packages.cloud.google.com/apt cloud-sdk main" | tee -a /etc/apt/sources.list.d/google-cloud-sdk.list
    curl https://packages.cloud.google.com/apt/doc/apt-key.gpg | gpg --dearmor -o /usr/share/keyrings/cloud.google.gpg
    apt-get update && apt-get install -y google-cloud-cli
fi

if ! command -v docker &> /dev/null; then
    curl -fsSL https://get.docker.com | sh
fi

if ! command -v ollama &> /dev/null; then
    curl -fsSL https://ollama.com/install.sh | sh
fi

# 2. Prepare Directory & Fix Permissions for Ollama User
mkdir -p "$MOUNT_DIR/ollama" "$MOUNT_DIR/open-webui" "$MOUNT_DIR/code"
chmod -R 777 "$MOUNT_DIR"
chown -R ollama:ollama "$MOUNT_DIR/ollama" 2>/dev/null || true

# 3. Configure Ollama Systemd Override Safely
mkdir -p /etc/systemd/system/ollama.service.d
cat <<EOF > /etc/systemd/system/ollama.service.d/override.conf
[Service]
Environment="OLLAMA_MODELS=$MOUNT_DIR/ollama"
Environment="OLLAMA_HOST=0.0.0.0:11434"
EOF

systemctl daemon-reload
systemctl restart ollama

# Wait until Ollama API is fully responsive
echo "Waiting for Ollama daemon to initialize..."
until curl -s http://127.0.0.1:11434/api/tags > /dev/null; do
    sleep 2
done

# 4. Pull Baseline Models
ollama pull qwen2.5-coder:7b
ollama pull qwen2.5:7b

# 5. Launch Open-WebUI Container
docker rm -f open-webui 2>/dev/null || true
docker run -d \
  --network=host \
  -v "$MOUNT_DIR/open-webui:/app/backend/data" \
  -e OLLAMA_BASE_URL="http://127.0.0.1:11434" \
  --name open-webui \
  --restart always \
  ghcr.io/open-webui/open-webui:main

# 6. Local Backup Script
cat <<'EOF' > /usr/local/bin/backup_workspace.sh
#!/bin/bash
set -euo pipefail
DATE_STAMP=$(date +%Y-%m-%d)
BUCKET=$(curl -s -H "Metadata-Flavor: Google" http://metadata.google.internal/computeMetadata/v1/instance/attributes/BUCKET_NAME)

if [ -f /mnt/disks/workspace/open-webui/webui.db ]; then
    sqlite3 /mnt/disks/workspace/open-webui/webui.db ".backup /tmp/webui.db"
    gcloud storage cp /tmp/webui.db "gs://${BUCKET}/${DATE_STAMP}/chat/webui.db"
    rm -f /tmp/webui.db
fi

if [ -d /mnt/disks/workspace/code ]; then
    gcloud storage rsync -r /mnt/disks/workspace/code "gs://${BUCKET}/${DATE_STAMP}/code"
fi
EOF
chmod +x /usr/local/bin/backup_workspace.sh

# 7. Systemd Timer (15 mins) & 1-Hour Auto-Shutdown
cat <<EOF > /etc/systemd/system/llm-backup.service
[Unit]
Description=Backup LLM Workspace and Chat History to GCS
[Service]
Type=oneshot
ExecStart=/usr/local/bin/backup_workspace.sh
EOF

cat <<EOF > /etc/systemd/system/llm-backup.timer
[Unit]
Description=Run LLM Backup every 15 minutes
[Timer]
OnBootSec=5min
OnUnitActiveSec=15min
[Install]
WantedBy=timers.target
EOF

systemctl daemon-reload
systemctl enable --now llm-backup.timer

shutdown -h +60 "Auto-shutting down after 1 hour."