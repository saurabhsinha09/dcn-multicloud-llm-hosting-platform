vLLM Multi-Model Deployment & Serving on GCP NVIDIA L4 (24GB)This repository documents the architecture, infrastructure setup, operational fixes, and three deployment strategies evaluated for hosting LLM workloads using vLLM and Open-WebUI on a Google Cloud Platform (GCP) G2 accelerator instance.
1. Hardware & Platform SpecificationsParameterSpecificationNotesCompute InstanceGCP g2-standard-88 vCPUs, 32 GB System RAMGPU Accelerator1x NVIDIA L4 (Ada Lovelace)24 GB GDDR6 (22.03 GiB usable VRAM via CUDA)Base OS ImageGCP Deep Learning VM (DLVM)common-cu129-ubuntu-2404-nvidia-580Boot Disk50–100 GB pd-balancedSystem runtimeSecondary Disk150 GB pd-balancedMounted at /mnt/disks/workspaceInference Enginevllm/vllm-openai:latestOpenAI-compatible serverWeb Interfaceghcr.io/open-webui/open-webui:mainDeployed on port 80802. Storage Architecture & Persistent Directory LayoutTo prevent the root boot partition from running out of inodes and space during Docker layer extraction and Hugging Face weight downloads, both container runtimes and caches are bind-mounted to the 150 GB persistent disk:
/mnt/disks/workspace/
├── huggingface/          # Model snapshots, blobs, and tokenizer cache
│   └── hub/
├── adapters/             # Fine-tuned LoRA adapter directories (adapter_config.json, weights)
├── open-webui/           # SQLite databases (webui.db) and user configurations
├── docker/               # Bind-mounted to /var/lib/docker
└── containerd/           # Bind-mounted to /var/lib/containerd
Idempotent Mount Configuration (/etc/fstab or Startup Script)Bash# 
1. Mount secondary block device
mkdir -p /mnt/disks/workspace
if ! mountpoint -q /mnt/disks/workspace; then
    mount -o discard,defaults /dev/disk/by-id/google-vllm-model-cache-disk /mnt/disks/workspace
fi

# 2. Bind-mount container storage roots to prevent root volume exhaustion
mkdir -p /mnt/disks/workspace/docker /mnt/disks/workspace/containerd /var/lib/docker /var/lib/containerd

if ! mountpoint -q /var/lib/containerd; then
    mount --bind /mnt/disks/workspace/containerd /var/lib/containerd
fi

if ! mountpoint -q /var/lib/docker; then
    mount --bind /mnt/disks/workspace/docker /var/lib/docker
fi

systemctl restart containerd docker
3. Key Issues Encountered & Engineering Mitigations1. Root Volume Disk Exhaustion During Container PullIssue: write /var/lib/containerd/... no space left on device during vllm/vllm-openai:latest layer extraction.Root Cause: Container layers uncompress to ~35 GB, exceeding the remaining free capacity of the default 50 GB boot disk.Fix: Relocated both /var/lib/docker and /var/lib/containerd via filesystem bind mounts to /mnt/disks/workspace.2. CUDA Out of Memory (OOM) on 14B Native ModelsIssue: torch.OutOfMemoryError: CUDA out of memory with Qwen/Qwen2.5-Coder-14B-Instruct.Root Cause: In BF16, 14.7B parameters consume $\approx 29.4\text{ GB}$ of raw memory, exceeding the L4's 24 GB physical capacity.Fix: Migrated to 4-bit AWQ quantized models (Qwen/Qwen2.5-Coder-14B-Instruct-AWQ and casperhansen/deepseek-r1-distill-qwen-14b-awq), reducing weight footprint to $\approx 9.2\text{ GB}$.3. Non-Interactive GPG Failures in Startup ScriptsIssue: Startup script fails with gpg: cannot open '/dev/tty': No such device or address.Root Cause: gpg --dearmor prompts for interactive overwrite confirmation when run by the systemd metadata agent.Fix: Enforced non-interactive mode using gpg --batch --yes --dearmor.4. Open-WebUI Tool Choice IncompatibilityIssue: HTTP 400: "auto" tool choice requires --enable-auto-tool-choice and --tool-call-parser to be set.Root Cause: Open-WebUI sends tool_choice: "auto" by default for chat sessions.Fix: Appended --enable-auto-tool-choice and --tool-call-parser hermes to the vLLM startup arguments.5. Orphaned EngineCore ProcessesIssue: ValueError: No available memory for the cache blocks. Estimated maximum model length is 1456.Root Cause: Background VLLM::EngineCore processes failed to terminate when containers were force-killed, locking 14+ GB of VRAM.Fix: Run sudo kill -9 <PID> followed by nvidia-smi verification before launching subsequent configurations.4. Option 1: Sequential Model Swapping (Full GPU Allocation)This approach dedicates 85–90% of the GPU's memory to a single large model, swapping models sequentially. Weights remain cached on the secondary disk, allowing model swaps in 15–25 seconds without network re-download.Step 1: Deploy Coding Specialist (14B AWQ)Bashsudo docker rm -f vllm 2>/dev/null || true

sudo docker run -d \
  --name vllm \
  --restart always \
  --gpus all \
  --ipc=host \
  --network=host \
  -v "/mnt/disks/workspace/huggingface:/root/.cache/huggingface" \
  vllm/vllm-openai:latest \
  --model "Qwen/Qwen2.5-Coder-14B-Instruct-AWQ" \
  --quantization awq \
  --tensor-parallel-size 1 \
  --gpu-memory-utilization 0.85 \
  --max-model-len 8192 \
  --port 8000 \
  --enable-auto-tool-choice \
  --tool-call-parser hermes
Step 2: Swap to Reasoning Specialist (DeepSeek-R1 Distill 14B AWQ)Bashsudo docker rm -f vllm

sudo docker run -d \
  --name vllm \
  --restart always \
  --gpus all \
  --ipc=host \
  --network=host \
  -v "/mnt/disks/workspace/huggingface:/root/.cache/huggingface" \
  vllm/vllm-openai:latest \
  --model "casperhansen/deepseek-r1-distill-qwen-14b-awq" \
  --quantization awq \
  --tensor-parallel-size 1 \
  --gpu-memory-utilization 0.85 \
  --max-model-len 8192 \
  --port 8000
Step 3: VerificationBashcurl -s http://127.0.0.1:8000/v1/models | jq -r '.data[0].id'
5. Option 2: Concurrent Multi-Model Serving (Split-VRAM Architecture)This approach serves two models simultaneously on independent ports by splitting the 22.03 GiB usable VRAM.VRAM Budgeting MatrixTotal Utilization Ceiling: $\le 0.86$ ($\approx 19.8\text{ GiB}$) to prevent CUDA fragmentation crashes.Model A (Port 8000 - Coder 7B AWQ): --gpu-memory-utilization 0.43 ($\approx 9.5\text{ GiB}$)Model B (Port 8001 - Reasoning 7B AWQ): --gpu-memory-utilization 0.43 ($\approx 9.5\text{ GiB}$)Plaintext+-----------------------------------------------------------------------+
|                         NVIDIA L4 (24GB VRAM)                         |
+-----------------------------------+-----------------------------------+
|     Port 8000: vLLM Coder 7B      |     Port 8001: vLLM Reasoner 7B   |
|   Util: 0.43 (~9.5 GB allocated)  |   Util: 0.43 (~9.5 GB allocated)  |
|  - Weights: ~4.5 GB               |  - Weights: ~4.5 GB               |
|  - KV Cache: ~5.0 GB              |  - KV Cache: ~5.0 GB              |
+-----------------------------------+-----------------------------------+
|               Free / CUDA Driver Overhead (~3.0 GB)                  |
+-----------------------------------------------------------------------+
Execution StepsBash# Clean up prior containers
sudo docker rm -f vllm vllm-coder-7b vllm-r1-7b 2>/dev/null || true

# 1. Launch Coder 7B on Port 8000
sudo docker run -d \
  --name vllm-coder-7b \
  --restart always \
  --gpus all \
  --ipc=host \
  --network=host \
  -v "/mnt/disks/workspace/huggingface:/root/.cache/huggingface" \
  vllm/vllm-openai:latest \
  --model "Qwen/Qwen2.5-Coder-7B-Instruct-AWQ" \
  --quantization awq \
  --tensor-parallel-size 1 \
  --gpu-memory-utilization 0.43 \
  --max-model-len 8192 \
  --port 8000 \
  --enable-auto-tool-choice \
  --tool-call-parser hermes

# 2. Launch Reasoning 7B on Port 8001
sudo docker run -d \
  --name vllm-r1-7b \
  --restart always \
  --gpus all \
  --ipc=host \
  --network=host \
  -v "/mnt/disks/workspace/huggingface:/root/.cache/huggingface" \
  vllm/vllm-openai:latest \
  --model "casperhansen/deepseek-r1-distill-qwen-7b-awq" \
  --quantization awq \
  --tensor-parallel-size 1 \
  --gpu-memory-utilization 0.43 \
  --max-model-len 8192 \
  --port 8001
Testing EndpointsBash# Check Coder Model
curl -s http://127.0.0.1:8000/v1/models | jq -r '.data[0].id'

# Check Reasoner Model
curl -s http://127.0.0.1:8001/v1/models | jq -r '.data[0].id'
6. Option 3: Dynamic Multi-LoRA Serving (Shared Base Model)This strategy serves multiple specialized adapters on top of a single base model (Qwen/Qwen2.5-7B-Instruct-AWQ). The base weights remain fixed in VRAM while task-specific adapters are loaded and evaluated on the fly via Punica/FlashInfer segmented GEMM kernels.Execution StepsBash# Clean up prior containers
sudo docker rm -f $(sudo docker ps -aq --filter "name=vllm") 2>/dev/null || true

# 1. Download compatible LoRA adapter files directly to workspace
sudo mkdir -p /mnt/disks/workspace/adapters/sql-lora

sudo curl -L -o /mnt/disks/workspace/adapters/sql-lora/adapter_config.json \
  https://huggingface.co/vindows/qwen2.5-7b-text-to-sql/resolve/main/adapter_config.json

sudo curl -L -o /mnt/disks/workspace/adapters/sql-lora/adapter_model.safetensors \
  https://huggingface.co/vindows/qwen2.5-7b-text-to-sql/resolve/main/adapter_model.safetensors

sudo chmod -R 755 /mnt/disks/workspace/adapters

# 2. Launch Base Model with Runtime LoRA Loading Enabled
sudo docker run -d \
  --name vllm-lora \
  --restart always \
  --gpus all \
  --ipc=host \
  --network=host \
  -v "/mnt/disks/workspace/huggingface:/root/.cache/huggingface" \
  -v "/mnt/disks/workspace/adapters:/adapters" \
  -e VLLM_ALLOW_RUNTIME_LORA_UPDATING=True \
  vllm/vllm-openai:latest \
  --model "Qwen/Qwen2.5-7B-Instruct-AWQ" \
  --quantization awq \
  --enable-lora \
  --max-loras 2 \
  --max-lora-rank 32 \
  --gpu-memory-utilization 0.85 \
  --max-model-len 8192 \
  --port 8000 \
  --enable-auto-tool-choice \
  --tool-call-parser hermes

# 3. Dynamically Register the LoRA Adapter via HTTP API
curl -X POST http://127.0.0.1:8000/v1/load_lora_adapter \
  -H "Content-Type: application/json" \
  -d '{
    "lora_name": "qwen-sql-specialist",
    "lora_path": "/adapters/sql-lora"
  }'
Testing the LoRA EndpointBashcurl -s http://127.0.0.1:8000/v1/chat/completions \
  -H "Content-Type: application/json" \
  -d '{
    "model": "qwen-sql-specialist",
    "messages": [
      {
        "role": "user",
        "content": "Given a table `employees` (id, name, department_id, salary), write a SQL query to get the top 3 earners per department."
      }
    ],
    "temperature": 0.1
  }' | jq -r '.choices[0].message.content'
7. Open-WebUI Configuration & VerificationOpen-WebUI serves as the central control plane across all three deployment configurations.1. Launch Open-WebUI ContainerBashsudo docker rm -f open-webui 2>/dev/null || true

sudo docker run -d \
  --name open-webui \
  --restart always \
  --network=host \
  -v "/mnt/disks/workspace/open-webui:/app/backend/data" \
  -e OPENAI_API_BASE_URL="http://127.0.0.1:8000/v1" \
  -e OPENAI_API_KEY="none" \
  ghcr.io/open-webui/open-webui:main
2. UI Configuration for Multi-Model OperationsNavigate to http://<INSTANCE_PUBLIC_IP>:8080.Open Admin Panel $\rightarrow$ Settings $\rightarrow$ Connections.Under OpenAI API Connections:Connection 1: [http://127.0.0.1:8000/v1](http://127.0.0.1:8000/v1) (Active for Options 1, 2, and 3).Connection 2: [http://127.0.0.1:8001/v1](http://127.0.0.1:8001/v1) (Add for Option 2).Click the Refresh / Verify icon to sync models.In the chat interface, models appear in the top-left dropdown. In Option 2, click the + icon to run side-by-side evaluations against both ports.8. Strategy Comparison MatrixDimensionOption 1: Sequential SwapOption 2: Concurrent SplitOption 3: Dynamic Multi-LoRASimultaneous Endpoints1 model2 distinct models1 Base + $N$ LoRAsModel Size Limit14B AWQ or 8B Native7B AWQ per endpoint7B/14B AWQ BaseMax Context (max-model-len)Up to 16k–32k4k–8k per endpointUp to 16kSwitch Latency15–30 seconds (container restart)0 ms (Instant dropdown switch)0 ms (Route via model parameter)VRAM Utilization85% single process$43\% + 43\% = 86\%$ split85% single processBest Used ForHeavy code generation or long-form reasoning tasksSide-by-side comparative evaluationsDomain-specific fine-tuning (SQL, Legal, Medical)

Permissions and Setup
Make the script executable:

Bash
sudo chmod +x /usr/local/bin/switch-vllm.sh
3. Usage Examples
Switch to 14B Coding Specialist (Option 1):

Bash
switch-vllm.sh option1 coder
Switch to 14B Reasoning Specialist (Option 1):

Bash
switch-vllm.sh option1 reasoner
Switch to Dual Concurrent Serving (Option 2):

Bash
switch-vllm.sh option2
Switch to Dynamic Multi-LoRA (Option 3):

Bash
switch-vllm.sh option3
Inspect Active Deployment & Models:

Bash
switch-vllm.sh status
Stop Everything and Free VRAM:

Bash
switch-vllm.sh stop

Step-by-Step Workflow Example
Start the Multi-LoRA Base Server:

Bash
sudo switch-vllm.sh option3
Verification: Running curl -s [http://127.0.0.1:8000/v1/models](http://127.0.0.1:8000/v1/models) | jq -r '.data[].id' returns Qwen/Qwen2.5-7B-Instruct-AWQ.

Hot-load a Hugging Face LoRA Adapter:

Bash
sudo switch-vllm.sh load-lora qwen-sql vindows/qwen2.5-7b-text-to-sql
Verification: Output displays SUCCESS: Adapter 'qwen-sql' is now loaded!.

List Active Adapters:

Bash
switch-vllm.sh list-loras
Verification: Output displays both the base model and qwen-sql.

Hot-load an Additional Adapter (e.g., Code/Refactoring LoRA):

Bash
sudo switch-vllm.sh load-lora qwen-python <author/repo-name>
Unload an Adapter when Finished:

Bash
sudo switch-vllm.sh unload-lora qwen-sql
Verification: Run switch-vllm.sh list-loras to confirm qwen-sql was removed while the server remained running.