#!/bin/bash
set -euo pipefail

ZONE=${1:-"asia-south1-c"}
INSTANCE_NAME="llm-gpu-combined"
DISK_NAME="llm-model-cache-disk"
GCP_SSH_USERNAME="${GCP_SSH_USERNAME:?Set GCP_SSH_USERNAME to your Google Cloud SSH username}"
SSH_KEY_PATH="${SSH_KEY_PATH:?Set SSH_KEY_PATH to your SSH private-key file}"
PROJECT_ID="${PROJECT_ID:?Set PROJECT_ID to your Google Cloud project ID}"
MY_IP="${MY_IP:?Set MY_IP to your public IP in CIDR notation}"

BUCKET_NAME=$(terraform output -raw bucket_name 2>/dev/null || echo "${BUCKET_NAME:-}")
PUBLIC_IP=$(terraform output -raw public_ip 2>/dev/null || echo "${PUBLIC_IP:-}")

DATE_STAMP=$(date +%Y-%m-%d)
TIMESTAMP=$(date +%Y%m%d-%H%M%S)
NEW_SNAPSHOT_NAME="llm-model-cache-${TIMESTAMP}"

echo "=== Step 1: Triggering GCS Workspace Backup via SSH ==="
ssh -o StrictHostKeyChecking=no -i "$SSH_KEY_PATH" "${GCP_SSH_USERNAME}@${PUBLIC_IP}" "sudo /usr/local/bin/backup_workspace.sh"

echo "=== Step 2: Verifying GCS Backup Artifacts ==="
if gcloud storage ls "gs://${BUCKET_NAME}/${DATE_STAMP}/" > /dev/null 2>&1; then
    echo "GCS Backup verified successfully at gs://${BUCKET_NAME}/${DATE_STAMP}/"
else
    echo "CRITICAL ERROR: GCS Backup verification failed! Aborting teardown."
    exit 1
fi

echo "=== Step 3: Creating GCP Disk Snapshot ($NEW_SNAPSHOT_NAME) ==="
gcloud compute snapshots create "$NEW_SNAPSHOT_NAME" \
  --source-disk="$DISK_NAME" \
  --source-disk-zone="$ZONE" \
  --description="Model cache snapshot created at $TIMESTAMP"

# Update/Reassign the alias snapshot name for seamless Terraform re-hydration
gcloud compute snapshots delete "llm-model-cache-latest" --quiet 2>/dev/null || true
gcloud compute snapshots create "llm-model-cache-latest" \
  --source-disk="$DISK_NAME" \
  --source-disk-zone="$ZONE" \
  --description="Latest pointer snapshot for Terraform restoration"

echo "=== Step 4: Pruning Older Snapshots (Keeping Latest 2) ==="
OLD_SNAPSHOTS=$(gcloud compute snapshots list \
  --filter="name ~ ^llm-model-cache-[0-9]" \
  --sort-by="~creationTimestamp" \
  --format="value(name)" | tail -n +3 || true)

for SNAP in $OLD_SNAPSHOTS; do
    if [ -n "$SNAP" ]; then
        echo "Deleting old snapshot: $SNAP"
        gcloud compute snapshots delete "$SNAP" --quiet || true
    fi
done

echo "=== Step 5: Destroying Infrastructure via Terraform ==="
terraform destroy \
  -var="project_id=${PROJECT_ID}" \
  -var="bucket_name=${BUCKET_NAME}" \
  -var="zone=${ZONE}" \
  -var="my_ip=${MY_IP}" \
  -var="ssh_username=${GCP_SSH_USERNAME}" \
  -auto-approve