#!/bin/bash
set -euo pipefail

# 0. Execution Environment
export DEBIAN_FRONTEND=noninteractive
export HOME="/root"
export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"

# 1. Fetch Metadata (with local defaults fallback)
METADATA_URL="http://metadata.google.internal/computeMetadata/v1/instance/attributes"
BUCKET_NAME=$(curl -s -f -H "Metadata-Flavor: Google" "${METADATA_URL}/BUCKET_NAME")
MODEL_ID=$(curl -s -f -H "Metadata-Flavor: Google" "${METADATA_URL}/MODEL_ID" 2>/dev/null || echo "Qwen/Qwen2.5-Coder-14B-Instruct-AWQ")

MOUNT_DIR="/mnt/disks/workspace"
DISK_DEV="/dev/disk/by-id/google-vllm-model-cache-disk"

# 2. Idempotent Secondary Disk Attachment & Mount
mkdir -p "$MOUNT_DIR"

if ! mountpoint -q "$MOUNT_DIR"; then
    echo "Waiting for secondary persistent disk to attach..."
    MAX_WAIT=60
    COUNTER=0
    while [ ! -b "$DISK_DEV" ]; do
        if [ -b "/dev/disk/by-id/google-persistent-disk-1" ]; then
            DISK_DEV="/dev/disk/by-id/google-persistent-disk-1"
            echo "Found disk via generic symlink: $DISK_DEV"
            break
        fi
        sleep 2
        COUNTER=$((COUNTER + 2))
        if [ "$COUNTER" -ge "$MAX_WAIT" ]; then
            echo "Timed out waiting for $DISK_DEV. Available block devices:"
            lsblk
            exit 1
        fi
    done

    if ! blkid "$DISK_DEV"; then
        echo "Formatting persistent disk as ext4..."
        mkfs.ext4 -m 0 -E lazy_itable_init=0,lazy_journal_init=0,discard "$DISK_DEV"
    fi

    echo "Mounting disk $DISK_DEV to $MOUNT_DIR..."
    mount -o discard,defaults "$DISK_DEV" "$MOUNT_DIR"
else
    echo "Disk is already mounted at $MOUNT_DIR."
fi

# 3. Prepare Persistent Directories & Prevent Root Partition Exhaustion
mkdir -p "$MOUNT_DIR/docker" \
         "$MOUNT_DIR/containerd" \
         "$MOUNT_DIR/huggingface" \
         "$MOUNT_DIR/adapters" \
         "$MOUNT_DIR/open-webui" \
         "$MOUNT_DIR/code"

chmod -R 777 "$MOUNT_DIR"

# Install core CLI dependencies
apt-get update && apt-get install -y jq sqlite3 curl

# 4. Install Docker Engine & NVIDIA Container Toolkit
if ! command -v docker &> /dev/null; then
    echo "Installing Docker Engine..."
    curl -fsSL https://get.docker.com | sh
    systemctl stop docker containerd
fi

# Stop runtimes to safely bind-mount container storage roots to the 150GB disk
systemctl stop docker containerd 2>/dev/null || true

mkdir -p /var/lib/docker /var/lib/containerd

if ! mountpoint -q /var/lib/containerd; then
    mount --bind "$MOUNT_DIR/containerd" /var/lib/containerd
fi

if ! mountpoint -q /var/lib/docker; then
    mount --bind "$MOUNT_DIR/docker" /var/lib/docker
fi

if ! dpkg -l | grep -q nvidia-container-toolkit; then
    echo "Configuring NVIDIA Container Toolkit repository..."
    curl -fsSL https://nvidia.github.io/libnvidia-container/gpgkey | \
      gpg --batch --yes --dearmor -o /usr/share/keyrings/nvidia-container-toolkit-keyring.gpg
      
    curl -s -L https://nvidia.github.io/libnvidia-container/stable/deb/nvidia-container-toolkit.list | \
      sed 's#deb https://#deb [signed-by=/usr/share/keyrings/nvidia-container-toolkit-keyring.gpg] https://#g' | \
      tee /etc/apt/sources.list.d/nvidia-container-toolkit.list
      
    apt-get update
    apt-get install -y --allow-change-held-packages \
      nvidia-container-toolkit \
      nvidia-container-toolkit-base \
      libnvidia-container-tools \
      libnvidia-container1
fi

nvidia-ctk runtime configure --runtime=docker
systemctl daemon-reload
systemctl restart containerd docker

# 5. Launch vLLM Inference Container (With Tool Parser & AWQ Quantization)
echo "Starting vLLM container for: $MODEL_ID..."
docker rm -f vllm 2>/dev/null || true
docker run -d \
  --name vllm \
  --restart always \
  --gpus all \
  --ipc=host \
  --network=host \
  -v "$MOUNT_DIR/huggingface:/root/.cache/huggingface" \
  vllm/vllm-openai:latest \
  --model "$MODEL_ID" \
  --quantization awq \
  --tensor-parallel-size 1 \
  --gpu-memory-utilization 0.85 \
  --max-model-len 8192 \
  --port 8000 \
  --enable-auto-tool-choice \
  --tool-call-parser hermes

echo "Waiting for vLLM API to initialize on port 8000..."
until curl -s http://127.0.0.1:8000/v1/models | grep -q "id"; do
    sleep 5
done
echo "vLLM is operational."

# 6. Launch Open-WebUI Container
echo "Starting Open-WebUI container..."
docker rm -f open-webui 2>/dev/null || true
docker run -d \
  --name open-webui \
  --restart always \
  --network=host \
  -v "$MOUNT_DIR/open-webui:/app/backend/data" \
  -e OPENAI_API_BASE_URL="http://127.0.0.1:8000/v1" \
  -e OPENAI_API_KEY="none" \
  ghcr.io/open-webui/open-webui:main

# 7. Local GCS Backup Script
cat <<'EOF' > /usr/local/bin/backup_workspace.sh
#!/bin/bash
set -euo pipefail
DATE_STAMP=$(date +%Y-%m-%d)
BUCKET="$1"

if [ -f /mnt/disks/workspace/open-webui/webui.db ]; then
    sqlite3 /mnt/disks/workspace/open-webui/webui.db ".backup /tmp/webui.db"
    gcloud storage cp /tmp/webui.db "gs://$BUCKET/$DATE_STAMP/chat/webui.db"
    rm -f /tmp/webui.db
fi

if [ -d /mnt/disks/workspace/code ]; then
    gcloud storage rsync -r /mnt/disks/workspace/code "gs://$BUCKET/$DATE_STAMP/code"
fi
EOF

chmod 755 /usr/local/bin/backup_workspace.sh

# 8. Setup 30-Minute Backup Timer & 2-Hour Auto-Shutdown
cat <<EOF > /etc/systemd/system/llm-backup.service
[Unit]
Description=Backup LLM Workspace and Chat History to GCS
[Service]
Type=oneshot
ExecStart=/usr/local/bin/backup_workspace.sh ${BUCKET_NAME}
EOF

cat <<EOF > /etc/systemd/system/llm-backup.timer
[Unit]
Description=Run LLM Backup every 30 minutes
[Timer]
OnBootSec=5min
OnUnitActiveSec=30min
[Install]
WantedBy=timers.target
EOF

systemctl daemon-reload
systemctl enable --now llm-backup.timer

shutdown -h +120 "Auto-shutting down after 2 hours to prevent idle compute costs."
echo "Startup script execution complete."