#!/bin/bash
set -euo pipefail

# 0. Execution Environment
export DEBIAN_FRONTEND=noninteractive
export HOME="/root"
export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"

BUCKET_NAME="${BUCKET_NAME}"
MODEL_ID="${MODEL_ID}"
TARGET_VOL_ID="${VOLUME_ID}"
MOUNT_DIR="/mnt/disks/workspace"

# 1. Reliable EBS NVMe Attachment Polling
echo "Waiting for secondary EBS volume to attach..."
MAX_WAIT=120
COUNTER=0
DISK_DEV=""

while [ -z "$DISK_DEV" ]; do
    # Method A: Match via AWS ebsnvme-id if available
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

    # Method B: Fallback to checking unpartitioned 150GB disk
    if [ -z "$DISK_DEV" ]; then
        for dev in $(lsblk -dn -o NAME,SIZE | grep -E "150G" | awk '{print $1}'); do
            if [ -b "/dev/$dev" ]; then
                DISK_DEV="/dev/$dev"
                break
            fi
        done
    fi

    # Method C: Direct symlink checks
    if [ -z "$DISK_DEV" ]; then
        if [ -b "/dev/xvdf" ]; then
            DISK_DEV="/dev/xvdf"
        fi
    fi

    if [ -n "$DISK_DEV" ]; then
        echo "Found EBS volume at: $DISK_DEV"
        break
    fi

    sleep 3
    COUNTER=$((COUNTER + 3))
    if [ "$COUNTER" -ge "$MAX_WAIT" ]; then
        echo "ERROR: Timed out waiting for secondary volume. Block devices:"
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
    echo "Mounting $DISK_DEV to $MOUNT_DIR..."
    mount -o discard,defaults "$DISK_DEV" "$MOUNT_DIR"
fi

# 2. Prepare Persistent Storage & Prevent Root Volume Exhaustion
mkdir -p "$MOUNT_DIR/docker" \
         "$MOUNT_DIR/containerd" \
         "$MOUNT_DIR/huggingface" \
         "$MOUNT_DIR/adapters" \
         "$MOUNT_DIR/open-webui" \
         "$MOUNT_DIR/code"

chmod 755 "$MOUNT_DIR" \
    "$MOUNT_DIR/docker" \
    "$MOUNT_DIR/containerd" \
    "$MOUNT_DIR/huggingface" \
    "$MOUNT_DIR/adapters"
chmod 777 "$MOUNT_DIR/open-webui" "$MOUNT_DIR/code"
chown -R ubuntu:ubuntu "$MOUNT_DIR/adapters"

# Install core CLI tools
apt-get update && apt-get install -y jq sqlite3 curl

# 3. Bind-Mount Docker & containerd to Persistent Disk
systemctl stop docker containerd 2>/dev/null || true

mkdir -p /var/lib/docker /var/lib/containerd

if ! mountpoint -q /var/lib/containerd; then
    mount --bind "$MOUNT_DIR/containerd" /var/lib/containerd
fi

if ! mountpoint -q /var/lib/docker; then
    mount --bind "$MOUNT_DIR/docker" /var/lib/docker
fi

# Configure and restart Docker with NVIDIA Container Toolkit (pre-baked in DLAMI)
nvidia-ctk runtime configure --runtime=docker 2>/dev/null || true
systemctl daemon-reload
systemctl restart containerd docker

# 4. Launch vLLM Container (AWQ Quantized with Tool Calling)
VLLM_ARGS=(
    --model "$MODEL_ID"
    --quantization awq
    --safetensors-load-strategy=prefetch
    --tensor-parallel-size 1
    --gpu-memory-utilization 0.85
    --max-model-len 8192
    --port 8000
    --enable-auto-tool-choice
    --tool-call-parser hermes
)

if docker container inspect vllm >/dev/null 2>&1; then
    VLLM_STATUS=$(docker inspect --format='{{.State.Status}}' vllm)
    EXISTING_VLLM_ARGS=$(docker inspect --format='{{range .Config.Cmd}}{{println .}}{{end}}' vllm)
    EXPECTED_VLLM_ARGS=$(printf '%s\n' "$${VLLM_ARGS[@]}")

    if [[ "$EXISTING_VLLM_ARGS" != "$EXPECTED_VLLM_ARGS" ]]; then
        echo "Existing vLLM container arguments differ from the requested configuration; replacing it."
        docker rm -f vllm
    elif [[ "$VLLM_STATUS" != "running" ]]; then
        echo "ERROR: Existing vLLM container is '$VLLM_STATUS'. Inspect its logs and remove it explicitly before rerunning." >&2
        docker logs --tail 100 vllm
        exit 1
    else
        echo "Existing vLLM container matches the requested configuration; leaving it in place."
    fi
fi

if ! docker container inspect vllm >/dev/null 2>&1; then
    echo "Starting vLLM container for: $MODEL_ID..."
    docker run -d \
      --name vllm \
      --restart always \
      --gpus all \
      --ipc=host \
      --network=host \
      -v "$MOUNT_DIR/huggingface:/root/.cache/huggingface" \
      vllm/vllm-openai:latest \
      "$${VLLM_ARGS[@]}"
fi

echo "Waiting for vLLM API to initialize on port 8000..."
API_STARTUP_DEADLINE=$((SECONDS + 3600))
while ! curl -fsS -o /dev/null http://127.0.0.1:8000/v1/models 2>/dev/null; do
    if ! docker container inspect vllm >/dev/null 2>&1; then
        echo "ERROR: vLLM container disappeared before the API became ready." >&2
        exit 1
    fi

    VLLM_STATUS=$(docker inspect --format='{{.State.Status}}' vllm)
    if [[ "$VLLM_STATUS" != "running" ]]; then
        echo "ERROR: vLLM container entered '$VLLM_STATUS' state before the API became ready." >&2
        docker logs --tail 100 vllm
        exit 1
    fi

    if (( SECONDS >= API_STARTUP_DEADLINE )); then
        echo "ERROR: vLLM API did not become ready within 3600 seconds." >&2
        docker logs --tail 100 vllm
        exit 1
    fi

    sleep 5
done
echo "vLLM is operational."

# 5. Launch Open-WebUI Container
if docker container inspect open-webui >/dev/null 2>&1; then
    OPEN_WEBUI_STATUS=$(docker inspect --format='{{.State.Status}}' open-webui)
    if [[ "$OPEN_WEBUI_STATUS" != "running" ]]; then
        echo "ERROR: Existing Open-WebUI container is '$OPEN_WEBUI_STATUS'. Inspect its logs and remove it explicitly before rerunning." >&2
        docker logs --tail 100 open-webui
        exit 1
    fi
    echo "Existing Open-WebUI container is running; leaving it in place."
else
    echo "Starting Open-WebUI container..."
    docker run -d \
      --name open-webui \
      --restart always \
      --network=host \
      -v "$MOUNT_DIR/open-webui:/app/backend/data" \
      -e OPENAI_API_BASE_URL="http://127.0.0.1:8000/v1" \
      -e OPENAI_API_KEY="none" \
      ghcr.io/open-webui/open-webui:main
fi

# 6. Local S3 Backup Script
cat <<'EOF' > /usr/local/bin/backup_workspace.sh
#!/bin/bash
set -euo pipefail
DATE_STAMP=$(date +%Y-%m-%d)
BUCKET="$1"

if [ -f /mnt/disks/workspace/open-webui/webui.db ]; then
    sqlite3 /mnt/disks/workspace/open-webui/webui.db ".backup /tmp/webui.db"
    aws s3 cp /tmp/webui.db "s3://$BUCKET/$DATE_STAMP/chat/webui.db"
    rm -f /tmp/webui.db
fi

if [ -d /mnt/disks/workspace/code ]; then
    aws s3 sync /mnt/disks/workspace/code "s3://$BUCKET/$DATE_STAMP/code"
fi
EOF

chmod 755 /usr/local/bin/backup_workspace.sh

# 7. S3 Backup Timer & 4-Hour Safety Shutdown
cat <<EOF > /etc/systemd/system/llm-backup.service
[Unit]
Description=Periodic LLM Workspace Backup to S3
[Service]
Type=oneshot
ExecStart=/usr/local/bin/backup_workspace.sh ${BUCKET_NAME}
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
echo "Startup script execution complete."