# ⚡ Self-Hosted Multi-Model vLLM + Open-WebUI on GCP (`asia-south1`)

![Engine](https://img.shields.io/badge/Inference-vLLM_(OpenAI_API)-FF6F00)
![GPU](https://img.shields.io/badge/GPU-NVIDIA_L4_(24GB_VRAM)-76B900?logo=nvidia&logoColor=white)
![Quantization](https://img.shields.io/badge/Quantization-4--bit_AWQ_%2B_LoRA-9C27B0)
![UI](https://img.shields.io/badge/UI-Open_WebUI_(:8080)-4285F4)

This directory contains the Terraform Infrastructure-as-Code (IaC) and dynamic runtime orchestration scripts to deploy a **Production-Grade, Multi-Model vLLM Inference Server** with **Open-WebUI** on a Google Cloud `g2-standard-8` (1x NVIDIA L4 24GB GPU) instance in Mumbai (`asia-south1`).

> **Context length:** The startup scripts currently use `--max-model-len 8192` as a default. Adjust that flag in the selected `startup.sh` to match your model, VRAM budget, and workload.
>
> **Snapshot note:** GCP vLLM disk snapshot restoration has not yet been tested or wired into the compute disk resource. Treat the vLLM secondary disk as fresh on deployment; do not rely on snapshots for cache persistence yet.
>
> The GCS backend bucket is supplied to `terraform init` with `-backend-config` because Terraform backend blocks cannot reference normal input variables. The compute configuration also receives `state_bucket_name` so it can read the base infrastructure state.

> 🔗 **Related Guides:** [🚀 Overall GCP README](../README.md) | [📚 LLM Models & Architecture Deep-Dive](../../LLM_Models.md) | [🖥️ Open-WebUI Administration & Usage Guide](../../openwebui.md) | [🦙 Ollama Deployment Guide](../ollama/README.md)

---

## 🖥️ 1. Hardware & Platform Specifications

| ⚙️ Parameter | 📋 Specification | 📝 Engineering Notes |
| :--- | :--- | :--- |
| **Compute Instance** | `g2-standard-8` | 8 vCPUs, 32 GB System RAM |
| **GPU Accelerator** | 1x NVIDIA L4 (Ada Lovelace) | 24 GB GDDR6 (**22.03 GiB usable CUDA VRAM**) |
| **Base OS Image** | GCP Deep Learning VM (DLVM) | `common-cu129-ubuntu-2404-nvidia-580` (or Ubuntu 22.04 + Driver 550) |
| **Boot Disk** | 100 GB `pd-balanced` | OS runtime |
| **Secondary Persistent Disk** | 150 GB `pd-balanced` | Mounted at `/mnt/disks/workspace` (`vllm-model-cache-disk`) |
| **Inference Engine** | `vllm/vllm-openai:latest` | OpenAI-compatible server on port `8000` (and `8001` in Split-VRAM mode) |
| **Web Interface** | `ghcr.io/open-webui/open-webui:main` | Deployed on port `8080` with Hermes tool-calling support |
| **Terraform State Backend** | GCS Remote Backend | Set at `terraform init` with your GCS state bucket |

---

## 🧠 2. vLLM Models & VRAM Budgeting Matrix (NVIDIA L4 — 24GB VRAM)

Because vLLM pre-allocates GPU PagedAttention KV cache blocks on startup based on `--gpu-memory-utilization`, selecting **4-bit AWQ quantized models** is critical to fit 14B models or dual concurrent 7B models inside **22.03 GiB** of usable CUDA VRAM:

| 🤖 Hugging Face Model ID | 📏 Params | 🗜️ Quantization | 💾 Weight Footprint | 🎛️ `--gpu-memory-utilization` | 📐 `--max-model-len` | 🔌 Port | 🎯 Serving Mode & Use Case |
| :--- | :---: | :---: | :---: | :---: | :---: | :---: | :--- |
| `Qwen/Qwen2.5-Coder-14B-Instruct-AWQ` | 14.7B | `awq` (4-bit) | ~9.2 GiB | `0.85` (~18.7 GiB) | `8192` – `32768` | `8000` | 🏆 **Option 1 (`coder`):** Full-GPU coding, architecture & documentation specialist. |
| `casperhansen/deepseek-r1-distill-qwen-14b-awq` | 14.7B | `awq` (4-bit) | ~9.2 GiB | `0.85` (~18.7 GiB) | `8192` – `32768` | `8000` | 🧠 **Option 1 (`reasoner`):** Deep reasoning, step-by-step code simulation & debugging. |
| `Qwen/Qwen2.5-Coder-7B-Instruct-AWQ` | 7.6B | `awq` (4-bit) | ~4.5 GiB | `0.43` (~9.5 GiB) | `8192` – `32768` | `8000` | ⚡ **Option 2 (Split-VRAM A):** Concurrent coding endpoint running alongside Reasoner 7B. |
| `casperhansen/deepseek-r1-distill-qwen-7b-awq` | 7.6B | `awq` (4-bit) | ~4.5 GiB | `0.43` (~9.5 GiB) | `8192` – `32768` | `8001` | 🔍 **Option 2 (Split-VRAM B):** Concurrent reasoning endpoint running alongside Coder 7B. |
| `Qwen/Qwen2.5-7B-Instruct-AWQ` | 7.6B | `awq` + LoRA | ~4.5 GiB | `0.85` (~18.7 GiB) | `8192` – `16384` | `8000` | 🔌 **Option 3 (`vllm-lora`):** Base model with hot-swappable domain LoRA adapters (`max-loras=4`). |
| `vindows/qwen2.5-7b-text-to-sql` (LoRA) | Adapter | FP16 LoRA (`r=32`) | ~150 MiB | Shared (`option3`) | `8192` | `8000` | 🗄️ **Dynamic LoRA Example:** Hot-loaded via `/v1/load_lora_adapter` for SQL generation. |
| `Qwen/Qwen2.5-Coder-14B-Instruct` *(Unquantized)* | 14.7B | ❌ `bfloat16` | ~29.4 GiB | ❌ Fails (`>24GB`) | ❌ N/A | N/A | ⚠️ **Do Not Use on 1x L4:** Triggers `torch.OutOfMemoryError: CUDA out of memory`. |

---

## 🎛️ 3. Deep-Dive: Three Multi-Model Serving Architectures (`switch-vllm.sh`)

Using `switch-vllm.sh` (which automatically handles `sudo docker` elevation when needed and includes full Hugging Face LoRA management), you can dynamically reconfigure how the single 24GB NVIDIA L4 GPU serves multiple models without re-provisioning GCP infrastructure.

```mermaid
flowchart TB
    subgraph Opt1["1️⃣ Option 1: Sequential 14B Swap (85% VRAM - 1 Active Container)"]
        direction LR
        O1A["🤖 Qwen2.5-Coder-14B-AWQ<br/>Port 8000 - 85% VRAM (~18.7 GiB)"] <-->|"switch-vllm.sh (~20s disk-cached swap)"| O1B["🧠 DeepSeek-R1-14B-AWQ<br/>Port 8000 - 85% VRAM (~18.7 GiB)"]
    end

    subgraph Opt2["2️⃣ Option 2: Concurrent Split-VRAM (43% + 43% = 86% VRAM - 2 Active Containers)"]
        direction LR
        O2A["⚡ Port 8000: Coder 7B AWQ<br/>Util: 0.43 (~9.5 GiB)<br/>Weights: 4.5G - KV Cache: 5.0G"] --- O2B["🔍 Port 8001: Reasoner 7B AWQ<br/>Util: 0.43 (~9.5 GiB)<br/>Weights: 4.5G - KV Cache: 5.0G"]
    end

    subgraph Opt3["3️⃣ Option 3: Dynamic Multi-LoRA (Shared 7B Base + Hot Adapters in VRAM)"]
        direction TB
        Base["🧱 Base Model in VRAM: Qwen2.5-7B-Instruct-AWQ (Port 8000)"]
        L1["🔌 LoRA 1: qwen-sql"]
        L2["🔌 LoRA 2: qwen-python"]
        L3["🔌 LoRA 3: api-docs"]
        Base --> L1
        Base --> L2
        Base --> L3
    end
```

### 📊 Master Strategy Comparison Matrix

| Dimension | 1️⃣ Option 1: Sequential 14B Swap | 2️⃣ Option 2: Concurrent Split-VRAM | 3️⃣ Option 3: Dynamic Multi-LoRA |
| :--- | :--- | :--- | :--- |
| **Simultaneous Endpoints** | 1 active endpoint (`:8000`) | **2 distinct endpoints (`:8000` & `:8001`)** | 1 endpoint serving Base + $N$ LoRAs (`:8000`) |
| **Model Parameter Tier** | **14B AWQ** (Highest intelligence) | **7B AWQ + 7B AWQ** (or **14B + 7B Asymmetric**) | **7B AWQ** Base + FP16 LoRA Ranks (`r<=32`) |
| **Max Context (`max-model-len`)** | Up to **16k–32k** tokens | **8k–32k** (Symmetric) or **8k** (Asymmetric) | Up to **16k–32k** tokens |
| **Switch Latency** | **15–25 seconds** (warm disk cache reload) | **0 ms (Both models live simultaneously)** | **0 ms (Routed per-request via `"model"` field)** |
| **VRAM Allocation Breakdown** | `0.85` (~9.2G weights + ~9.5G KV cache) | `0.43 + 0.43 = 0.86` (~9.5G per container) | `0.85` (~4.5G base + ~0.6G LoRAs + ~13.6G KV) |
| **Best Enterprise Scenario** | Deep single-task focus: writing complex modules first, then swapping to simulate/debug | Side-by-side prompting in Open-WebUI (Generate code on `:8000` + Audit logic on `:8001`) | Serving multiple specialized teams (SQL team, Python team, Docs team) from one GPU |

---

### 🔹 Option 1: Sequential 14B Model Swapping (Full GPU Allocation)

#### 🧠 How It Works & VRAM Math
- **Concept:** Dedicates **85% (~18.73 GiB)** of the L4's 22.03 GiB usable VRAM to a single **14.7B parameter 4-bit AWQ model**.
- **VRAM Breakdown:**
  - **Model Weights (4-bit AWQ):** `~9.20 GiB`
  - **PagedAttention KV Cache Pool:** `~8.10 GiB` (supports up to `32,768` context tokens)
  - **CUDA Graphs, PyTorch Activations & Driver Overhead:** `~4.73 GiB`
- **Fast Disk-Cached Swapping:** Because both `Qwen/Qwen2.5-Coder-14B-Instruct-AWQ` and `casperhansen/deepseek-r1-distill-qwen-14b-awq` are stored on `/mnt/disks/workspace/huggingface`, swapping between the Coding Specialist and Reasoning Specialist takes only **15–25 seconds** (no internet download after first pull).

```text
+-----------------------------------------------------------------------+
|                    NVIDIA L4 (22.03 GiB Usable VRAM)                  |
+-----------------------------------------------------------------------+
|  Port 8000: Single 14B AWQ Model (--gpu-memory-utilization 0.85)      |
|  +-------------------------------+---------------------------------+  |
|  | 14B AWQ Weights: ~9.2 GiB     | PagedAttention KV Cache: ~8.1 G |  |
|  +-------------------------------+---------------------------------+  |
|  | CUDA Graphs & Activations (~1.4 GiB) | Free/Driver (~3.3 GiB)   |  |
+-----------------------------------------------------------------------+
```

#### ⌨️ Execution Commands
```bash
# Switch to 14B Coding & Documentation Specialist (Default)
sudo switch-vllm.sh option1 coder

# Switch to 14B Reasoning & Code Simulation Specialist
sudo switch-vllm.sh option1 reasoner
```

#### 🔍 Underlying Docker Command & Flag Reference
```bash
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
```
- `--ipc=host`: Grants shared host memory for PyTorch multiprocess shared-memory tensors.
- `--enable-auto-tool-choice --tool-call-parser hermes`: Enables Open-WebUI agentic tool calls and code execution hooks without triggering `HTTP 400` errors.

---

### 🔹 Option 2: Concurrent Multi-Model Serving (Split-VRAM Architecture)

#### 🧠 How It Works & VRAM Math
- **Concept:** Runs **two independent vLLM Docker containers simultaneously** on the same NVIDIA L4 GPU—binding Model A to **Port `8000`** and Model B to **Port `8001`**.
- **Why Total Utilization Must Stay $\le 0.86$:** Each CUDA process initializes its own PyTorch runtime, cuBLAS handles, and CUDA graph workspace (~1.2–1.5 GiB per container). Setting both containers to `0.43` (`0.43 + 0.43 = 0.86`, or ~19.0 GiB total) leaves ~3.0 GiB of safety margin so the second container never crashes with `RuntimeError: CUDA out of memory` during CUDA graph capture.
- **Two Split-VRAM Sub-Modes Supported:**
  1. **Symmetric Split (`7B Coder` + `7B Reasoner` — Default in `gcp/vLLM`):**
     - **Port `8000` (`vllm-coder-7b`):** `Qwen/Qwen2.5-Coder-7B-Instruct-AWQ` (`--gpu-memory-utilization 0.43` $\approx 9.5\text{ GiB}$: ~4.5 GiB weights + ~5.0 GiB KV cache).
     - **Port `8001` (`vllm-r1-7b`):** `casperhansen/deepseek-r1-distill-qwen-7b-awq` (`--gpu-memory-utilization 0.43` $\approx 9.5\text{ GiB}$: ~4.5 GiB weights + ~5.0 GiB KV cache).
  2. **Asymmetric Split (`14B Coder` + `7B Assistant` — Available in `aws/vLLM/single-instance/compute/switch-vllm.sh`):**
     - **Port `8000` (`vllm-coder-14b`):** `Qwen/Qwen2.5-Coder-14B-Instruct-AWQ` at `--gpu-memory-utilization 0.53` (~11.7 GiB, `8192` ctx).
     - **Port `8001` (`vllm-secondary-7b`):** `Qwen/Qwen2.5-7B-Instruct-AWQ` at `--gpu-memory-utilization 0.28` (~6.2 GiB, `8192` ctx).

```text
+-----------------------------------------------------------------------+
|                    NVIDIA L4 (22.03 GiB Usable VRAM)                  |
+-----------------------------------+-----------------------------------+
|     Port 8000: vLLM Coder 7B      |     Port 8001: vLLM Reasoner 7B   |
|   Util: 0.43 (~9.5 GiB allocated) |   Util: 0.43 (~9.5 GiB allocated) |
|  - Weights (AWQ): ~4.5 GiB        |  - Weights (AWQ): ~4.5 GiB        |
|  - KV Cache Pool: ~5.0 GiB        |  - KV Cache Pool: ~5.0 GiB        |
+-----------------------------------+-----------------------------------+
|         Free / Dual-Process CUDA Driver Overhead (~3.0 GiB)           |
+-----------------------------------------------------------------------+
```

#### ⌨️ Execution & Verification Commands
```bash
# Launch Dual Concurrent 7B Models (Port 8000 & Port 8001)
sudo switch-vllm.sh option2

# Verify Port 8000 (Coding Specialist)
curl -s http://127.0.0.1:8000/v1/models | jq -r '.data[0].id'
# Output: Qwen/Qwen2.5-Coder-7B-Instruct-AWQ

# Verify Port 8001 (Reasoning & Simulation Specialist)
curl -s http://127.0.0.1:8001/v1/models | jq -r '.data[0].id'
# Output: casperhansen/deepseek-r1-distill-qwen-7b-awq
```

---

### 🔹 Option 3: Dynamic Multi-LoRA Serving (Shared Base Model + Hot Adapters)

#### 🧠 How It Works & VRAM Math
- **Concept:** Instead of loading multiple full multi-gigabyte models, **Option 3** loads a single 4-bit quantized base model (`Qwen/Qwen2.5-7B-Instruct-AWQ`, ~4.5 GiB) into VRAM and enables vLLM's **Punica / FlashInfer segmented GEMM Multi-LoRA engine**.
- **Zero-Downtime Hot-Loading:** Using `VLLM_ALLOW_RUNTIME_LORA_UPDATING=True`, you can download fine-tuned LoRA adapters (~50–150 MB each) from Hugging Face to `/mnt/disks/workspace/adapters` and attach or detach them at runtime via HTTP POST requests (`/v1/load_lora_adapter` and `/v1/unload_lora_adapter`) without restarting the container!
- **Per-Request Routing:** When Open-WebUI or an API client sends `"model": "Qwen/Qwen2.5-7B-Instruct-AWQ"`, vLLM runs the base model. When the client sends `"model": "qwen-sql"`, vLLM dynamically applies the `qwen-sql` LoRA weights on the fly.

```text
+-----------------------------------------------------------------------+
|                    NVIDIA L4 (22.03 GiB Usable VRAM)                  |
+-----------------------------------------------------------------------+
|  Port 8000: vLLM Multi-LoRA Engine (--gpu-memory-utilization 0.85)    |
|  +-----------------------------------------------------------------+  |
|  | Shared Base Model: Qwen2.5-7B-Instruct-AWQ (~4.5 GiB)           |  |
|  +--------------------+--------------------+-----------------------+  |
|  | Active LoRA Slot 1 | Active LoRA Slot 2 | Active LoRA Slot 3/4  |  |
|  |   (qwen-sql)       |  (qwen-python)     | (up to --max-loras 4) |  |
|  +--------------------+--------------------+-----------------------+  |
|  | Shared PagedAttention KV Cache Pool (~13.0 GiB -> 16k+ Context) |  |
+-----------------------------------------------------------------------+
```

#### ⌨️ Complete Multi-LoRA Workflow (`switch-vllm.sh`)

1. **Start the Base Server in Multi-LoRA Mode:**
   ```bash
   sudo switch-vllm.sh option3
   ```
   *(Launches `vllm-lora` with `--enable-lora --max-loras 4 --max-lora-rank 32 --max-cpu-loras 16` and `VLLM_ALLOW_RUNTIME_LORA_UPDATING=True`).*

2. **Download & Hot-Load a LoRA Adapter from Hugging Face:**
   ```bash
   sudo switch-vllm.sh load-lora qwen-sql vindows/qwen2.5-7b-text-to-sql
   ```
   *What happens under the hood:*
   - `download_hf_lora()` downloads `adapter_config.json` and `adapter_model.safetensors` into `/mnt/disks/workspace/adapters/qwen-sql`.
   - Sends `POST http://127.0.0.1:8000/v1/load_lora_adapter` with `{"lora_name": "qwen-sql", "lora_path": "/adapters/qwen-sql"}`.

3. **List All Registered Models & Active LoRA Adapters:**
   ```bash
   switch-vllm.sh list-loras
   ```
   *Output:*
   ```text
   === Registered Models & Adapters on Port 8000 ===
   - Qwen/Qwen2.5-7B-Instruct-AWQ
   - qwen-sql
   ```

4. **Query the Hot-Loaded LoRA Adapter Directly:**
   ```bash
   curl -s http://127.0.0.1:8000/v1/chat/completions \
     -H "Content-Type: application/json" \
     -d '{
       "model": "qwen-sql",
       "messages": [
         {"role": "user", "content": "Given table employees(id, name, dept_id, salary), write a SQL query for top 3 earners per department."}
       ],
       "temperature": 0.1
     }' | jq -r '.choices[0].message.content'
   ```

5. **Dynamically Unload an Adapter When Finished:**
   ```bash
   sudo switch-vllm.sh unload-lora qwen-sql
   ```

---

## 💾 4. Storage Architecture & Bind-Mount Design

To prevent the root boot partition from running out of space or inodes during `vllm/vllm-openai:latest` layer extraction (~35 GB uncompressed) and Hugging Face weight downloads, both container runtimes and caches are bind-mounted onto the **150 GB secondary persistent disk (`/mnt/disks/workspace`)**:

```text
/mnt/disks/workspace/
├── huggingface/          # 📦 Model snapshots, safetensor blobs, and tokenizer cache
├── adapters/             # 🔌 Fine-tuned LoRA adapter directories (adapter_config.json, weights)
├── open-webui/           # 🗄️ SQLite databases (webui.db) and user configurations
├── code/                 # 📂 Generated code, docs & simulation outputs (synced to GCS)
├── docker/               # 🐳 Bind-mounted to /var/lib/docker
└── containerd/           # 📦 Bind-mounted to /var/lib/containerd
```

---

## 📂 5. Directory Structure & Compute Variants

```text
gcp/vLLM/
├── README.md                        # 📘 This documentation file
├── command.txt                      # ⌨️ Quick CLI reference commands
├── base-infra/                      # 🛡️ Persistent VPC, Subnet, Firewalls (8000/8080) & IAM SA
│   ├── main.tf
│   └── output.tf
├── compute-prebaked-image/          # ⚡ [Recommended] Fast boot using pre-baked CUDA 12.9 DLVM image
│   ├── main.tf
│   ├── output.tf
│   ├── startup.sh
│   ├── switch-vllm.sh               # Multi-model & LoRA runtime switcher
│   └── vLLM_testing.md              # Engineering root-cause notes & benchmark matrix
└── compute-install-nvidia/          # 🔧 [Alternative] Vanilla Ubuntu 22.04 LTS + NVIDIA 550 driver install
    ├── main.tf
    ├── output.tf
    ├── startup.sh                   # Staged at /usr/local/bin/run_startup.sh (idempotent manual run)
    └── switch-vllm.sh               # Multi-model & LoRA runtime switcher
```

### ⚖️ Comparing `compute-prebaked-image` vs. `compute-install-nvidia`

Both variants share the same `base-infra/` remote state, `g2-standard-8` (1x NVIDIA L4) machine type, 150 GB secondary disk (`/mnt/disks/workspace`), Docker/containerd bind-mounts, `switch-vllm.sh` multi-model switcher, and 30-minute GCS backup timer. Choose the variant that fits your operational and compliance needs:

| Dimension | ⚡ `compute-prebaked-image/` (Recommended) | 🔧 `compute-install-nvidia/` (Vanilla OS Alternative) |
| :--- | :--- | :--- |
| **Base OS Image** | GCP DLVM `common-cu129-ubuntu-2404-nvidia-580` (Ubuntu 24.04) | Standard `ubuntu-os-cloud/ubuntu-2204-lts` (Ubuntu 22.04 LTS) |
| **GPU Driver & CUDA** | Pre-baked NVIDIA Driver `580` + CUDA `12.9` | Installs `nvidia-driver-550-server` + `nvidia-utils-550-server` via `apt` |
| **Google Cloud CLI** | Pre-installed in DLVM image | Installed from Google's APT repository (`google-cloud-cli`) |
| **Startup Execution** | **Automatic on boot** via GCE `startup-script` metadata | **Staged only** at `/usr/local/bin/run_startup.sh` — run manually via SSH |
| **Boot-to-Ready Time** | **Fast (~3–5 min)** after initial image pull | **Slower (~8–12 min)** due to driver/kernel header compilation + optional reboot |
| **Auto-Shutdown Timer** | `shutdown -h +120` (**2 hours**) | `shutdown -h +240` (**4 hours**) |
| **When to Use** | Daily developer spin-ups where fast boot and zero manual steps matter | Enterprise environments requiring vanilla Ubuntu LTS images, pinned driver `550`, or manual pre-execution review |

---

## 🚀 6. Step-by-Step Deployment Guide

### 🛡️ Phase 1: Provision Base Infrastructure (One-Time Setup)

```bash
cd base-infra

PROJECT_ID="YOUR_GCP_PROJECT_ID"
BACKUP_BUCKET="YOUR_GCP_BACKUP_BUCKET"
STATE_BUCKET="YOUR_GCP_TERRAFORM_STATE_BUCKET"
GCP_SSH_USERNAME="<GCP_SSH_USERNAME>"
MY_IP="$(curl -s ifconfig.me)/32"

gcloud storage buckets describe "gs://${STATE_BUCKET}" >/dev/null 2>&1 || \
  gcloud storage buckets create "gs://${STATE_BUCKET}" --location=asia-south1
gcloud storage buckets describe "gs://${BACKUP_BUCKET}" >/dev/null 2>&1 || \
  gcloud storage buckets create "gs://${BACKUP_BUCKET}" --location=asia-south1

terraform init -backend-config="bucket=${STATE_BUCKET}"
terraform validate

terraform plan \
  -var="project_id=${PROJECT_ID}" \
  -var="bucket_name=${BACKUP_BUCKET}" \
  -var="my_ip=${MY_IP}"

terraform apply \
  -var="project_id=${PROJECT_ID}" \
  -var="bucket_name=${BACKUP_BUCKET}" \
  -var="my_ip=${MY_IP}" \
  -auto-approve

cd ..
```

### ⚡ Phase 2A: Provision Daily GPU Compute — `compute-prebaked-image` (Recommended)

Use this option for the fastest, fully automated boot using GCP's pre-baked CUDA 12.9 / NVIDIA 580 Deep Learning VM image:

```bash
cd compute-prebaked-image

terraform init -backend-config="bucket=${STATE_BUCKET}"
terraform validate

terraform apply \
  -var="zone=asia-south1-c" \
  -var="project_id=${PROJECT_ID}" \
  -var="state_bucket_name=${STATE_BUCKET}" \
  -var="ssh_username=${GCP_SSH_USERNAME}" \
  -var="ssh_public_key_path=~/.ssh/id_rsa.pub" \
  -auto-approve

cd ..
```

### 🔧 Phase 2B: Provision Daily GPU Compute — `compute-install-nvidia` (Vanilla Ubuntu 22.04 LTS)

Use this alternative when you prefer a clean `ubuntu-2204-lts` image and want full control over NVIDIA driver installation (`nvidia-driver-550-server`) and startup execution.

> [!IMPORTANT]
> **Staged-Only Bootstrap Design:** Unlike `compute-prebaked-image`, `compute-install-nvidia/main.tf` **does not auto-execute** `startup.sh` on boot. Instead, the GCE metadata bootstrap downloads `run_startup_script_payload` to `/usr/local/bin/run_startup.sh` (`chmod +x`) so you can inspect and run it interactively via SSH (and reboot cleanly if the newly installed NVIDIA 550 kernel module requires a kernel reload).

1. **Provision the VM and 150 GB Secondary Disk:**
   ```bash
   cd compute-install-nvidia

   terraform init -backend-config="bucket=${STATE_BUCKET}"
   terraform validate

   terraform apply \
     -var="zone=asia-south1-c" \
     -var="project_id=${PROJECT_ID}" \
     -var="state_bucket_name=${STATE_BUCKET}" \
     -var="ssh_username=${GCP_SSH_USERNAME}" \
     -var="ssh_public_key_path=~/.ssh/id_rsa.pub" \
     -auto-approve

   # Capture the VM's public IP
   VM_IP=$(terraform output -raw public_ip)
   cd ..
   ```

2. **SSH into the VM and Execute the Staged Setup Script:**
   ```bash
   ssh -i ~/.ssh/id_rsa "${GCP_SSH_USERNAME}@${VM_IP}"

   # Run the staged bootstrap script (mounts 150 GB disk, installs gcloud CLI,
   # NVIDIA 550 server driver, Docker, NVIDIA Container Toolkit, vLLM, and Open-WebUI)
   sudo /usr/local/bin/run_startup.sh
   ```

3. **If the Newly Installed NVIDIA 550 Kernel Module Requires a Reboot:**
   Because `nvidia-driver-550-server` compiles and registers kernel modules against `linux-headers-$(uname -r)`, Docker `--gpus all` may report a driver/library mismatch until the kernel reloads the new module. Because `/usr/local/bin/run_startup.sh` is **fully idempotent**, simply reboot and re-run it:
   ```bash
   sudo reboot
   # After reconnecting via SSH:
   nvidia-smi                           # Confirm L4 GPU + Driver 550 are active
   sudo /usr/local/bin/run_startup.sh   # Skips already-installed packages, starts vLLM + Open-WebUI
   ```

4. **Copy `switch-vllm.sh` to the VM (Optional — for Multi-Model / LoRA Switching):**
   ```bash
   scp -i ~/.ssh/id_rsa compute-install-nvidia/switch-vllm.sh "${GCP_SSH_USERNAME}@${VM_IP}:~/"
   ssh -i ~/.ssh/id_rsa "${GCP_SSH_USERNAME}@${VM_IP}" "sudo mv ~/switch-vllm.sh /usr/local/bin/switch-vllm.sh && sudo chmod +x /usr/local/bin/switch-vllm.sh"
   ```

---

## 🖥️ 7. Open-WebUI Configuration for Multi-Model Serving

> 📖 For full Open-WebUI user onboarding, RBAC permissions, RAG setup, and model parameter tuning, see the dedicated [**openwebui.md**](../../openwebui.md) guide at the repository root.

1. Navigate to `http://<INSTANCE_PUBLIC_IP>:8080`.
2. Open **Admin Panel $\rightarrow$ Settings $\rightarrow$ Connections**.
3. Under **OpenAI API Connections**:
   - **Connection 1:** `http://127.0.0.1:8000/v1` *(Active for Options 1, 2, and 3)*
   - **Connection 2:** `http://127.0.0.1:8001/v1` *(Add for Option 2 Concurrent Split-VRAM)*
4. Click the **Refresh / Verify** icon to sync models.
5. In the chat interface, select models from the top-left dropdown, or click the **`+`** icon in **Option 2** to run **side-by-side evaluations** (e.g., `Qwen2.5-Coder-7B` generating code on `:8000` while `DeepSeek-R1-7B` simulates and audits the logic on `:8001`).

---

## 🛠️ 8. Troubleshooting Common vLLM Errors & Engineering Fixes

| 🚨 Error / Symptom | 🔍 Root Cause | 🛠️ Fix Implemented in This Repo |
| :--- | :--- | :--- |
| **1. Root Volume Disk Exhaustion**<br>`write /var/lib/containerd/... no space left on device` | `vllm/vllm-openai:latest` layers uncompress to **~35 GB**, exceeding free space on a 50 GB root disk. | Relocated both `/var/lib/docker` and `/var/lib/containerd` via `mount --bind` to `/mnt/disks/workspace` in `startup.sh`. |
| **2. CUDA Out of Memory (OOM) on 14B Native Models**<br>`torch.OutOfMemoryError: CUDA out of memory` | In `BF16`, 14.7B parameters consume **~29.4 GB** of raw memory, exceeding the L4's 24 GB physical capacity. | Migrated to **4-bit AWQ** models (`--quantization awq`), reducing weight footprint to **~9.2 GB** and leaving ample KV cache headroom. |
| **3. Non-Interactive GPG Failures in Startup Scripts**<br>`gpg: cannot open '/dev/tty': No such device or address` | `gpg --dearmor` prompts for interactive overwrite confirmation when run by the systemd metadata agent. | Enforced non-interactive mode using `gpg --batch --yes --dearmor` when installing the NVIDIA Container Toolkit keyring. |
| **4. Open-WebUI Tool Choice Incompatibility**<br>`HTTP 400: "auto" tool choice requires --enable-auto-tool-choice and --tool-call-parser to be set` | Open-WebUI sends `tool_choice: "auto"` by default for chat sessions with tool/function support. | Appended `--enable-auto-tool-choice` and `--tool-call-parser hermes` to the vLLM container arguments. |
| **5. Orphaned `VLLM::EngineCore` Processes**<br>`ValueError: No available memory for the cache blocks. Estimated maximum model length is 1456.` | Background `VLLM::EngineCore` processes occasionally survive `docker rm -f`, locking 14+ GB of VRAM. | `cleanup_gpu()` in `switch-vllm.sh` scans `nvidia-smi` for orphaned `vllm` PIDs and executes `kill -9 <PID>` before launching new containers. |
| **6. Concurrent Split-VRAM CUDA Fragmentation Crash**<br>`RuntimeError: CUDA error: out of memory` when launching 2nd container | Allocating `0.45+` per container leaves insufficient headroom for PyTorch CUDA context & NCCL buffers (~2.2 GiB overhead). | Capped total dual-container allocation to `0.43 + 0.43 = 0.86` (~19.0 GiB total), leaving ~3.0 GiB for CUDA driver & runtime overhead. |

---

## 🧹 9. Verification, Backups and Resource Cleanup

- **Verify Startup Script Logs (Inside GCE VM):**
  ```bash
  sudo journalctl -u google-startup-scripts.service
  # Re-run startup script manually if needed (compute-prebaked-image):
  sudo google_metadata_script_runner startup
  # Run/re-run staged setup script (compute-install-nvidia):
  sudo /usr/local/bin/run_startup.sh
  ```
- **Periodic GCS Sync:** `llm-backup.timer` runs `/usr/local/bin/backup_workspace.sh` every **30 minutes**, backing up `webui.db` and `/mnt/disks/workspace/code` to `gs://<BUCKET_NAME>/YYYY-MM-DD/`.
- **Auto-Shutdown Guardrail:** `shutdown -h +120` (**2 hours** in `compute-prebaked-image`) or `shutdown -h +240` (**4 hours** in `compute-install-nvidia`) prevents forgotten idle GPU instances. Check with `sudo shutdown --show` or cancel with `sudo shutdown -c`.
- **No automated vLLM teardown script is included.** The current variants do not snapshot and restore the cache disk automatically. Back up or manually snapshot any data you need before destroying compute resources.


---

© 2026 Saurabh Sinha ([DigitalCloudNest.com](https://DigitalCloudNest.com)). All rights reserved.
