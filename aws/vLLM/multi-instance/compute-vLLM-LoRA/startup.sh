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
LORA_NAME="${LORA_NAME}"
LORA_FOLDER="${LORA_FOLDER}"
LORA_REPO="${LORA_REPO}"

MOUNT_DIR="/mnt/disks/workspace"

# 1. Reliable EBS NVMe Attachment Polling
echo "Waiting for secondary EBS volume to attach..."
MAX_WAIT=600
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
        echo "ERROR: Timed out after $${MAX_WAIT}s waiting for EBS volume $${TARGET_VOL_ID}."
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

# 2. Prepare Persistent Directories & 4GB Swapfile (Protects g5.xlarge 16GiB RAM)
mkdir -p "$MOUNT_DIR/docker" \
         "$MOUNT_DIR/containerd" \
         "$MOUNT_DIR/huggingface" \
         "$MOUNT_DIR/adapters/$LORA_FOLDER" \
         "$MOUNT_DIR/open-webui" \
         "$MOUNT_DIR/code"

chmod 755 "$MOUNT_DIR" \
    "$MOUNT_DIR/docker" \
    "$MOUNT_DIR/containerd" \
    "$MOUNT_DIR/huggingface" \
    "$MOUNT_DIR/adapters"
chmod 777 "$MOUNT_DIR/open-webui" "$MOUNT_DIR/code"
chown -R ubuntu:ubuntu "$MOUNT_DIR/adapters"

if [ ! -f "$MOUNT_DIR/swapfile" ]; then
    fallocate -l 4G "$MOUNT_DIR/swapfile"
    chmod 600 "$MOUNT_DIR/swapfile"
    mkswap "$MOUNT_DIR/swapfile"
fi
swapon "$MOUNT_DIR/swapfile" 2>/dev/null || true

apt-get update && apt-get install -y jq sqlite3 curl

# 3. Bind-Mount Container Runtimes to Prevent Root Volume Exhaustion
systemctl stop docker containerd 2>/dev/null || true
mkdir -p /var/lib/docker /var/lib/containerd

if ! mountpoint -q /var/lib/containerd; then
    mount --bind "$MOUNT_DIR/containerd" /var/lib/containerd
fi

if ! mountpoint -q /var/lib/docker; then
    mount --bind "$MOUNT_DIR/docker" /var/lib/docker
fi

nvidia-ctk runtime configure --runtime=docker 2>/dev/null || true
systemctl daemon-reload
systemctl restart containerd docker

# 4. Download Node-Specific LoRA Adapter Files (Idempotent)
ADAPTER_HOST_DIR="$MOUNT_DIR/adapters/$LORA_FOLDER"

if [ ! -f "$ADAPTER_HOST_DIR/adapter_config.json" ]; then
    echo "Downloading adapter_config.json from $LORA_REPO..."
    curl -fL -o "$ADAPTER_HOST_DIR/adapter_config.json" \
      "https://huggingface.co/$LORA_REPO/resolve/main/adapter_config.json"
fi

if [ ! -f "$ADAPTER_HOST_DIR/adapter_model.safetensors" ]; then
    echo "Downloading adapter_model.safetensors from $LORA_REPO..."
    curl -fL -o "$ADAPTER_HOST_DIR/adapter_model.safetensors" \
      "https://huggingface.co/$LORA_REPO/resolve/main/adapter_model.safetensors"
fi

chown -R ubuntu:ubuntu "$MOUNT_DIR/adapters"
chmod -R u+rwX,go+rX "$MOUNT_DIR/adapters"

# 5. Launch vLLM Container with Dynamic Multi-LoRA Support
VLLM_ARGS=(
    --model "$MODEL_ID"
    --quantization awq
    --safetensors-load-strategy=prefetch
    --tensor-parallel-size 1
    --enable-lora
    --max-loras 2
    --max-lora-rank 32
    --gpu-memory-utilization 0.85
    --max-model-len 16384
    --port 8000
    --enable-auto-tool-choice
    --tool-call-parser hermes
)

if docker container inspect vllm >/dev/null 2>&1; then
    VLLM_STATUS=$(docker inspect --format='{{.State.Status}}' vllm)
    EXISTING_VLLM_ARGS=$(docker inspect --format='{{range .Config.Cmd}}{{println .}}{{end}}' vllm)
    EXISTING_LORA_ENV=$(docker inspect --format='{{range .Config.Env}}{{println .}}{{end}}' vllm | grep -Fx 'VLLM_ALLOW_RUNTIME_LORA_UPDATING=True' || true)
    EXPECTED_VLLM_ARGS=$(printf '%s\n' "$${VLLM_ARGS[@]}")

    if [[ "$EXISTING_VLLM_ARGS" != "$EXPECTED_VLLM_ARGS" || "$EXISTING_LORA_ENV" != "VLLM_ALLOW_RUNTIME_LORA_UPDATING=True" ]]; then
        echo "Existing vLLM container configuration differs from the requested LoRA configuration; replacing it."
        docker rm -f vllm
    elif [[ "$VLLM_STATUS" != "running" ]]; then
        echo "ERROR: Existing vLLM container is '$VLLM_STATUS'. Inspect its logs and remove it explicitly before rerunning." >&2
        docker logs --tail 100 vllm
        exit 1
    else
        echo "Existing LoRA-enabled vLLM container matches the requested configuration; leaving it in place."
    fi
fi

if ! docker container inspect vllm >/dev/null 2>&1; then
    echo "Starting LoRA-enabled vLLM container for: $MODEL_ID on Node $NODE_INDEX..."
    docker run -d \
      --name vllm \
      --restart always \
      --gpus all \
      --ipc=host \
      --network=host \
      -v "$MOUNT_DIR/huggingface:/root/.cache/huggingface" \
      -v "$MOUNT_DIR/adapters:/adapters" \
      -e VLLM_ALLOW_RUNTIME_LORA_UPDATING=True \
      vllm/vllm-openai:latest \
      "$${VLLM_ARGS[@]}"
fi

echo "Waiting for vLLM API to initialize on port 8000..."
API_STARTUP_DEADLINE=$((SECONDS + 3600))
while ! curl -fsS --max-time 5 http://127.0.0.1:8000/v1/models 2>/dev/null |
    jq -e '.data | type == "array" and length > 0' >/dev/null 2>&1; do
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
echo "vLLM is operational on Node $NODE_INDEX."

# 6. Hot-Load the Node-Specific LoRA Adapter via REST API
echo "Registering LoRA adapter '$LORA_NAME' from /adapters/$LORA_FOLDER..."
if ! curl -fsS http://127.0.0.1:8000/v1/models |
    jq -e --arg name "$LORA_NAME" '.data | any(.id == $name)' >/dev/null; then
    curl -fsS -X POST http://127.0.0.1:8000/v1/load_lora_adapter \
      -H "Content-Type: application/json" \
      -d "{\"lora_name\": \"$LORA_NAME\", \"lora_path\": \"/adapters/$LORA_FOLDER\"}"
fi

if ! curl -fsS http://127.0.0.1:8000/v1/models |
    jq -e --arg name "$LORA_NAME" '.data | any(.id == $name)' >/dev/null; then
    echo "ERROR: LoRA adapter '$LORA_NAME' was not registered by vLLM." >&2
    exit 1
fi

# 7. Launch Open-WebUI Only on Primary Node (NODE_INDEX == 0) for ALB Routing
if [ "$NODE_INDEX" -eq 0 ]; then
    if docker container inspect open-webui >/dev/null 2>&1; then
        OPEN_WEBUI_STATUS=$(docker inspect --format='{{.State.Status}}' open-webui)
        if [[ "$OPEN_WEBUI_STATUS" != "running" ]]; then
            echo "ERROR: Existing Open-WebUI container is '$OPEN_WEBUI_STATUS'. Inspect its logs and remove it explicitly before rerunning." >&2
            docker logs --tail 100 open-webui
            exit 1
        fi
        echo "Existing Open-WebUI container is running; leaving it in place."
    else
        echo "Starting Open-WebUI container on Primary Node..."
        docker run -d \
          --name open-webui \
          --restart always \
          --network=host \
          -v "$MOUNT_DIR/open-webui:/app/backend/data" \
          -e OPENAI_API_BASE_URL="http://127.0.0.1:8000/v1" \
          -e OPENAI_API_KEY="none" \
          ghcr.io/open-webui/open-webui:main
    fi
fi

# 8. Node-Scoped S3 Backup Script (No curly braces inside heredoc for Terraform compatibility)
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

# 9. S3 Backup Timer & 4-Hour Safety Shutdown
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
echo "Startup script execution complete on Node $NODE_INDEX."