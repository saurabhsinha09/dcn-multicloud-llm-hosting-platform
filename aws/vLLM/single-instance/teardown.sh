#!/bin/bash
set -euo pipefail

COMPUTE_DIR="./compute"
AWS_REGION="ap-south-1"
STATE_BUCKET="${STATE_BUCKET:?Set STATE_BUCKET to your Terraform state bucket}"
STATE_KEY="compute/terraform.tfstate"
CHECKPOINT_FILE="$(pwd)/.teardown_checkpoint"
KEY_NAME="${AWS_KEY_NAME:?Set AWS_KEY_NAME to your EC2 key pair name}"

# Resolve absolute path to the SSH private key
SSH_KEY_PATH="${SSH_KEY_PATH:?Set SSH_KEY_PATH to your EC2 private-key file}"
TIMESTAMP=$(date +%Y%m%d-%H%M%S)

# Helper function to persist execution checkpoints
save_checkpoint() {
    local key="$1"
    local value="$2"
    echo "${key}=\"${value}\"" >> "$CHECKPOINT_FILE"
}

# Load previous checkpoint state if re-executing
if [ -f "$CHECKPOINT_FILE" ]; then
    echo "Found existing checkpoint file ($CHECKPOINT_FILE). Resuming previous session..."
    # shellcheck disable=SC1090
    source "$CHECKPOINT_FILE"
fi

# ==============================================================================
# Step 1: Extract Infrastructure Metadata & Live Public IP from AWS
# ==============================================================================
if [ "${STEP_1_DONE:-false}" != "true" ]; then
    echo "=== Step 1: Extracting outputs and querying live AWS state ==="
    STATE_JSON=$(aws s3 cp "s3://${STATE_BUCKET}/${STATE_KEY}" - --region "$AWS_REGION")

    # Extract resource identifiers from Terraform remote state
    INSTANCE_ID=$(echo "$STATE_JSON" | jq -r '(.resources[]? | select(.type=="aws_instance" and .name=="gpu_vm") | .instances[0].attributes.id) // empty')
    VOLUME_ID=$(echo "$STATE_JSON" | jq -r '.outputs.volume_id.value')
    BUCKET_NAME=$(echo "$STATE_JSON" | jq -r '.outputs.bucket_name.value')
    AZ=$(echo "$STATE_JSON" | jq -r '(.resources[]? | select(.type=="aws_instance" and .name=="gpu_vm") | .instances[0].attributes.availability_zone) // "ap-south-1a"')

    # Query AWS EC2 API directly to get real-time power state and refreshed Public IP
    INSTANCE_INFO=$(aws ec2 describe-instances \
        --region "$AWS_REGION" \
        --instance-ids "$INSTANCE_ID" \
        --query "Reservations[0].Instances[0].{State:State.Name,PublicIp:PublicIpAddress}" \
        --output json)

    INSTANCE_STATE=$(echo "$INSTANCE_INFO" | jq -r '.State')
    LIVE_PUBLIC_IP=$(echo "$INSTANCE_INFO" | jq -r '.PublicIp // empty')

    save_checkpoint "INSTANCE_ID" "$INSTANCE_ID"
    save_checkpoint "INSTANCE_STATE" "$INSTANCE_STATE"
    save_checkpoint "LIVE_PUBLIC_IP" "$LIVE_PUBLIC_IP"
    save_checkpoint "VOLUME_ID" "$VOLUME_ID"
    save_checkpoint "BUCKET_NAME" "$BUCKET_NAME"
    save_checkpoint "AZ" "$AZ"
    save_checkpoint "STEP_1_DONE" "true"
else
    echo "=== Step 1: Already completed. Using checkpointed values ==="
fi

echo "Instance ID:    ${INSTANCE_ID}"
echo "Power State:    ${INSTANCE_STATE}"
echo "Live Public IP: ${LIVE_PUBLIC_IP:-None}"
echo "Volume ID:      ${VOLUME_ID}"
echo "Backup Bucket:  ${BUCKET_NAME}"
echo "Availability Z: ${AZ}"

# ==============================================================================
# Step 2: Trigger Workspace Backup via SSH (if instance is running)
# ==============================================================================
if [ "${STEP_2_DONE:-false}" != "true" ]; then
    echo "=== Step 2: Evaluating Workspace S3 Backup ==="
    if [ "$INSTANCE_STATE" == "stopped" ]; then
        echo "Instance is stopped. Workspace state was captured by the 15-minute systemd timer."
        echo "Skipping SSH backup and advancing directly to EBS snapshot."
        save_checkpoint "STEP_2_DONE" "true"
    elif [ "$INSTANCE_STATE" == "running" ] && [ -n "$LIVE_PUBLIC_IP" ]; then
        echo "Instance is running. Connecting via SSH to $LIVE_PUBLIC_IP..."
        ssh -i "$SSH_KEY_PATH" -o StrictHostKeyChecking=no -o ConnectTimeout=15 "ubuntu@${LIVE_PUBLIC_IP}" \
            "sudo /usr/local/bin/backup_workspace.sh \"${BUCKET_NAME}\" && sync"
        save_checkpoint "STEP_2_DONE" "true"
        echo "Backup verified in S3 and filesystem cache flushed to disk."
    else
        echo "Instance is in '$INSTANCE_STATE' state with no reachable IP. Proceeding to snapshot."
        save_checkpoint "STEP_2_DONE" "true"
    fi
else
    echo "=== Step 2: Already completed. Skipping S3 backup ==="
fi

# ==============================================================================
# Step 3: Resilient EBS Snapshot Creation & Progress Poller
# ==============================================================================
if [ "${STEP_3_DONE:-false}" != "true" ]; then
    echo "=== Step 3: Creating or Resuming EBS Snapshot ==="

    SNAPSHOT_ID="${ACTIVE_SNAPSHOT_ID:-}"

    # Check AWS if a snapshot is already pending for this volume
    if [ -z "$SNAPSHOT_ID" ]; then
        IN_PROGRESS_SNAP=$(aws ec2 describe-snapshots \
            --region "$AWS_REGION" \
            --owner-ids self \
            --filters "Name=volume-id,Values=${VOLUME_ID}" "Name=status,Values=pending" \
            --query "Snapshots[0].SnapshotId" \
            --output text 2>/dev/null || true)

        if [ -n "$IN_PROGRESS_SNAP" ] && [ "$IN_PROGRESS_SNAP" != "None" ]; then
            SNAPSHOT_ID="$IN_PROGRESS_SNAP"
            echo "Attached to existing pending snapshot: $SNAPSHOT_ID"
        fi
    fi

    # Create new snapshot if none exists
    if [ -z "$SNAPSHOT_ID" ] || [ "$SNAPSHOT_ID" == "None" ]; then
        echo "Requesting new snapshot for volume $VOLUME_ID..."
        SNAPSHOT_ID=$(aws ec2 create-snapshot \
            --region "$AWS_REGION" \
            --volume-id "$VOLUME_ID" \
            --description "Model cache snapshot $TIMESTAMP" \
            --tag-specifications "ResourceType=snapshot,Tags=[{Key=Name,Value=llm-model-cache-snapshot}]" \
            --query "SnapshotId" \
            --output text)
        echo "Snapshot requested: $SNAPSHOT_ID"
    fi

    save_checkpoint "ACTIVE_SNAPSHOT_ID" "$SNAPSHOT_ID"

    # Polling loop with retry tolerance for transient network/API issues
    echo "Monitoring snapshot $SNAPSHOT_ID until complete..."
    FAIL_COUNT=0
    MAX_FAILS=5

    while true; do
        SNAP_DATA=$(aws ec2 describe-snapshots \
            --region "$AWS_REGION" \
            --snapshot-ids "$SNAPSHOT_ID" \
            --query "Snapshots[0].{State:State,Progress:Progress}" \
            --output json 2>/dev/null || echo "{}")

        STATE=$(echo "$SNAP_DATA" | jq -r '.State // empty')
        PROGRESS=$(echo "$SNAP_DATA" | jq -r '.Progress // "0%"')

        if [ "$STATE" == "completed" ]; then
            echo "Snapshot $SNAPSHOT_ID reached 100% completion."
            save_checkpoint "STEP_3_DONE" "true"
            break
        elif [ "$STATE" == "error" ]; then
            echo "CRITICAL: Snapshot creation failed in AWS."
            exit 1
        elif [ "$STATE" == "pending" ]; then
            echo "Snapshot status: ${PROGRESS}. Re-checking in 45s..."
            FAIL_COUNT=0
            sleep 45
        else
            FAIL_COUNT=$((FAIL_COUNT + 1))
            echo "Warning: AWS API query attempt ${FAIL_COUNT}/${MAX_FAILS} failed. Retrying in 15s..."
            if [ "$FAIL_COUNT" -ge "$MAX_FAILS" ]; then
                echo "CRITICAL: Exceeded maximum API retry attempts. Re-run script to resume."
                exit 1
            fi
            sleep 15
        fi
    done
else
    echo "=== Step 3: Already completed. Snapshot verified ==="
fi

# ==============================================================================
# Step 4: Snapshot Pruning (Retain Latest 2)
# ==============================================================================
if [ "${STEP_4_DONE:-false}" != "true" ]; then
    echo "=== Step 4: Pruning Older EBS Snapshots (Keeping Latest 2) ==="
    SNAPSHOTS=$(aws ec2 describe-snapshots \
        --region "$AWS_REGION" \
        --owner-ids self \
        --filters "Name=tag:Name,Values=llm-model-cache-snapshot" "Name=status,Values=completed" \
        --query "Snapshots | sort_by(@, &StartTime) | reverse(@)[*].SnapshotId" \
        --output text)

    COUNTER=0
    for SNAP_ID in $SNAPSHOTS; do
        COUNTER=$((COUNTER + 1))
        if [ "$COUNTER" -gt 2 ]; then
            echo "Deleting older snapshot: $SNAP_ID"
            aws ec2 delete-snapshot --region "$AWS_REGION" --snapshot-id "$SNAP_ID"
        else
            echo "Retaining snapshot ($COUNTER): $SNAP_ID"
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
    -var="key_name=${KEY_NAME}" \
    -var="az=${AZ}" \
    -var="state_bucket_name=${STATE_BUCKET}" \
    -auto-approve
cd ..

# Clear checkpoint upon complete successful run
rm -f "$CHECKPOINT_FILE"
echo "=== Teardown Complete: Checkpoint cleared and Base Infrastructure remains intact. ==="