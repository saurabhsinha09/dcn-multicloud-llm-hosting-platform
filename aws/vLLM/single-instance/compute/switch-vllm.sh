#!/bin/bash
set -euo pipefail

WORKSPACE="/mnt/disks/workspace"
HF_CACHE="${WORKSPACE}/huggingface"
ADAPTERS_DIR="${WORKSPACE}/adapters"

# Helper: Stop containers and clear orphaned vLLM GPU processes
cleanup_gpu() {
  echo "==> Stopping running vLLM containers..."
  docker rm -f $(docker ps -aq --filter "name=vllm") 2>/dev/null || true

  # Terminate any compute process still holding GPU VRAM
  local orphaned_pids
  orphaned_pids=$(nvidia-smi --query-compute-apps=pid --format=csv,noheader,nounits 2>/dev/null | tr -d ' ' || true)
  if [ -n "$orphaned_pids" ]; then
    echo "==> Terminating lingering GPU processes: $orphaned_pids"
    kill -9 $orphaned_pids 2>/dev/null || true
  fi

  sleep 2
  echo "==> GPU Memory status:"
  nvidia-smi --query-gpu=memory.used,memory.total --format=csv,noheader
}

# Helper: Poll port until vLLM is ready
wait_for_vllm() {
  local port="$1"
  local max_retries="${2:-30}"
  local count=0
  echo "==> Waiting for vLLM to become healthy on port ${port}..."
  until curl -s "http://127.0.0.1:${port}/v1/models" | grep -q "data" 2>/dev/null; do
    sleep 3
    count=$((count + 1))
    if [ "$count" -ge "$max_retries" ]; then
      echo "ERROR: Timeout waiting for vLLM on port ${port}. Check container logs."
      docker logs --tail 25 "vllm" 2>/dev/null || docker logs --tail 25 "vllm-lora" 2>/dev/null || true
      exit 1
    fi
  done
  local loaded_model
  loaded_model=$(curl -s "http://127.0.0.1:${port}/v1/models" | jq -r '.data[0].id')
  echo "==> Port ${port} is UP. Serving model: ${loaded_model}"
}

# Helper: Download Hugging Face LoRA weights directly into the persistent disk
download_hf_lora() {
  local repo_id="$1"
  local target_dir="$2"

  echo "==> Checking files for '${repo_id}'..."
  mkdir -p "${target_dir}"

  # Download adapter_config.json
  if [ ! -f "${target_dir}/adapter_config.json" ]; then
    echo "==> Downloading adapter_config.json..."
    curl -fL -o "${target_dir}/adapter_config.json" \
      "https://huggingface.co/${repo_id}/resolve/main/adapter_config.json" || {
        echo "ERROR: Could not download adapter_config.json from ${repo_id}"
        rm -rf "${target_dir}"
        return 1
      }
  fi

  # Download adapter weights (safetensors or bin)
  if [ ! -f "${target_dir}/adapter_model.safetensors" ] && [ ! -f "${target_dir}/adapter_model.bin" ]; then
    echo "==> Downloading adapter weights..."
    if ! curl -fL -o "${target_dir}/adapter_model.safetensors" "https://huggingface.co/${repo_id}/resolve/main/adapter_model.safetensors" 2>/dev/null; then
      echo "--> adapter_model.safetensors not found, attempting adapter_model.bin..."
      curl -fL -o "${target_dir}/adapter_model.bin" "https://huggingface.co/${repo_id}/resolve/main/adapter_model.bin" || {
        echo "ERROR: Failed to fetch adapter weights for ${repo_id}"
        rm -rf "${target_dir}"
        return 1
      }
    fi
  fi

  chmod -R 755 "${target_dir}"
  echo "==> Download complete in ${target_dir}."
}

case "${1:-}" in
  "option1"|"opt1"|"1")
    SUB_MODE="${2:-coder}"
    cleanup_gpu

    if [ "$SUB_MODE" == "reasoner" ]; then
      echo "==> Launching Option 1 [Reasoning]: DeepSeek-R1-Distill-Qwen-14B-AWQ (Port 8000)..."
      docker run -d \
        --name vllm \
        --restart always \
        --gpus all \
        --ipc=host \
        --network=host \
        -v "${HF_CACHE}:/root/.cache/huggingface" \
        vllm/vllm-openai:latest \
        --model "casperhansen/deepseek-r1-distill-qwen-14b-awq" \
        --quantization awq \
        --tensor-parallel-size 1 \
        --gpu-memory-utilization 0.85 \
        --max-model-len 32768 \
        --port 8000 \
        --enable-auto-tool-choice \
        --tool-call-parser hermes
    else
      echo "==> Launching Option 1 [Coding]: Qwen2.5-Coder-14B-Instruct-AWQ (Port 8000)..."
      docker run -d \
        --name vllm \
        --restart always \
        --gpus all \
        --ipc=host \
        --network=host \
        -v "${HF_CACHE}:/root/.cache/huggingface" \
        vllm/vllm-openai:latest \
        --model "Qwen/Qwen2.5-Coder-14B-Instruct-AWQ" \
        --quantization awq \
        --tensor-parallel-size 1 \
        --gpu-memory-utilization 0.85 \
        --max-model-len 32768 \
        --port 8000 \
        --enable-auto-tool-choice \
        --tool-call-parser hermes
    fi

    wait_for_vllm 8000 40
    ;;

  "option2"|"opt2"|"2")
    SPLIT_MODE="${2:-symmetric}"
    cleanup_gpu

    if [ "$SPLIT_MODE" == "asymmetric" ] || [ "$SPLIT_MODE" == "asym" ]; then
      echo "==> Launching Option 2 [Asymmetric Split]: Coder 14B (0.56 @ 10k) & General 7B (0.30 @ 16k)..."

      docker run -d \
        --name vllm-coder-14b \
        --restart always \
        --gpus all \
        --ipc=host \
        --network=host \
        -v "${HF_CACHE}:/root/.cache/huggingface" \
        vllm/vllm-openai:latest \
        --model "Qwen/Qwen2.5-Coder-14B-Instruct-AWQ" \
        --quantization awq \
        --tensor-parallel-size 1 \
        --gpu-memory-utilization 0.53 \
        --max-model-len 8192 \
        --port 8000 \
        --enable-auto-tool-choice \
        --tool-call-parser hermes

      docker run -d \
        --name vllm-secondary-7b \
        --restart always \
        --gpus all \
        --ipc=host \
        --network=host \
        -v "${HF_CACHE}:/root/.cache/huggingface" \
        vllm/vllm-openai:latest \
        --model "Qwen/Qwen2.5-7B-Instruct-AWQ" \
        --quantization awq \
        --tensor-parallel-size 1 \
        --gpu-memory-utilization 0.28 \
        --max-model-len 8192 \
        --port 8001 \
        --enable-auto-tool-choice \
        --tool-call-parser hermes
    else
      echo "==> Launching Option 2 [Symmetric Split 32k]: Coder 7B (0.43) & Reasoner 7B (0.43)..."

      docker run -d \
        --name vllm-coder-7b \
        --restart always \
        --gpus all \
        --ipc=host \
        --network=host \
        -v "${HF_CACHE}:/root/.cache/huggingface" \
        vllm/vllm-openai:latest \
        --model "Qwen/Qwen2.5-Coder-7B-Instruct-AWQ" \
        --quantization awq \
        --tensor-parallel-size 1 \
        --gpu-memory-utilization 0.43 \
        --max-model-len 32768 \
        --port 8000 \
        --enable-auto-tool-choice \
        --tool-call-parser hermes

      docker run -d \
        --name vllm-r1-7b \
        --restart always \
        --gpus all \
        --ipc=host \
        --network=host \
        -v "${HF_CACHE}:/root/.cache/huggingface" \
        vllm/vllm-openai:latest \
        --model "casperhansen/deepseek-r1-distill-qwen-7b-awq" \
        --quantization awq \
        --tensor-parallel-size 1 \
        --gpu-memory-utilization 0.43 \
        --max-model-len 32768 \
        --port 8001 \
        --enable-auto-tool-choice \
        --tool-call-parser hermes
    fi

    wait_for_vllm 8000 30
    wait_for_vllm 8001 30
    ;;

  "option3"|"opt3"|"3")
    cleanup_gpu
    echo "==> Launching Option 3 [Dynamic Multi-LoRA]: Qwen2.5-7B-AWQ (Port 8000)..."

    mkdir -p "${ADAPTERS_DIR}"

    docker run -d \
      --name vllm-lora \
      --restart always \
      --gpus all \
      --ipc=host \
      --network=host \
      -v "${HF_CACHE}:/root/.cache/huggingface" \
      -v "${ADAPTERS_DIR}:/adapters" \
      -e VLLM_ALLOW_RUNTIME_LORA_UPDATING=True \
      vllm/vllm-openai:latest \
      --model "Qwen/Qwen2.5-7B-Instruct-AWQ" \
      --quantization awq \
      --enable-lora \
      --max-loras 4 \
      --max-lora-rank 32 \
      --max-cpu-loras 16 \
      --gpu-memory-utilization 0.85 \
      --max-model-len 32768 \
      --port 8000 \
      --enable-auto-tool-choice \
      --tool-call-parser hermes

    wait_for_vllm 8000 40
    ;;

  "load-lora")
    LORA_NAME="${2:-}"
    HF_SOURCE="${3:-}"

    if [ -z "$LORA_NAME" ] || [ -z "$HF_SOURCE" ]; then
      echo "Usage: $0 load-lora <alias_name> <huggingface_repo_or_local_folder>"
      echo "Example: $0 load-lora qwen-sql vindows/qwen2.5-7b-text-to-sql"
      exit 1
    fi

    TARGET_LOCAL_PATH="${ADAPTERS_DIR}/${LORA_NAME}"

    # If argument is not an existing local folder, treat as HF Repo ID and download
    if [ ! -d "$HF_SOURCE" ]; then
      download_hf_lora "$HF_SOURCE" "$TARGET_LOCAL_PATH"
    else
      TARGET_LOCAL_PATH="$HF_SOURCE"
    fi

    # Container mount maps /mnt/disks/workspace/adapters -> /adapters
    CONTAINER_LORA_PATH="/adapters/${LORA_NAME}"

    echo "==> Hot-loading adapter '${LORA_NAME}' into active vLLM instance..."
    RESPONSE=$(curl -s -w "\n%{http_code}" -X POST http://127.0.0.1:8000/v1/load_lora_adapter \
      -H "Content-Type: application/json" \
      -d "{\"lora_name\": \"${LORA_NAME}\", \"lora_path\": \"${CONTAINER_LORA_PATH}\"}")

    HTTP_STATUS=$(echo "$RESPONSE" | tail -n 1)
    BODY=$(echo "$RESPONSE" | head -n -1)

    if [ "$HTTP_STATUS" -eq 200 ]; then
      echo "SUCCESS: Adapter '${LORA_NAME}' is now loaded!"
      echo "Available models: $(curl -s http://127.0.0.1:8000/v1/models | jq -r '.data[].id' | paste -sd ', ' -)"
    else
      echo "ERROR: Failed to load adapter (HTTP ${HTTP_STATUS})"
      echo "$BODY"
      exit 1
    fi
    ;;

  "unload-lora")
    LORA_NAME="${2:-}"
    if [ -z "$LORA_NAME" ]; then
      echo "Usage: $0 unload-lora <alias_name>"
      exit 1
    fi

    echo "==> Unloading adapter '${LORA_NAME}'..."
    RESPONSE=$(curl -s -w "\n%{http_code}" -X POST http://127.0.0.1:8000/v1/unload_lora_adapter \
      -H "Content-Type: application/json" \
      -d "{\"lora_name\": \"${LORA_NAME}\"}")

    HTTP_STATUS=$(echo "$RESPONSE" | tail -n 1)
    BODY=$(echo "$RESPONSE" | head -n -1)

    if [ "$HTTP_STATUS" -eq 200 ]; then
      echo "SUCCESS: Adapter '${LORA_NAME}' unloaded."
    else
      echo "ERROR: Failed to unload adapter (HTTP ${HTTP_STATUS})"
      echo "$BODY"
      exit 1
    fi
    ;;

  "list-loras")
    echo "=== Registered Models & Adapters on Port 8000 ==="
    curl -s http://127.0.0.1:8000/v1/models | jq -r '.data[] | "- " + .id' 2>/dev/null || echo "vLLM is not running on port 8000."
    ;;

  "status")
    echo "=== Active Containers ==="
    docker ps --format "table {{.Names}}\t{{.Status}}\t{{.Ports}}" --filter "name=vllm"
    echo ""
    echo "=== GPU Memory Allocation ==="
    nvidia-smi --query-gpu=utilization.gpu,memory.used,memory.total --format=csv
    echo ""
    echo "=== Active Endpoints ==="
    echo -n "Port 8000: "
    curl -s http://127.0.0.1:8000/v1/models | jq -r '.data[0].id' 2>/dev/null || echo "Not active"
    echo -n "Port 8001: "
    curl -s http://127.0.0.1:8001/v1/models | jq -r '.data[0].id' 2>/dev/null || echo "Not active"
    ;;

  "stop")
    cleanup_gpu
    echo "==> All vLLM instances terminated."
    ;;

  *)
    echo "Usage: $0 {option1 [coder|reasoner] | option2 [symmetric|asymmetric] | option3 | load-lora | unload-lora | status | stop}"
    echo ""
    echo "Examples:"
    echo "  $0 option1 coder              # 14B Coder AWQ on port 8000 (32k context)"
    echo "  $0 option1 reasoner           # 14B DeepSeek-R1 AWQ on port 8000 (32k context)"
    echo "  $0 option2 symmetric          # Coder 7B (8000) & Reasoner 7B (8001) (32k context each)"
    echo "  $0 option2 asymmetric         # Coder 14B (8000, 10k ctx) & General 7B (8001, 16k ctx)"
    echo "  $0 option3                                               # 7B AWQ Base + Dynamic LoRA on port 8000 (32k context)"
    echo "  $0 load-lora qwen-sql vindows/qwen2.5-7b-text-to-sql     # Fetch from HF and hot-load"
    echo "  $0 list-loras                                            # Show loaded base & adapters"
    echo "  $0 unload-lora qwen-sql                                  # Unload adapter dynamically"
    echo "  $0 status              # Query running containers, VRAM, and active models"
    echo "  $0 stop                # Stop all vLLM containers and release VRAM"
    exit 1
    ;;
esac