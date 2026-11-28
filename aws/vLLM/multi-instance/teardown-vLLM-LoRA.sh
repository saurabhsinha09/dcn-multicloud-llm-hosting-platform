#!/bin/bash
set -euo pipefail

COMPUTE_DIR="./compute-vLLM-LoRA"
AWS_REGION="${AWS_REGION:-ap-south-1}"
STATE_BUCKET="${STATE_BUCKET:?Set STATE_BUCKET to your Terraform state bucket}"
STATE_KEY="compute/terraform.tfstate"
CHECKPOINT_FILE="$(pwd)/.teardown-vllm-lora_checkpoint"
KEY_NAME="${AWS_KEY_NAME:?Set AWS_KEY_NAME to your EC2 key pair name}"
SSH_KEY_PATH="${SSH_KEY_PATH:?Set SSH_KEY_PATH to your EC2 private-key file}"
SNAP_TAG_PREFIX="llm-model-cache-snapshot-node"
TIMESTAMP=$(date +%Y%m%d-%H%M%S)

save_checkpoint() {
    printf '%s=%q\n' "$1" "$2" >> "$CHECKPOINT_FILE"
}

if [ -f "$CHECKPOINT_FILE" ]; then
    echo "Found checkpoint file ($CHECKPOINT_FILE). Resuming teardown..."
    # shellcheck disable=SC1090
    source "$CHECKPOINT_FILE"
    if [ "${CHECKPOINT_BUCKET:-$STATE_BUCKET}" != "$STATE_BUCKET" ]; then
        echo "ERROR: Checkpoint belongs to a different state bucket; refusing to resume." >&2
        exit 1
    fi
fi

if [ "${STEP_1_DONE:-false}" != "true" ]; then
    echo "=== Step 1: Extracting Multi-Node vLLM-LoRA State from S3 ==="
    STATE_JSON=$(aws s3 cp "s3://${STATE_BUCKET}/${STATE_KEY}" - --region "$AWS_REGION")

    BUCKET_NAME=$(echo "$STATE_JSON" | jq -r '(.outputs.bucket_name.value // empty)')
    mapfile -t INSTANCE_IDS < <(echo "$STATE_JSON" | jq -r '.outputs.instance_ids.value[]?')
    mapfile -t VOLUME_IDS < <(echo "$STATE_JSON" | jq -r '.outputs.volume_ids.value[]?')

    if [ "${#INSTANCE_IDS[@]}" -eq 0 ] || [ "${#INSTANCE_IDS[@]}" -ne "${#VOLUME_IDS[@]}" ]; then
        echo "ERROR: Expected matching non-empty instance and EBS volume lists; refusing to continue." >&2
        exit 1
    fi

    save_checkpoint "BUCKET_NAME" "$BUCKET_NAME"
    save_checkpoint "CHECKPOINT_BUCKET" "$STATE_BUCKET"
    save_checkpoint "NODE_COUNT" "${#INSTANCE_IDS[@]}"
    for idx in "${!INSTANCE_IDS[@]}"; do
        save_checkpoint "INSTANCE_ID_${idx}" "${INSTANCE_IDS[$idx]}"
        save_checkpoint "VOLUME_ID_${idx}" "${VOLUME_IDS[$idx]}"
    done
    save_checkpoint "STEP_1_DONE" "true"
else
    INSTANCE_IDS=()
    VOLUME_IDS=()
    for ((idx = 0; idx < NODE_COUNT; idx++)); do
        instance_var="INSTANCE_ID_${idx}"
        volume_var="VOLUME_ID_${idx}"
        INSTANCE_IDS+=("${!instance_var}")
        VOLUME_IDS+=("${!volume_var}")
    done
fi

echo "Found ${#INSTANCE_IDS[@]} instance(s) and ${#VOLUME_IDS[@]} EBS volume(s)."
echo "Backup Bucket: ${BUCKET_NAME:-None}"

echo "=== Step 2: Triggering Node-Scoped S3 Backups via SSH ==="
for idx in "${!INSTANCE_IDS[@]}"; do
    BACKUP_FLAG="BACKUP_DONE_${idx}"
    if [ "${!BACKUP_FLAG:-false}" = "true" ]; then
        echo "Node $((idx + 1)) backup already completed; skipping."
        continue
    fi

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
        save_checkpoint "$BACKUP_FLAG" "true"
    else
        echo "Node ${NODE_NUM} is not reachable for SSH backup; relying on scheduled timer & EBS snapshot."
        save_checkpoint "$BACKUP_FLAG" "true"
    fi
done

echo "=== Step 3: Snapshotting Each Node's Model Cache Volume ==="
SNAPSHOT_IDS=()
for idx in "${!VOLUME_IDS[@]}"; do
    SNAPSHOT_DONE_FLAG="SNAPSHOT_DONE_${idx}"
    if [ "${!SNAPSHOT_DONE_FLAG:-false}" != "true" ]; then
        NODE_TAG="${SNAP_TAG_PREFIX}-${idx}"
        NODE_VOL="${VOLUME_IDS[$idx]}"
        ACTIVE_SNAPSHOT_VAR="ACTIVE_SNAPSHOT_${idx}"
        SNAP_ID="${!ACTIVE_SNAPSHOT_VAR:-}"

        if [ -z "$SNAP_ID" ]; then
            SNAP_ID=$(aws ec2 describe-snapshots \
                --region "$AWS_REGION" \
                --owner-ids self \
                --filters "Name=volume-id,Values=${NODE_VOL}" "Name=status,Values=pending" \
                --query "Snapshots[0].SnapshotId" \
                --output text 2>/dev/null || true)
            if [ -z "$SNAP_ID" ] || [ "$SNAP_ID" = "None" ]; then
                SNAP_ID=$(aws ec2 create-snapshot \
                    --region "$AWS_REGION" \
                    --volume-id "$NODE_VOL" \
                    --description "vLLM-LoRA model cache snapshot for node-${idx} ${TIMESTAMP}" \
                    --tag-specifications "ResourceType=snapshot,Tags=[{Key=Name,Value=${NODE_TAG}},{Key=NodeIndex,Value=${idx}}]" \
                    --query "SnapshotId" \
                    --output text)
            fi
            save_checkpoint "$ACTIVE_SNAPSHOT_VAR" "$SNAP_ID"
        fi
        SNAPSHOT_IDS[$idx]="$SNAP_ID"
        echo "Snapshot ${SNAP_ID} started for node-${idx} volume ${NODE_VOL}."
    fi
done

while true; do
    PENDING_SNAPSHOTS=false
    for idx in "${!VOLUME_IDS[@]}"; do
        SNAPSHOT_DONE_FLAG="SNAPSHOT_DONE_${idx}"
        if [ "${!SNAPSHOT_DONE_FLAG:-false}" = "true" ]; then
            continue
        fi

        SNAP_ID="${SNAPSHOT_IDS[$idx]}"
        SNAP_DATA=$(aws ec2 describe-snapshots \
            --region "$AWS_REGION" \
            --snapshot-ids "$SNAP_ID" \
            --query "Snapshots[0].{State:State,Progress:Progress}" \
            --output json)
        STATE=$(echo "$SNAP_DATA" | jq -r '.State // empty')
        PROGRESS=$(echo "$SNAP_DATA" | jq -r '.Progress // "0%"')

        if [ "$STATE" = "completed" ]; then
            echo "Snapshot ${SNAP_ID} completed for node-${idx} (100%)."
            save_checkpoint "$SNAPSHOT_DONE_FLAG" "true"
        elif [ "$STATE" = "error" ]; then
            echo "CRITICAL: Snapshot ${SNAP_ID} for node-${idx} failed in AWS."
            exit 1
        elif [ -z "$STATE" ]; then
            echo "ERROR: Could not retrieve state for snapshot ${SNAP_ID}; rerun to resume." >&2
            exit 1
        else
            PENDING_SNAPSHOTS=true
            echo "Snapshot ${SNAP_ID} for node-${idx} status: ${PROGRESS}."
        fi
    done

    if [ "$PENDING_SNAPSHOTS" = "false" ]; then
        break
    fi
    echo "Re-checking pending snapshots in 60s..."
    sleep 60
done

for idx in "${!VOLUME_IDS[@]}"; do
    PRUNE_DONE_FLAG="PRUNE_DONE_${idx}"
    if [ "${!PRUNE_DONE_FLAG:-false}" != "true" ]; then
        NODE_TAG="${SNAP_TAG_PREFIX}-${idx}"
        echo "Pruning older snapshots for node-${idx} (retaining latest completed snapshot)..."
        OLD_SNAPS=$(aws ec2 describe-snapshots \
            --region "$AWS_REGION" \
            --owner-ids self \
            --filters "Name=tag:Name,Values=${NODE_TAG}" "Name=status,Values=completed" \
            --query "Snapshots | sort_by(@, &StartTime) | reverse(@)[1:].SnapshotId" \
            --output text)
        for OLD_ID in $OLD_SNAPS; do
            if [ -n "$OLD_ID" ] && [ "$OLD_ID" != "None" ]; then
                echo "Deleting old snapshot: ${OLD_ID}"
                aws ec2 delete-snapshot --region "$AWS_REGION" --snapshot-id "$OLD_ID"
            fi
        done
        save_checkpoint "$PRUNE_DONE_FLAG" "true"
    fi
done

if [ "${STEP_4_DONE:-false}" != "true" ]; then
    echo "=== Step 4: Destroying Multi-Instance vLLM-LoRA Compute Stack via Terraform ==="
    cd "$COMPUTE_DIR"
    terraform destroy \
        -var="key_name=${KEY_NAME}" \
        -var="state_bucket_name=${STATE_BUCKET}" \
        -auto-approve
    cd ..
    save_checkpoint "STEP_4_DONE" "true"
else
    echo "=== Step 4: Terraform destroy already completed ==="
fi

rm -f "$CHECKPOINT_FILE"
echo "=== Teardown Complete: Base Infrastructure remains intact. ==="
