# ⚡ Self-Hosted Multi-Model vLLM + Open-WebUI on AWS (`ap-south-1`)

![Engine](https://img.shields.io/badge/Inference-vLLM_(OpenAI_API)-FF6F00)
![Instance](https://img.shields.io/badge/EC2-g5.2xlarge_(8_vCPU_%7C_32GB_RAM)-FF9900?logo=amazonaws&logoColor=white)
![GPU](https://img.shields.io/badge/GPU-NVIDIA_A10G_(24GB_VRAM)-76B900?logo=nvidia&logoColor=white)
![Quantization](https://img.shields.io/badge/Quantization-4--bit_AWQ_%2B_LoRA-9C27B0)

This directory contains the Terraform Infrastructure-as-Code (IaC) and dynamic runtime orchestration scripts (`switch-vllm.sh`) to deploy a **Production-Grade, Multi-Model vLLM Inference Server** with **Open-WebUI** on an AWS `g5.2xlarge` (1x NVIDIA A10G 24GB GPU) instance in Mumbai (`ap-south-1`).

> 🔗 **Related Guides:** [🚀 Overall AWS README](../README.md) | [🦙 AWS Ollama Guide](../ollama/README.md) | [📚 LLM Models & Architecture Deep-Dive](../../LLM_Models.md) | [🖥️ Open-WebUI Usage Guide](../../openwebui.md)

The deployment instructions below cover `single-instance/`. The two-node configurations are located under `multi-instance/` in `compute-vLLM/` and `compute-vLLM-LoRA/`; each variant has its own `base-infra/` directory. Run Terraform from the specific variant directory, not from `aws/vLLM/`.

---

## 🖥️ 1. Hardware & Platform Specifications

| ⚙️ Parameter | 📋 Specification | 📝 Engineering Notes |
| :--- | :--- | :--- |
| **EC2 Instance Type** | `g5.2xlarge` | 8 vCPUs, 32 GB System RAM |
| **GPU Accelerator** | 1x NVIDIA A10G (Ampere) | 24 GB GDDR6 (**22.49 GiB usable CUDA VRAM**, **600 GB/s bandwidth**) |
| **Base AMI** | AWS Deep Learning OSS Nvidia Driver AMI | Ubuntu 22.04 with PyTorch, NVIDIA Drivers & Container Toolkit pre-baked |
| **Root EBS Volume** | 100 GB `gp3` | OS runtime (`delete_on_termination = true`) |
| **Secondary Persistent Volume** | 150 GB `gp3` (`llm-vllm-cache-vol`) | Mounted at `/mnt/disks/workspace` (Re-hydrated from EBS snapshot) |
| **Inference Engine** | `vllm/vllm-openai:latest` | OpenAI-compatible API server on port `8000` (and `8001` in Split-VRAM mode) |
| **Web Interface** | `ghcr.io/open-webui/open-webui:main` | Deployed on port `8080` with Hermes tool-calling support |
| **Terraform State Backend** | AWS S3 Backend | Configure your S3 state bucket with `terraform init -backend-config="bucket=<YOUR_AWS_TERRAFORM_STATE_BUCKET>"` |

---

## 🧠 2. vLLM Models & VRAM Budgeting Matrix (NVIDIA A10G — 24GB VRAM)

The NVIDIA A10G provides **22.49 GiB (`23,028 MiB`)** of usable CUDA memory. Using `switch-vllm.sh`, you can run single 14B models at 32k context, dual concurrent models (**Symmetric 7B+7B** or **Asymmetric 14B+7B**), or Dynamic Multi-LoRA:

| 🤖 Hugging Face Model ID | 📏 Params | 🗜️ Quantization | 💾 Weight Size | 🎛️ `--gpu-memory-utilization` | 📐 `--max-model-len` | 🔌 Port | 🎯 Serving Mode & Use Case |
| :--- | :---: | :---: | :---: | :---: | :---: | :---: | :--- |
| `Qwen/Qwen2.5-Coder-14B-Instruct-AWQ` | 14.7B | `awq` (4-bit) | ~9.2 GiB | `0.85` (~19.1 GiB) | `32768` | `8000` | 🏆 **Option 1 (`coder`):** Full-GPU 32k-context coding & documentation specialist. |
| `casperhansen/deepseek-r1-distill-qwen-14b-awq` | 14.7B | `awq` (4-bit) | ~9.2 GiB | `0.85` (~19.1 GiB) | `32768` | `8000` | 🧠 **Option 1 (`reasoner`):** Full-GPU 32k-context reasoning & code simulation engine. |
| `Qwen/Qwen2.5-Coder-7B-Instruct-AWQ` | 7.6B | `awq` (4-bit) | ~4.5 GiB | `0.43` (~9.7 GiB) | `32768` | `8000` | ⚡ **Option 2 (`symmetric` A):** Concurrent 32k coding model alongside Reasoner 7B. |
| `casperhansen/deepseek-r1-distill-qwen-7b-awq` | 7.6B | `awq` (4-bit) | ~4.5 GiB | `0.43` (~9.7 GiB) | `32768` | `8001` | 🔍 **Option 2 (`symmetric` B):** Concurrent 32k reasoning model alongside Coder 7B. |
| `Qwen/Qwen2.5-Coder-14B-Instruct-AWQ` | 14.7B | `awq` (4-bit) | ~9.2 GiB | `0.53` (~11.9 GiB) | `8192` | `8000` | ⚖️ **Option 2 (`asymmetric` A):** Runs **14B Coder** concurrently with a 7B assistant! |
| `Qwen/Qwen2.5-7B-Instruct-AWQ` | 7.6B | `awq` (4-bit) | ~4.5 GiB | `0.28` (~6.3 GiB) | `8192` | `8001` | ⚖️ **Option 2 (`asymmetric` B):** Secondary 7B model paired alongside the 14B Coder. |
| `Qwen/Qwen2.5-7B-Instruct-AWQ` (+ LoRAs) | 7.6B | `awq` + LoRA | ~4.5 GiB | `0.85` (~19.1 GiB) | `32768` | `8000` | 🔌 **Option 3 (`vllm-lora`):** 32k base model + up to 4 active hot-swappable LoRAs. |

---

## 🎛️ 3. Deep-Dive: Three Multi-Model Serving Architectures (`switch-vllm.sh`)

`aws/vLLM/single-instance/compute/switch-vllm.sh` provides **four distinct operational configurations** across the three architectural options:

```mermaid
flowchart TB
    subgraph Opt1["1️⃣ Option 1: Sequential 14B Swap (85% VRAM - 32k Context)"]
        direction LR
        O1A["🤖 Qwen2.5-Coder-14B-AWQ<br/>Port 8000 - Util: 0.85 - 32k ctx"] <-->|"switch-vllm.sh option1 (coder / reasoner)"| O1B["🧠 DeepSeek-R1-14B-AWQ<br/>Port 8000 - Util: 0.85 - 32k ctx"]
    end

    subgraph Opt2Sym["2️⃣A Option 2 Symmetric Split: Dual 7B @ 32k Context (0.43 + 0.43 = 0.86)"]
        direction LR
        O2SA["⚡ Port 8000: Coder 7B AWQ<br/>Util: 0.43 (~9.7 GiB) - 32k ctx"] --- O2SB["🔍 Port 8001: Reasoner 7B AWQ<br/>Util: 0.43 (~9.7 GiB) - 32k ctx"]
    end

    subgraph Opt2Asym["2️⃣B Option 2 Asymmetric Split: 14B Coder + 7B General @ 8k Context (0.53 + 0.28 = 0.81)"]
        direction LR
        O2AA["🏋️ Port 8000: Coder 14B AWQ<br/>Util: 0.53 (~11.9 GiB) - 8k ctx"] --- O2AB["💬 Port 8001: Qwen2.5 7B AWQ<br/>Util: 0.28 (~6.3 GiB) - 8k ctx"]
    end

    subgraph Opt3["3️⃣ Option 3: Dynamic Multi-LoRA (Shared 7B Base @ 32k + Runtime HF Adapters)"]
        direction TB
        Base["🧱 Base Model: Qwen2.5-7B-Instruct-AWQ (Port 8000 - Util: 0.85 - 32k ctx)"]
        L1["🔌 LoRA 1: qwen-sql"]
        L2["🔌 LoRA 2: qwen-python"]
        L3["🔌 LoRA 3: api-docs"]
        Base --> L1
        Base --> L2
        Base --> L3
    end
```

---

### 🔹 Option 1: Sequential 14B Model Swapping (`32k` Context)

- Dedicates **85% (~19.1 GiB)** of the A10G's VRAM to a single **14B 4-bit AWQ model** with a full **32,768-token context window**.
- **Commands:**
  ```bash
  # Launch 14B Coding Specialist (Qwen2.5-Coder-14B-Instruct-AWQ) on port 8000
  sudo ./switch-vllm.sh option1 coder

  # Swap in ~20s to 14B Reasoning/Simulation Specialist (DeepSeek-R1-Distill-Qwen-14B-AWQ)
  sudo ./switch-vllm.sh option1 reasoner
  ```

---

### 🔹 Option 2: Concurrent Split-VRAM (`symmetric` vs. `asymmetric`)

`switch-vllm.sh` in the AWS folder uniquely supports **two Split-VRAM modes** on the single 24GB A10G GPU:

#### Mode 2A: Symmetric Split (`7B Coder` + `7B Reasoner` at `32k` Context Each)
Allocates `0.43` (~9.7 GiB) to each 7B AWQ model. Because 7B AWQ weights only consume ~4.5 GiB, the remaining ~5.2 GiB per container supports a full **32,768-token context window** on both endpoints simultaneously!
```bash
sudo ./switch-vllm.sh option2 symmetric
```

#### Mode 2B: Asymmetric Split (`14B Coder` + `7B Assistant` at `8k` Context Each)
Want **14B coding intelligence** without giving up a simultaneous second model? The **Asymmetric Split** allocates **`0.53` (~11.9 GiB)** to `Qwen2.5-Coder-14B-Instruct-AWQ` on Port `8000` (~9.2 GiB weights + ~2.7 GiB KV cache for `8192` tokens) and **`0.28` (~6.3 GiB)** to `Qwen2.5-7B-Instruct-AWQ` on Port `8001` (~4.5 GiB weights + ~1.8 GiB KV cache for `8192` tokens):

```text
+-----------------------------------------------------------------------+
|              NVIDIA A10G (22.49 GiB Usable CUDA VRAM)                 |
+---------------------------------------+-------------------------------+
|   Port 8000: vLLM Coder 14B AWQ       |  Port 8001: Qwen2.5 7B AWQ    |
|   Util: 0.53 (~11.9 GiB allocated)    |  Util: 0.28 (~6.3 GiB alloc)  |
|   - Weights: ~9.2 GiB                 |  - Weights: ~4.5 GiB          |
|   - KV Cache (8k ctx): ~2.7 GiB       |  - KV Cache (8k ctx): ~1.8 G  |
+---------------------------------------+-------------------------------+
|            Free / Dual-Process CUDA Runtime Overhead (~4.3 GiB)       |
+-----------------------------------------------------------------------+
```

```bash
sudo ./switch-vllm.sh option2 asymmetric
```

---

### 🔹 Option 3: Dynamic Multi-LoRA Serving (`32k` Context + Hot-Loading)

Keeps `Qwen/Qwen2.5-7B-Instruct-AWQ` pinned in VRAM at `32,768` context (`--enable-lora --max-loras 4 --max-lora-rank 32 --max-cpu-loras 16`) with `VLLM_ALLOW_RUNTIME_LORA_UPDATING=True`:

```bash
# 1. Start Base Server in Dynamic Multi-LoRA Mode
sudo ./switch-vllm.sh option3

# 2. Fetch a LoRA Adapter from Hugging Face & Hot-Load via HTTP API
sudo ./switch-vllm.sh load-lora qwen-sql vindows/qwen2.5-7b-text-to-sql

# 3. Inspect Loaded Base Model & Adapters
./switch-vllm.sh list-loras

# 4. Unload Adapter Dynamically Without Stopping vLLM
sudo ./switch-vllm.sh unload-lora qwen-sql
```

---

## 🔧 4. AWS Nitro NVMe Volume Detection & Bind-Mount Architecture

On AWS Nitro-based `g5.2xlarge` instances, block devices attached in Terraform as `/dev/xvdf` are presented to Ubuntu as NVMe namespaces (`/dev/nvme1n1` or `/dev/nvme2n1`), and the kernel does **not** guarantee which NVMe number maps to the root volume vs. the secondary 150 GB volume across boots.

To guarantee 100% deterministic mounting, `compute/main.tf` passes `VOLUME_ID = replace(aws_ebs_volume.model_cache.id, "-", "")` into `startup.sh`, which executes a **3-Method NVMe Resolver**:

```mermaid
flowchart LR
    Boot["🚀 startup.sh"] --> M1{"Method A:<br/>/sbin/ebsnvme-id /dev/nvme*n1<br/>Matches exact Terraform VOLUME_ID?"}
    M1 -->|"Match Found"| Mount["💾 Format (if new) & Mount<br/>to /mnt/disks/workspace"]
    M1 -->|"No"| M2{"Method B:<br/>lsblk -dn -o NAME,SIZE<br/>Matches 150G volume?"}
    M2 -->|"Match Found"| Mount
    M2 -->|"No"| M3["Method C:<br/>Fallback to /dev/xvdf"] --> Mount
    Mount --> Bind["🐳 mount --bind /var/lib/docker<br/>& /var/lib/containerd"]
```

---

## 🚀 5. Step-by-Step Deployment Guide

Set environment-specific values before deployment:

```bash
STATE_BUCKET="YOUR_AWS_TERRAFORM_STATE_BUCKET"
BACKUP_BUCKET="YOUR_AWS_BACKUP_BUCKET"
AWS_KEY_NAME="YOUR_EC2_KEY_PAIR_NAME"
```

The S3 state bucket is supplied to `terraform init` with `-backend-config` because Terraform backend blocks cannot reference normal input variables. Use a distinct state bucket (or distinct backend key/prefix) for each deployment variant.

### 🛡️ Phase 1: One-Time Base Infrastructure Setup (`single-instance/base-infra/`)

```bash
cd single-instance/base-infra

terraform init -backend-config="bucket=${STATE_BUCKET}"
terraform validate

MY_IP="$(curl -s ifconfig.me)/32"

terraform plan -var="my_ip=$MY_IP" -var="backup_bucket_name=${BACKUP_BUCKET}"
terraform apply -var="my_ip=$MY_IP" -var="backup_bucket_name=${BACKUP_BUCKET}" -auto-approve

cd ../..
```

### ⚡ Phase 2A: Single-Instance GPU Spin-Up (`single-instance/compute/`)

```bash
cd single-instance/compute

terraform init -backend-config="bucket=${STATE_BUCKET}"
terraform plan -var="state_bucket_name=${STATE_BUCKET}" -var="key_name=${AWS_KEY_NAME}" -var="az=ap-south-1b"
terraform apply -var="state_bucket_name=${STATE_BUCKET}" -var="key_name=${AWS_KEY_NAME}" -var="az=ap-south-1b" -auto-approve

cd ../..
```

### ⚡ Phase 2B: Multi-Instance + ALB Spin-Up (`multi-instance/`)

After deploying `multi-instance/base-infra/`, choose either **`compute-vLLM/`** (dedicated 14B Coder on Node 0 + 14B DeepSeek-R1 on Node 1 behind an ALB) or **`compute-vLLM-LoRA/`** (same two-node cluster with automatic Hugging Face LoRA hot-loading):

```bash
# Option A: Standard Two-Node vLLM Cluster
cd multi-instance/compute-vLLM
terraform init -backend-config="bucket=${STATE_BUCKET}"
terraform apply -var="state_bucket_name=${STATE_BUCKET}" -var="key_name=${AWS_KEY_NAME}" -auto-approve
cd ../..

# Option B: Two-Node vLLM + Dynamic LoRA Cluster
cd multi-instance/compute-vLLM-LoRA
terraform init -backend-config="bucket=${STATE_BUCKET}"
terraform apply -var="state_bucket_name=${STATE_BUCKET}" -var="key_name=${AWS_KEY_NAME}" -auto-approve
cd ../..
```
> 💡 **Production Hardening Built into `startup.sh`:**
> - **Prefetch Model Loading:** Uses `--safetensors-load-strategy=prefetch` for faster safetensors loading from EBS into A10G VRAM.
> - **Idempotent Container Checks:** Inspects existing `vllm` and `open-webui` containers and arguments before recreating them, with up to 3,600s startup polling and immediate crash detection.
> - **Per-Node EBS Snapshot Re-hydration (Multi-Instance):** `compute-vLLM/` and `compute-vLLM-LoRA/` automatically restore per-node snapshots (`llm-model-cache-snapshot-node-0` and `llm-model-cache-snapshot-node-1`), falling back gracefully to legacy `llm-model-cache-snapshot` if present.
> - **Automatic Security Group Rules:** Rules for **ALB $\rightarrow$ Port `8080`** and **inter-node vLLM Port `8000`** (`self = true`) are provisioned automatically. Connect Node 1's private IP (`http://<node_2_private_ip>:8000/v1`) in Open-WebUI Connections to query both 14B models side-by-side!

---

## 🔍 6. Post-Deployment Verification Checklist

SSH into the running `g5.2xlarge` instance (`ssh -i <PATH_TO_EC2_PRIVATE_KEY> ubuntu@<PUBLIC_IP>`) and run:

1. **📜 Verify Cloud-Init Startup Completion:**
   ```bash
   sudo tail -n 15 /var/log/cloud-init-output.log
   ```
   *Expected:* Ends with `Startup script execution complete.`

2. **💾 Verify EBS NVMe Mount & Docker Bind-Mounts:**
   ```bash
   df -h / /mnt/disks/workspace /var/lib/docker /var/lib/containerd
   ```
   *Expected:* `/` (`100G` root disk) has `~80G+` free, while `/mnt/disks/workspace`, `/var/lib/docker`, and `/var/lib/containerd` all map to the `150G` NVMe EBS volume.

3. **🎮 Verify NVIDIA A10G GPU & VRAM Allocation:**
   ```bash
   nvidia-smi
   ```
   *Expected:* Shows `NVIDIA A10G` with `~19800MiB / 23028MiB` allocated to `VLLM::EngineCore`.

4. **⚡ Test vLLM OpenAI Chat Completion Endpoint:**
   ```bash
   curl -s http://127.0.0.1:8000/v1/chat/completions \
     -H "Content-Type: application/json" \
     -d '{
       "model": "Qwen/Qwen2.5-Coder-14B-Instruct-AWQ",
       "messages": [{"role": "user", "content": "Write a one-line Python list comprehension for even squares up to 10."}],
       "max_tokens": 64
     }' | jq -r '.choices[0].message.content'
   ```

5. **⏲️ Verify S3 Backup Timer & 4-Hour Safety Auto-Shutdown:**
   ```bash
   systemctl list-timers llm-backup.timer
   cat /run/systemd/shutdown/scheduled
   # To cancel auto-shutdown if extending your session:
   sudo shutdown -c
   ```

---

## 🧹 7. Automated Checkpointed Teardown & Per-Node EBS Snapshots

Run the matching teardown script from the variant directory (`single-instance/` or `multi-instance/`) after exporting your environment variables:

```bash
export STATE_BUCKET="YOUR_AWS_TERRAFORM_STATE_BUCKET"
export AWS_KEY_NAME="YOUR_EC2_KEY_PAIR_NAME"
export SSH_KEY_PATH="<PATH_TO_EC2_PRIVATE_KEY>"

# Single-Instance (from aws/vLLM/single-instance/):
chmod +x teardown.sh && ./teardown.sh

# Multi-Instance (from aws/vLLM/multi-instance/):
chmod +x teardown-vLLM.sh teardown-vLLM-LoRA.sh
./teardown-vLLM.sh        # For compute-vLLM/ (checkpoint: .teardown-vllm_checkpoint)
./teardown-vLLM-LoRA.sh   # For compute-vLLM-LoRA/ (checkpoint: .teardown-vllm-lora_checkpoint)
```

- **Single-Instance (`teardown.sh`):** Triggers final S3 backup (`backup_workspace.sh`), snapshots the 150 GB EBS volume (`llm-model-cache-snapshot`), prunes older snapshots (retaining latest 2), and runs `terraform destroy` on `./compute`.
- **Multi-Instance (`teardown-vLLM.sh` / `teardown-vLLM-LoRA.sh`):** Uses a per-script checkpoint file for fault-tolerant resume, runs node-scoped S3 backups on both nodes (`node-0` & `node-1`), creates **parallel per-node EBS snapshots** (`llm-model-cache-snapshot-node-0` & `llm-model-cache-snapshot-node-1`), prunes older snapshots per node (retaining the latest completed snapshot), and destroys the compute + ALB stack while leaving `base-infra` intact.


---

© 2026 Saurabh Sinha ([DigitalCloudNest.com](https://DigitalCloudNest.com)). All rights reserved.
