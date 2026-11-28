#!/bin/bash
set -euo pipefail

COMPUTE_DIR="./compute"
AWS_REGION="${AWS_REGION:-ap-south-1}"
STATE_BUCKET="${STATE_BUCKET:?Set STATE_BUCKET to your Terraform state bucket}"
STATE_KEY="compute/terraform.tfstate"
KEY_NAME="${AWS_KEY_NAME:?Set AWS_KEY_NAME to your EC2 key pair name}"
SSH_KEY_PATH="${SSH_KEY_PATH:?Set SSH_KEY_PATH to your EC2 private-key file}"
TIMESTAMP=$(date +%Y%m%d-%H%M%S)

echo "=== Step 1: Extracting Multi-Node Infrastructure State from S3 ==="
STATE_JSON=$(aws s3 cp "s3://${STATE_BUCKET}/${STATE_KEY}" - --region "$AWS_REGION")

BUCKET_NAME=$(echo "$STATE_JSON" | jq -r '(.outputs.bucket_name.value // empty)')
mapfile -t INSTANCE_IDS < <(echo "$STATE_JSON" | jq -r '(.resources[]? | select(.type=="aws_instance" and .name=="gpu_vm") | .instances[].attributes.id) // empty')
mapfile -t VOLUME_IDS < <(echo "$STATE_JSON" | jq -r '(.resources[]? | select(.type=="aws_ebs_volume" and .name=="model_cache") | .instances[].attributes.id) // empty')

echo "Found ${#INSTANCE_IDS[@]} instance(s) and ${#VOLUME_IDS[@]} EBS volume(s)."
echo "Backup Bucket: ${BUCKET_NAME:-None}"

echo "=== Step 2: Triggering Node-Scoped S3 Backups via SSH ==="
for idx in "${!INSTANCE_IDS[@]}"; do
    INST_ID="${INSTANCE_IDS[$idx]}"
    NODE_NUM=$((idx + 1))

    INSTANCE_INFO=$(aws ec2 describe-instances \
        --region "$AWS_REGION" \
        --instance-ids "$INST_ID" \
        --query "Reservations[0].Instances[0].{State:State.Name,PublicIp:PublicIpAddress}" \
        --output json)

    INST_STATE=$(echo "$INSTANCE_INFO" | jq -r '.State // "unknown"')
    LIVE_IP=$(echo "$INSTANCE_INFO" | jq -r '.PublicIp // empty')

    echo "Node ${NODE_NUM} (${INST_ID}): state=${INST_STATE}, ip=${LIVE_IP:-None}"
    if [ "$INST_STATE" == "running" ] && [ -n "$LIVE_IP" ] && [ -n "$BUCKET_NAME" ]; then
        ssh -i "$SSH_KEY_PATH" -o StrictHostKeyChecking=no -o ConnectTimeout=15 "ubuntu@${LIVE_IP}" \
            "sudo /usr/local/bin/backup_workspace.sh \"${BUCKET_NAME}\" \"node-${idx}\" && sync"
        echo "Node ${NODE_NUM} backup completed."
    else
        echo "Node ${NODE_NUM} is not reachable for SSH backup; relying on scheduled timer & EBS snapshot."
    fi
done

echo "=== Step 3: Creating Per-Node EBS Snapshots & Pruning Older Snapshots ==="
SNAPSHOT_IDS=()
for idx in "${!VOLUME_IDS[@]}"; do
    VOL_ID="${VOLUME_IDS[$idx]}"
    NODE_NUM=$((idx + 1))
    SNAP_TAG="ollama-model-cache-snapshot-node-${NODE_NUM}"

    echo "Requesting snapshot for Node ${NODE_NUM} volume ${VOL_ID} (tag: ${SNAP_TAG})..."
    SNAP_ID=$(aws ec2 create-snapshot \
        --region "$AWS_REGION" \
        --volume-id "$VOL_ID" \
        --description "Ollama Node ${NODE_NUM} model cache snapshot ${TIMESTAMP}" \
        --tag-specifications "ResourceType=snapshot,Tags=[{Key=Name,Value=${SNAP_TAG}}]" \
        --query "SnapshotId" \
        --output text)
    echo "Requested snapshot: ${SNAP_ID}"
    SNAPSHOT_IDS+=("$SNAP_ID")
done

for SNAP_ID in "${SNAPSHOT_IDS[@]}"; do
    echo "Waiting for snapshot ${SNAP_ID} to reach completed state..."
    while true; do
        SNAP_DATA=$(aws ec2 describe-snapshots \
            --region "$AWS_REGION" \
            --snapshot-ids "$SNAP_ID" \
            --query "Snapshots[0].{State:State,Progress:Progress}" \
            --output json)
        STATE=$(echo "$SNAP_DATA" | jq -r '.State // empty')
        PROGRESS=$(echo "$SNAP_DATA" | jq -r '.Progress // "0%"')

        if [ "$STATE" == "completed" ]; then
            echo "Snapshot ${SNAP_ID} completed (100%)."
            break
        elif [ "$STATE" == "error" ]; then
            echo "CRITICAL: Snapshot ${SNAP_ID} failed in AWS."
            exit 1
        fi
        echo "Snapshot ${SNAP_ID} status: ${PROGRESS}. Re-checking in 45s..."
        sleep 45
    done
done

for idx in "${!VOLUME_IDS[@]}"; do
    NODE_NUM=$((idx + 1))
    SNAP_TAG="ollama-model-cache-snapshot-node-${NODE_NUM}"
    echo "Pruning older snapshots for ${SNAP_TAG} (keeping latest 2)..."
    OLD_SNAPS=$(aws ec2 describe-snapshots \
        --region "$AWS_REGION" \
        --owner-ids self \
        --filters "Name=tag:Name,Values=${SNAP_TAG}" "Name=status,Values=completed" \
        --query "Snapshots | sort_by(@, &StartTime) | reverse(@)[2:].SnapshotId" \
        --output text)
    for OLD_ID in $OLD_SNAPS; do
        if [ -n "$OLD_ID" ] && [ "$OLD_ID" != "None" ]; then
            echo "Deleting old snapshot: ${OLD_ID}"
            aws ec2 delete-snapshot --region "$AWS_REGION" --snapshot-id "$OLD_ID"
        fi
    done
done

echo "=== Step 4: Destroying Multi-Instance Compute Stack via Terraform ==="
cd "$COMPUTE_DIR"
terraform destroy \
    -var="key_name=${KEY_NAME}" \
    -var="state_bucket_name=${STATE_BUCKET}" \
    -auto-approve
cd ..

echo "=== Teardown Complete: Base Infrastructure remains intact. ==="
