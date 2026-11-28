#!/bin/bash
set -euo pipefail

export DEBIAN_FRONTEND=noninteractive
export HOME="/root"
export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"

# Terraform templatefile() variables
BUCKET_NAME="${BUCKET_NAME}"
MODEL_ID="${MODEL_ID}"
TARGET_VOL_ID="${VOLUME_ID}"
NODE_INDEX="${NODE_INDEX}"
CUSTOM_ALIAS="${CUSTOM_ALIAS}"
CUSTOM_URL="${CUSTOM_URL}"
IS_QWEN_GGUF="${IS_QWEN_GGUF}"

MOUNT_DIR="/mnt/disks/workspace"

# 1. Reliable EBS NVMe Attachment Polling (300s timeout for Terraform volume attachment)
echo "Waiting for secondary EBS volume to attach..."
MAX_WAIT=300
COUNTER=0
DISK_DEV=""

while [ -z "$DISK_DEV" ]; do
    if command -v /sbin/ebsnvme-id &>/dev/null; then
        for dev in /dev/nvme*n1; do
            if [ -b "$dev" ]; then
                vol_id=$(/sbin/ebsnvme-id "$dev" 2>/dev/null | grep -i "Volume ID" | awk '{print $3}' | tr -d '-' || true)
                if [[ "$vol_id" == *"$TARGET_VOL_ID"* ]]; then
                    DISK_DEV="$dev"
                    break
                fi
            fi
        done
    fi

    if [ -z "$DISK_DEV" ]; then
        for dev in $(lsblk -dn -o NAME,SIZE | grep -E "150G" | awk '{print $1}'); do
            if [ -b "/dev/$dev" ]; then
                DISK_DEV="/dev/$dev"
                break
            fi
        done
    fi

    if [ -z "$DISK_DEV" ] && [ -b "/dev/xvdf" ]; then
        DISK_DEV="/dev/xvdf"
    fi

    if [ -n "$DISK_DEV" ]; then
        echo "Found EBS volume at: $DISK_DEV"
        break
    fi

    sleep 3
    COUNTER=$((COUNTER + 3))
    if [ "$COUNTER" -ge "$MAX_WAIT" ]; then
        echo "ERROR: Timed out waiting for secondary volume."
        lsblk
        exit 1
    fi
done

mkdir -p "$MOUNT_DIR"

if ! blkid "$DISK_DEV"; then
    echo "Formatting new EBS volume as ext4..."
    mkfs.ext4 -m 0 -E lazy_itable_init=0,lazy_journal_init=0,discard "$DISK_DEV"
fi

if ! mountpoint -q "$MOUNT_DIR"; then
    mount -o discard,defaults "$DISK_DEV" "$MOUNT_DIR"
fi

# 2. Prepare Persistent Storage & 4GB Swapfile (Protects g5.xlarge 16GiB RAM)
mkdir -p "$MOUNT_DIR/ollama" \
         "$MOUNT_DIR/gguf" \
         "$MOUNT_DIR/open-webui" \
         "$MOUNT_DIR/code"

chmod -R 777 "$MOUNT_DIR"

if [ ! -f "$MOUNT_DIR/swapfile" ]; then
    fallocate -l 4G "$MOUNT_DIR/swapfile"
    chmod 600 "$MOUNT_DIR/swapfile"
    mkswap "$MOUNT_DIR/swapfile"
fi
swapon "$MOUNT_DIR/swapfile" 2>/dev/null || true

apt-get update && apt-get install -y jq sqlite3 curl zstd

# 3. Install Ollama & Bind to All Interfaces on EBS Storage
if ! command -v ollama &>/dev/null; then
    curl -fsSL https://ollama.com/install.sh | sh
fi

chown -R ollama:ollama "$MOUNT_DIR/ollama" 2>/dev/null || true

mkdir -p /etc/systemd/system/ollama.service.d
cat <<EOF > /etc/systemd/system/ollama.service.d/override.conf
[Service]
Environment="OLLAMA_MODELS=$MOUNT_DIR/ollama"
Environment="OLLAMA_HOST=0.0.0.0:11434"
Environment="OLLAMA_CONTEXT_LENGTH=32768"
Environment="OLLAMA_KEEP_ALIVE=-1"
Environment="OLLAMA_FLASH_ATTENTION=1"
EOF

systemctl daemon-reload
systemctl enable --now ollama
systemctl restart ollama

echo "Waiting for Ollama API to respond on port 11434..."
until curl -s http://127.0.0.1:11434/api/tags >/dev/null; do
    sleep 2
done
echo "Ollama service is UP on Node $NODE_INDEX."

# 4. Pull Registry Base Model (If Configured)
if [ -n "$MODEL_ID" ]; then
    echo "Pulling registry model: $MODEL_ID..."
    ollama pull "$MODEL_ID"
fi

# 5. Download & Register GGUF Model via Modelfile (Idempotent)
if [ -n "$CUSTOM_ALIAS" ] && [ -n "$CUSTOM_URL" ]; then
    GGUF_FILE="$MOUNT_DIR/gguf/$CUSTOM_ALIAS.gguf"
    MODELFILE_PATH="$MOUNT_DIR/gguf/Modelfile.$CUSTOM_ALIAS"

    if [ ! -f "$GGUF_FILE" ]; then
        echo "Downloading GGUF model for $CUSTOM_ALIAS..."
        curl -fL -o "$GGUF_FILE" "$CUSTOM_URL"
    fi

    cat <<EOF > "$MODELFILE_PATH"
FROM $GGUF_FILE
PARAMETER num_ctx 32768
EOF

    if [ "$IS_QWEN_GGUF" = "true" ]; then
        cat <<EOF >> "$MODELFILE_PATH"
PARAMETER stop "<|im_start|>"
PARAMETER stop "<|im_end|>"
EOF
    fi

    echo "Creating custom Ollama model '$CUSTOM_ALIAS'..."
    ollama create "$CUSTOM_ALIAS" -f "$MODELFILE_PATH"
fi

# 6. Launch Open-WebUI Only on Primary Node (NODE_INDEX == 0)
if [ "$NODE_INDEX" -eq 0 ]; then
    echo "Starting Open-WebUI container on Primary Node..."
    docker rm -f open-webui 2>/dev/null || true
    docker run -d \
      --name open-webui \
      --restart always \
      --network=host \
      -v "$MOUNT_DIR/open-webui:/app/backend/data" \
      -e OLLAMA_BASE_URL="http://127.0.0.1:11434" \
      ghcr.io/open-webui/open-webui:main
fi

# 7. Node-Scoped S3 Backup Script (No curly braces inside heredoc for Terraform compatibility)
cat <<'EOF' > /usr/local/bin/backup_workspace.sh
#!/bin/bash
set -euo pipefail
DATE_STAMP=$(date +%Y-%m-%d)
BUCKET="$1"
NODE="$2"

if [ -f /mnt/disks/workspace/open-webui/webui.db ]; then
    sqlite3 /mnt/disks/workspace/open-webui/webui.db ".backup /tmp/webui.db"
    aws s3 cp /tmp/webui.db "s3://$BUCKET/$DATE_STAMP/$NODE/chat/webui.db"
    rm -f /tmp/webui.db
fi

if [ -d /mnt/disks/workspace/code ]; then
    aws s3 sync /mnt/disks/workspace/code "s3://$BUCKET/$DATE_STAMP/$NODE/code"
fi
EOF

chmod 755 /usr/local/bin/backup_workspace.sh

# 8. S3 Backup Timer & 4-Hour Safety Shutdown
cat <<EOF > /etc/systemd/system/llm-backup.service
[Unit]
Description=Periodic LLM Workspace Backup to S3
[Service]
Type=oneshot
ExecStart=/usr/local/bin/backup_workspace.sh ${BUCKET_NAME} node-${NODE_INDEX}
EOF

cat <<EOF > /etc/systemd/system/llm-backup.timer
[Unit]
Description=Run S3 Backup every 30 minutes
[Timer]
OnBootSec=5min
OnUnitActiveSec=30min
[Install]
WantedBy=timers.target
EOF

systemctl daemon-reload
systemctl enable --now llm-backup.timer

shutdown -h +240 "Auto-shutting down after 4 hours to prevent idle compute costs."
echo "Ollama startup complete on Node $NODE_INDEX."