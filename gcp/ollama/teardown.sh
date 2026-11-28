#!/bin/bash
set -euo pipefail

COMPUTE_DIR="./compute"
ZONE="${ZONE:-asia-south1-c}"
DISK_NAME="${DISK_NAME:-llm-model-cache-disk}"
INSTANCE_NAME="${INSTANCE_NAME:-llm-gpu-workspace}"
GCP_USER="${GCP_SSH_USERNAME:?Set GCP_SSH_USERNAME to your Google Cloud SSH username}"
PROJECT_ID="${PROJECT_ID:?Set PROJECT_ID to your Google Cloud project ID}"
BUCKET_NAME="${BUCKET_NAME:?Set BUCKET_NAME to your GCS backup bucket}"
CHECKPOINT_FILE="$(pwd)/.teardown_checkpoint"

# Resolve SSH private key path (defaults to ~/.ssh/id_rsa)
SSH_PRIVATE_KEY_PATH="${SSH_PRIVATE_KEY_PATH:-$HOME/.ssh/id_rsa}"
DATE_STAMP=$(date +%Y-%m-%d)
TIMESTAMP=$(date +%Y%m%d-%H%M%S)

echo " GCP_USER = $GCP_USER"
echo " SSH_PRIVATE_KEY_PATH = $SSH_PRIVATE_KEY_PATH"

# Helper function to persist execution checkpoints
save_checkpoint() {
    local key="$1"
    local value="$2"
    echo "${key}=\"${value}\"" >> "$CHECKPOINT_FILE"
}

# Load existing checkpoint if re-executing
if [ -f "$CHECKPOINT_FILE" ]; then
    echo "Found existing checkpoint file ($CHECKPOINT_FILE). Resuming previous teardown session..."
    # shellcheck disable=SC1090
    source "$CHECKPOINT_FILE"
fi

# ==============================================================================
# Step 1: Extract Infrastructure Metadata & Live Public IP from GCP
# ==============================================================================
if [ "${STEP_1_DONE:-false}" != "true" ]; then
    echo "=== Step 1: Extracting outputs and querying live GCP state ==="
    cd "$COMPUTE_DIR"
    STATE_JSON=$(terraform state pull 2>/dev/null || echo "{}")
    cd ..

    # Extract bucket name and instance name from Terraform state
    EXTRACTED_BUCKET=$(echo "$STATE_JSON" | jq -r '(.outputs.bucket_name.value // empty)')
    EXTRACTED_INSTANCE=$(echo "$STATE_JSON" | jq -r '(.resources[]? | select(.type=="google_compute_instance") | .instances[0].attributes.name) // empty')
    EXTRACTED_ZONE=$(echo "$STATE_JSON" | jq -r '(.resources[]? | select(.type=="google_compute_instance") | .instances[0].attributes.zone) // empty')
    EXTRACTED_DISK=$(echo "$STATE_JSON" | jq -r '(.resources[]? | select(.type=="google_compute_disk") | .instances[0].attributes.name) // empty')

    BUCKET_NAME="${EXTRACTED_BUCKET:-$BUCKET_NAME}"
    INSTANCE_NAME="${EXTRACTED_INSTANCE:-$INSTANCE_NAME}"
    ZONE="${EXTRACTED_ZONE:-$ZONE}"
    DISK_NAME="${EXTRACTED_DISK:-$DISK_NAME}"

    # Query GCP Compute Engine directly for live power status and current ephemeral NAT IP
    INSTANCE_INFO=$(gcloud compute instances describe "$INSTANCE_NAME" \
        --zone="$ZONE" \
        --format="json(status,networkInterfaces[0].accessConfigs[0].natIP)" 2>/dev/null || echo "{}")

    INSTANCE_STATE=$(echo "$INSTANCE_INFO" | jq -r '.status // "TERMINATED"')
    LIVE_PUBLIC_IP=$(echo "$INSTANCE_INFO" | jq -r '.networkInterfaces[0].accessConfigs[0].natIP // empty')

    save_checkpoint "INSTANCE_NAME" "$INSTANCE_NAME"
    save_checkpoint "INSTANCE_STATE" "$INSTANCE_STATE"
    save_checkpoint "LIVE_PUBLIC_IP" "$LIVE_PUBLIC_IP"
    save_checkpoint "BUCKET_NAME" "$BUCKET_NAME"
    save_checkpoint "ZONE" "$ZONE"
    save_checkpoint "DISK_NAME" "$DISK_NAME"
    save_checkpoint "STEP_1_DONE" "true"
else
    echo "=== Step 1: Already completed. Using checkpointed values ==="
fi

echo "Instance Name:  ${INSTANCE_NAME}"
echo "Power State:    ${INSTANCE_STATE}"
echo "Live Public IP: ${LIVE_PUBLIC_IP:-None}"
echo "Persistent Disk:${DISK_NAME}"
echo "Backup Bucket:  ${BUCKET_NAME:-None}"
echo "Compute Zone:   ${ZONE}"

# ==============================================================================
# Step 2: Trigger Workspace Backup via SSH (if instance is running)
# ==============================================================================
if [ "${STEP_2_DONE:-false}" != "true" ]; then
    echo "=== Step 2: Evaluating Workspace GCS Backup ==="
    if [ "$INSTANCE_STATE" == "TERMINATED" ] || [ "$INSTANCE_STATE" == "STOPPED" ]; then
        echo "Instance is stopped/terminated. Workspace state was captured by scheduled timer."
        echo "Skipping SSH backup and advancing directly to disk snapshot."
        save_checkpoint "STEP_2_DONE" "true"
    elif [ "$INSTANCE_STATE" == "RUNNING" ] && [ -n "$LIVE_PUBLIC_IP" ]; then
        echo "Instance is running. Connecting via SSH to $LIVE_PUBLIC_IP..."
        ssh -i "$SSH_PRIVATE_KEY_PATH" -o StrictHostKeyChecking=no -o ConnectTimeout=15 "${GCP_USER}@${LIVE_PUBLIC_IP}" \
            "sudo /usr/local/bin/backup_workspace.sh && sync"

        # Verify GCS backup if bucket name is configured
        if [ -n "$BUCKET_NAME" ]; then
            echo "Verifying backup artifacts in GCS..."
            if gcloud storage ls "gs://${BUCKET_NAME}/${DATE_STAMP}/" > /dev/null 2>&1; then
                echo "GCS Backup verified at gs://${BUCKET_NAME}/${DATE_STAMP}/"
            else
                echo "Warning: Backup verification returned non-zero. Disk snapshot will preserve data."
            fi
        fi

        save_checkpoint "STEP_2_DONE" "true"
        echo "Backup completed and filesystem cache flushed to persistent disk."
    else
        echo "Instance status is '$INSTANCE_STATE' with no accessible IP. Proceeding to snapshot."
        save_checkpoint "STEP_2_DONE" "true"
    fi
else
    echo "=== Step 2: Already completed. Skipping GCS backup ==="
fi

# ==============================================================================
# Step 3: Resilient Disk Snapshot Creation & Progress Poller
# ==============================================================================
if [ "${STEP_3_DONE:-false}" != "true" ]; then
    echo "=== Step 3: Creating or Resuming GCP Disk Snapshot ==="

    SNAPSHOT_NAME="${ACTIVE_SNAPSHOT_NAME:-}"

    # Check if a snapshot for this disk is already actively creating/uploading on GCP
    if [ -z "$SNAPSHOT_NAME" ]; then
        IN_PROGRESS_SNAP=$(gcloud compute snapshots list \
            --filter="sourceDisk~${DISK_NAME} AND status=(CREATING OR UPLOADING)" \
            --sort-by="~creationTimestamp" \
            --format="value(name)" | head -n 1 || true)

        if [ -n "$IN_PROGRESS_SNAP" ]; then
            SNAPSHOT_NAME="$IN_PROGRESS_SNAP"
            echo "Attached to existing in-flight snapshot: $SNAPSHOT_NAME"
        fi
    fi

    # Trigger new async snapshot if none is currently pending
    if [ -z "$SNAPSHOT_NAME" ]; then
        SNAPSHOT_NAME="llm-model-cache-${TIMESTAMP}"
        echo "Initiating snapshot '$SNAPSHOT_NAME' for disk '$DISK_NAME'..."
        gcloud compute snapshots create "$SNAPSHOT_NAME" \
            --source-disk="$DISK_NAME" \
            --source-disk-zone="$ZONE" \
            --description="Model cache snapshot $TIMESTAMP" \
            --async
        echo "Snapshot requested: $SNAPSHOT_NAME"
    fi

    save_checkpoint "ACTIVE_SNAPSHOT_NAME" "$SNAPSHOT_NAME"

    # Polling loop with transient error tolerance
    echo "Monitoring snapshot $SNAPSHOT_NAME until READY..."
    FAIL_COUNT=0
    MAX_FAILS=5

    while true; do
        SNAP_STATUS=$(gcloud compute snapshots describe "$SNAPSHOT_NAME" \
            --format="value(status)" 2>/dev/null || echo "")

        if [ "$SNAP_STATUS" == "READY" ]; then
            echo "Snapshot $SNAPSHOT_NAME is completed (READY)."
            save_checkpoint "STEP_3_DONE" "true"
            break
        elif [ "$SNAP_STATUS" == "FAILED" ]; then
            echo "CRITICAL: Snapshot creation failed in GCP."
            exit 1
        elif [ "$SNAP_STATUS" == "CREATING" ] || [ "$SNAP_STATUS" == "UPLOADING" ]; then
            echo "Snapshot status: ${SNAP_STATUS}. Re-checking in 15s..."
            FAIL_COUNT=0
            sleep 15
        else
            FAIL_COUNT=$((FAIL_COUNT + 1))
            echo "Warning: gcloud query failed or returned empty (attempt ${FAIL_COUNT}/${MAX_FAILS}). Retrying in 10s..."
            if [ "$FAIL_COUNT" -ge "$MAX_FAILS" ]; then
                echo "CRITICAL: Exceeded maximum API retry attempts. Re-run script to resume."
                exit 1
            fi
            sleep 10
        fi
    done

    # Re-point the alias snapshot pointer for seamless Terraform re-hydration
    echo "Updating pointer snapshot 'llm-model-cache-latest'..."
    gcloud compute snapshots delete "llm-model-cache-latest" --quiet 2>/dev/null || true
    gcloud compute snapshots create "llm-model-cache-latest" \
        --source-disk="$DISK_NAME" \
        --source-disk-zone="$ZONE" \
        --description="Latest pointer snapshot for Terraform restoration" \
        --quiet
else
    echo "=== Step 3: Already completed. Snapshot verified ==="
fi

# ==============================================================================
# Step 4: Snapshot Pruning (Retain Latest 2 Timestamped Snapshots)
# ==============================================================================
if [ "${STEP_4_DONE:-false}" != "true" ]; then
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
    save_checkpoint "STEP_4_DONE" "true"
else
    echo "=== Step 4: Already completed. Snapshots pruned ==="
fi

# ==============================================================================
# Step 5: Destroy Compute Stack via Terraform
# ==============================================================================
echo "=== Step 5: Destroying Compute Stack via Terraform ==="
cd "$COMPUTE_DIR"
terraform destroy \
    -var="project_id=${PROJECT_ID}" \
    -var="bucket_name=${BUCKET_NAME}" \
    -var="ssh_username=${GCP_USER}" \
    -var="ssh_public_key_path=${SSH_PUBLIC_KEY_PATH}" \
    -var="zone=${ZONE}" \
    -auto-approve
cd ..

# Clear checkpoint file on complete success
rm -f "$CHECKPOINT_FILE"
echo "=== Teardown Complete: Checkpoint cleared and Base Infrastructure remains intact. ==="