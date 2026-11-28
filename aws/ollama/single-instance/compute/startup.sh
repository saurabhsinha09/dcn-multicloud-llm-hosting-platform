#!/bin/bash
set -euo pipefail

# 0. Set required environment variables for non-interactive cloud-init
export HOME="/root"
export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"

# Injected by Terraform templatefile
BUCKET_NAME="${BUCKET_NAME}"
MOUNT_DIR="/mnt/disks/workspace"

# Target 150GB secondary EBS volume
DISK_DEV="/dev/nvme2n1"
if [ ! -b "$DISK_DEV" ]; then
    DISK_DEV="/dev/xvdf"
fi

mkdir -p "$MOUNT_DIR"

if ! blkid "$DISK_DEV"; then
    echo "Formatting new EBS volume..."
    mkfs.ext4 -m 0 -E lazy_itable_init=0,lazy_journal_init=0,discard "$DISK_DEV"
fi

mount -o discard,defaults "$DISK_DEV" "$MOUNT_DIR"

# 1. Install System Dependencies
apt-get update && apt-get install -y sqlite3 curl jq unzip ca-certificates gnupg

if ! command -v aws &> /dev/null; then
    curl "https://awscli.amazonaws.com/awscli-exe-linux-x86_64.zip" -o "/tmp/awscliv2.zip"
    unzip -q /tmp/awscliv2.zip -d /tmp
    /tmp/aws/install
    rm -rf /tmp/aws /tmp/awscliv2.zip
fi

if ! command -v docker &> /dev/null; then
    curl -fsSL https://get.docker.com | sh
    systemctl enable --now docker
fi

# 2. Resilient Ollama Installation with 3-Tier Fallback
if ! command -v ollama &> /dev/null; then
    echo "=== Starting Ollama Installation Strategy ==="

    # --- Tier 1: Official installer script via ollama.com ---
    echo "Attempting Tier 1: Official ollama.com installer script..."
    if curl -fsSL --connect-timeout 10 https://ollama.com/install.sh | sh; then
        echo "Tier 1 succeeded: Ollama installed via ollama.com"
    else
        echo "Tier 1 failed (CDN timeout or network error). Proceeding to Tier 2..."

        # --- Tier 2: Direct GitHub Releases API lookup and tarball extraction ---
        echo "Attempting Tier 2: Pulling precompiled binary from GitHub Releases..."
        LATEST_TARBALL_URL=$(curl -fsSL https://api.github.com/repos/ollama/ollama/releases/latest | jq -r '.assets[] | select(.name=="ollama-linux-amd64.tgz") | .browser_download_url')

        if [ -n "$LATEST_TARBALL_URL" ] && [ "$LATEST_TARBALL_URL" != "null" ] && curl -fsSL -L --connect-timeout 15 "$LATEST_TARBALL_URL" -o /tmp/ollama.tgz; then
            tar -C /usr/local -xzf /tmp/ollama.tgz
            rm -f /tmp/ollama.tgz

            id -u ollama &>/dev/null || useradd -r -s /bin/false -U -m -d /usr/share/ollama ollama
            usermod -a -G video,render ollama 2>/dev/null || true

            echo "Tier 2 succeeded: Extracted binary to /usr/local"
        else
            echo "Tier 2 failed (API limit or download issue). Proceeding to Tier 3..."

            # --- Tier 3: Fetch local install.sh from S3 bucket ---
            echo "Attempting Tier 3: Fetching install.sh from S3 bucket..."
            if aws s3 cp "s3://$BUCKET_NAME/scripts/install.sh" /tmp/local_install.sh 2>/dev/null && [ -s /tmp/local_install.sh ]; then
                chmod +x /tmp/local_install.sh
                echo "Running S3-sourced install.sh..."
                /tmp/local_install.sh
                rm -f /tmp/local_install.sh
                echo "Tier 3 succeeded: Ollama installed via S3 script."
            else
                echo "CRITICAL: All three installation methods failed."
                exit 1
            fi
        fi
    fi
fi

# Ensure base systemd unit exists (required if Tier 2 extracted the binary directly)
if [ ! -f /etc/systemd/system/ollama.service ]; then
    cat <<EOF > /etc/systemd/system/ollama.service
[Unit]
Description=Ollama Service
After=network-online.target

[Service]
ExecStart=/usr/local/bin/ollama serve
User=ollama
Group=ollama
Restart=always
RestartSec=3
Environment="PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"

[Install]
WantedBy=default.target
EOF
fi

which ollama && ollama --version

# 3. Prepare Workspaces & Set Permissions
mkdir -p "$MOUNT_DIR/ollama" "$MOUNT_DIR/open-webui" "$MOUNT_DIR/code"
chmod -R 777 "$MOUNT_DIR"
chown -R ollama:ollama "$MOUNT_DIR/ollama" 2>/dev/null || true

# 4. Configure Ollama Systemd Override
mkdir -p /etc/systemd/system/ollama.service.d
cat <<EOF > /etc/systemd/system/ollama.service.d/override.conf
[Service]
Environment="OLLAMA_MODELS=$MOUNT_DIR/ollama"
Environment="OLLAMA_HOST=0.0.0.0:11434"
Environment="OLLAMA_KEEP_ALIVE=-1"
Environment="OLLAMA_LOAD_TIMEOUT=30m"
EOF

systemctl daemon-reload
systemctl enable --now ollama
systemctl restart ollama

echo "Waiting for Ollama daemon to initialize..."
until curl -s http://127.0.0.1:11434/api/tags > /dev/null; do
    sleep 2
done

# 5. Pull Baseline LLM Models
ollama pull qwen2.5-coder:7b
ollama pull qwen2.5:7b

ollama ps

# 6. Launch Open-WebUI Container
until docker info > /dev/null 2>&1; do
    sleep 2
done

docker rm -f open-webui 2>/dev/null || true
docker run -d \
  --network=host \
  -v "$MOUNT_DIR/open-webui:/app/backend/data" \
  -e OLLAMA_BASE_URL="http://127.0.0.1:11434" \
  --name open-webui \
  --restart always \
  ghcr.io/open-webui/open-webui:main

# 7. Install Local S3 Backup Script
cat <<'EOF' > /usr/local/bin/backup_workspace.sh
#!/bin/bash
set -euo pipefail
DATE_STAMP=$(date +%Y-%m-%d)
BUCKET="${BUCKET_NAME}"

if [ -f /mnt/disks/workspace/open-webui/webui.db ]; then
    sqlite3 /mnt/disks/workspace/open-webui/webui.db ".backup /tmp/webui.db"
    aws s3 cp /tmp/webui.db "s3://$BUCKET/$DATE_STAMP/chat/webui.db"
    rm -f /tmp/webui.db
fi

if [ -d /mnt/disks/workspace/code ]; then
    aws s3 sync /mnt/disks/workspace/code "s3://$BUCKET/$DATE_STAMP/code"
fi
EOF

# Inject the Terraform-provided bucket name into the backup script
sed -i "s|\${BUCKET_NAME}|$BUCKET_NAME|g" /usr/local/bin/backup_workspace.sh
chmod 755 /usr/local/bin/backup_workspace.sh

# 8. Setup 30-Minute Periodic Backup Timer & 2-Hour Safety Auto-Shutdown
cat <<EOF > /etc/systemd/system/llm-backup.service
[Unit]
Description=Periodic LLM Workspace Backup to S3
[Service]
Type=oneshot
ExecStart=/usr/local/bin/backup_workspace.sh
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

shutdown -h +120 "Auto-shutting down after 2 hours to prevent idle compute costs."