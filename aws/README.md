# 🚀 Enterprise Self-Hosted LLM Platform on Amazon Web Services (AWS)

![Cloud](https://img.shields.io/badge/AWS_Region-ap--south--1_(Mumbai)-FF9900?logo=amazonaws&logoColor=white)
![GPU](https://img.shields.io/badge/GPU-NVIDIA_A10G_(24GB_VRAM)-76B900?logo=nvidia&logoColor=white)
![Instance](https://img.shields.io/badge/EC2-g5.xlarge_%7C_g5.2xlarge-EC7211)
![IaC](https://img.shields.io/badge/IaC-Terraform_%3E%3D1.3_(S3_Backend)-7B42BC?logo=terraform&logoColor=white)
![Engines](https://img.shields.io/badge/Engines-Ollama_%7C_vLLM-FF6F00)
![UI](https://img.shields.io/badge/Frontend-Open_WebUI_(:8080)-000000)

An automated, repeatable, and cost-optimized Infrastructure-as-Code (Terraform) platform for deploying **Self-Hosted Multi-Model Large Language Models (LLMs)** on AWS EC2 `G5` GPU instances (`g5.xlarge` and `g5.2xlarge` powered by **1x NVIDIA A10G 24GB VRAM**) in the **Mumbai (`ap-south-1`)** region.

> 📚 **Companion Technical Guides:**
> - [**LLM_Models.md**](../LLM_Models.md) — Genesis of LLMs, Model Taxonomies, Quantization (AWQ/GGUF), Ollama vs. vLLM Internals, LLM Performance, and Enterprise Observability.
> - [**openwebui.md**](../openwebui.md) — Open-WebUI Administration, User Onboarding (RBAC), Model Onboarding, Side-by-Side Multi-Model Evaluation, IDE Integration, and Parameter Tuning.
> - [**GCP Platform Guide**](../gcp/README.md) — Equivalent deployment architecture for Google Cloud Platform (`asia-south1`).

---

## 🎯 1. Executive Summary & Enterprise Business Case

Enterprises building software, generating technical documentation, and simulating code execution face strict data governance and cost predictability challenges when using third-party frontier LLM APIs. This AWS platform delivers a **private, scale-to-zero GPU workspace**:

| 🏛️ Business Driver | ⚠️ Challenge with Public Frontier APIs | ✅ Our Self-Hosted AWS Solution |
| :--- | :--- | :--- |
| **🔒 a. Data Privacy & Security** | Proprietary source code, architecture blueprints, and database schemas leave your AWS security boundary when sent to external SaaS APIs. | **100% VPC Data Sovereignty:** Models execute locally inside a dedicated AWS VPC (`10.0.0.0/16`). Security Groups lock ingress (`22`, `8080`, `11434`) to your authorized `/32` IP, and all weights, prompts, SQLite chat histories, and generated code stay in your private S3 bucket and EBS snapshots. |
| **💰 b. Token Budget Predictability** | High-context code generation, repository-wide documentation, and multi-turn debugging cause unpredictable monthly token bills. | **Zero Token Metering:** Unlimited input/output tokens at a flat EC2 hourly rate. Run continuous code simulations, RAG queries, and multi-model comparisons with zero per-token surcharge. |
| **📉 c. Ephemeral Infra Cost Control** | Running a `g5.xlarge` / `g5.2xlarge` instance 24/7 costs ~$800–$1,000/month even when engineers only use it a few hours a day. | **Decoupled Two-Tier IaC:** Separates zero-cost base networking/IAM/S3 (`base-infra`) from hourly EC2 GPU compute (`compute`). Spin up the GPU node for 2–3 hours/day and destroy it via `./teardown.sh` while preserving all models and chat state via EBS snapshots. |
| **⏱️ d. Automated Idle / Duration Shutdown** | Developers may forget to stop or terminate expensive GPU instances at the end of a sprint session. | **Kernel-Level Auto-Shutdown Guardrail:** Every EC2 instance registers `shutdown -h +120` (2 hrs) or `shutdown -h +240` (4 hrs) on boot, ensuring automatic termination of compute billing if left unattended. |
| **⚙️ e. Dual Inference Engine Flexibility** | Teams need both simple single-command GGUF model serving and high-concurrency OpenAI-compatible serving. | **Ollama & vLLM Stacks:** Supports **Ollama** (Single-Node or Multi-Node ALB cluster) and **vLLM** (supporting 14B AWQ Sequential Swap, Symmetric/Asymmetric Split-VRAM, and Dynamic Multi-LoRA hot-loading). |
| **🖥️ f. Unified Chat & Workspace UI** | Engineers need an intuitive web interface to compare models side-by-side, organize prompts, and run code simulations. | **Open-WebUI Control Plane:** Pre-configured Docker container on port `8080` backed by persistent SQLite storage (`/mnt/disks/workspace/open-webui/webui.db`) with automatic 30-minute S3 backups. |

---

## 🏗️ 2. High-Level AWS Architecture & Multi-AZ Design

To protect against GPU capacity stockouts in any single availability zone, `base-infra` provisions public subnets across **all three Mumbai Availability Zones (`ap-south-1a`, `ap-south-1b`, `ap-south-1c`)**, allowing `compute` to launch in whichever AZ has immediate `G5` GPU availability.

```mermaid
flowchart TB
    subgraph Admin["💻 Engineer Workstation"]
        Browser["🌐 Browser (Open-WebUI :8080 / ALB :80)"]
        CLI["⌨️ Terraform / AWS CLI / teardown.sh"]
    end

    subgraph AWS["☁️ AWS Region: Mumbai (ap-south-1)"]
        subgraph BaseInfra["🛡️ Base Infrastructure (base-infra/ — Persistent & $0/hr Idle)"]
            VPC["🌐 Custom VPC (10.0.0.0/16) + Internet Gateway"]
            Subnets["🔀 Multi-AZ Public Subnets<br/>• ap-south-1a (10.0.1.0/24)<br/>• ap-south-1b (10.0.2.0/24)<br/>• ap-south-1c (10.0.3.0/24)"]
            SG["🔥 Security Group (llm-gpu-sg)<br/>SSH (:22), WebUI (:8080), API (:8000/:11434)"]
            IAM["🔑 IAM Instance Profile<br/>(llm-gpu-instance-profile -> S3 Access)"]
        end

        subgraph Compute["⚡ Ephemeral Compute Layer (compute/ — Created on Demand & Destroyed Daily)"]
            EC2["🖥️ EC2 G5 GPU Instance (g5.xlarge / g5.2xlarge)<br/>1x NVIDIA A10G (24GB GDDR6 VRAM)<br/>Deep Learning OSS Nvidia Driver AMI (Ubuntu 22.04)"]
            Engine["🧠 Inference Engine<br/>Ollama (:11434) OR vLLM (:8000 / :8001)"]
            WebUI["💬 Open-WebUI Container (:8080)"]
            Timers["⏲️ Systemd Timers<br/>• 30m S3 Backup (llm-backup.timer)<br/>• Auto-Shutdown (+120m / +240m)"]

            subgraph EBS["💾 Secondary 150GB gp3 EBS Volume (/mnt/disks/workspace)"]
                Weights["📦 ollama/ or huggingface/<br/>(Cached Model Weights)"]
                ChatDB["🗄️ open-webui/webui.db<br/>(SQLite Chat History & Memory)"]
                CodeDir["📂 code/<br/>(Generated Code, Docs & Simulations)"]
                DockerRoot["🐳 docker/ & containerd/<br/>(Bind-Mounted Layer Storage)"]
            end
        end

        subgraph Persistence["🗄️ Long-Term AWS Persistence (Survives Teardown)"]
            S3State["🪣 S3 State Bucket (s3://YOUR_AWS_TERRAFORM_STATE_BUCKET)<br/>├── base-infra/terraform.tfstate<br/>└── compute/terraform.tfstate"]
            S3Backup["🪣 S3 Backup Bucket (s3://YOUR_AWS_BACKUP_BUCKET)<br/>├── YYYY-MM-DD/chat/webui.db<br/>├── YYYY-MM-DD/code/*<br/>└── scripts/install.sh (Installer fallback)"]
            Snap["📸 AWS EBS Snapshot<br/>(tag:Name = llm-model-cache-snapshot)<br/>Retains latest 2 completed snapshots"]
        end
    end

    Browser -->|"HTTP :8080 / SSH Tunnel"| WebUI
    CLI -->|"Terraform Apply / Destroy"| Compute
    Compute -.->|"Reads Remote State"| S3State
    WebUI -->|"Local API"| Engine
    Engine --> Weights
    WebUI --> ChatDB
    Timers -->|"sqlite3 .backup & aws s3 sync"| S3Backup
    CLI -->|"teardown.sh Step 3"| Snap
    Snap -.->|"Re-hydrates 150GB gp3 Volume on Next Apply"| EBS
```

---

## 🧠 3. GPU Model Compatibility & Sizing Matrix (NVIDIA A10G — 24GB VRAM)

AWS `g5.xlarge` (4 vCPUs, 16 GB RAM) and `g5.2xlarge` (8 vCPUs, 32 GB RAM) both feature **1x NVIDIA A10G Tensor Core GPU** with **24 GB GDDR6 VRAM (~22.49 GiB usable CUDA memory, 600 GB/s bandwidth)**.

> 💡 **Hardware Advantage:** Because the NVIDIA A10G has **600 GB/s memory bandwidth** (2x higher than the 300 GB/s on GCP's NVIDIA L4), memory-bandwidth-bound token generation (`Decode` phase) is significantly faster on `G5` instances!

| 🤖 Model Name | 📏 Params | 🗜️ Quantization | 💾 Weight VRAM | 📐 Max Context (on 24GB A10G) | ⚡ Speed on A10G (tok/s) | 🤝 Concurrent Capable? | 🎯 Ideal Enterprise Use Case |
| :--- | :---: | :---: | :---: | :---: | :---: | :---: | :--- |
| **`Qwen2.5-Coder-14B-Instruct`** | 14.7B | **4-bit AWQ / Q4_K_M** | ~9.2 GB | **16k – 32k** | ~55 – 68 t/s | ✅ **Yes** (Asymmetric Split w/ 7B!) | 🏆 **Primary Choice:** Complex multi-file code generation, refactoring, and technical documentation. |
| **`DeepSeek-R1-Distill-Qwen-14B`** | 14.7B | **4-bit AWQ / Q4_K_M** | ~9.2 GB | **16k – 32k** | ~52 – 65 t/s | Single (or Multi-Node Node 1) | 🧠 **Simulation & Verification:** Step-by-step dry-run code execution traces and bug hunting. |
| **`Qwen2.5-Coder-7B-Instruct`** | 7.6B | **4-bit AWQ / Q4_K_M** | ~4.5 GB | **16k – 32k** | ~95 – 115 t/s | ✅ **Yes** (Symmetric 43% Split) | ⚡ High-speed inline code completion, unit test generation, and dual-model side-by-side serving. |
| **`DeepSeek-R1-Distill-Qwen-7B`** | 7.6B | **4-bit AWQ / Q4_K_M** | ~4.5 GB | **16k – 32k** | ~90 – 110 t/s | ✅ **Yes** (Symmetric 43% Split) | 🔍 Paired on Port `8001` alongside Coder-7B (`:8000`) to simulate and audit code in real time. |
| **`Qwen2.5-7B-Instruct` (+ LoRAs)** | 7.6B | **4-bit AWQ** + FP16 LoRA | ~4.6 GB + ~150 MB/LoRA | **16k – 32k** | ~90 – 105 t/s | ✅ **Yes** (Up to 4 active LoRAs) | 🔌 **Dynamic Multi-LoRA:** Shared base model hot-loading domain adapters (e.g., Text-to-SQL). |
| **`Llama-3.2-11B-Vision-Instruct`** | 11B | **4-bit AWQ / Q4_K_M** | ~6.8 GB | **8k – 16k** | ~65 – 78 t/s | Single | 👁️ **Multimodal Vision:** Extracting architecture diagrams and UI wireframes into code/docs. |
| **`Codestral-22B-v0.1`** | 22B | **4-bit GGUF (`Q4_K_M`)** | ~13.0 GB | **8k – 12k** | ~35 – 42 t/s | Single | 🏋️ Maximum parameter density on a single A10G for multi-language code synthesis. |
| **`Qwen2.5-Coder-14B` (Unquantized)** | 14.7B | ❌ **BF16 / FP16** | ~29.4 GB | ❌ **OOM Error** | N/A | ❌ Exceeds 24GB A10G VRAM | ⚠️ *Cannot run unquantized on 1x A10G—requires 4-bit AWQ/GGUF quantization.* |

---

## 🛠️ 4. Common AWS Self-Hosted LLM Errors & Engineering Mitigations

Below are the critical AWS-specific and LLM runtime issues encountered on `G5` instances and how our codebase automatically prevents them:

| 🚨 Error / Symptom | 🔍 Root Cause | 🛠️ Built-In Fix / Mitigation in This Repo |
| :--- | :--- | :--- |
| **1. AWS Nitro NVMe Device Name Mismatch**<br>`mount: /mnt/disks/workspace: special device /dev/xvdf does not exist` | AWS Nitro hypervisor (`g5` family) exposes attached EBS volumes (`/dev/xvdf`) as dynamic NVMe block devices (`/dev/nvme1n1` or `/dev/nvme2n1`), which can swap order across reboots. | `aws/vLLM/single-instance/compute/startup.sh` implements a **3-Tier NVMe Resolver**:<br>1. Matches the exact Terraform `VOLUME_ID` via `/sbin/ebsnvme-id`<br>2. Scans `lsblk` for the 150G volume<br>3. Falls back to `/dev/xvdf`. |
| **2. EC2 `user_data` 16 KB Size Limit Exceeded**<br>`InvalidParameterValue: User data is limited to 16384 bytes` | Embedding the full 16 KB `install.sh` script inside `startup.sh` pushes EC2 `user_data` over AWS's strict 16 KB limit. | Terraform uploads `install.sh` as an `aws_s3_object` (`s3://<bucket>/scripts/install.sh`), keeping `startup.sh` compact (~6 KB). |
| **3. Ollama CDN Timeout / GitHub Rate Limit on Boot**<br>`curl: (28) Connection timed out` when fetching `ollama.com/install.sh` | Transient outbound CDN timeouts or GitHub API rate limits during automated `cloud-init` provisioning. | Implemented a **3-Tier Resilient Installer** in `startup.sh`:<br>• **Tier 1:** `https://ollama.com/install.sh`<br>• **Tier 2:** Direct GitHub Releases binary tarball<br>• **Tier 3:** Local S3 bucket fallback (`s3://$BUCKET_NAME/scripts/install.sh`). |
| **4. Root Disk `/var/lib/containerd` Exhaustion**<br>`write /var/lib/containerd/...: no space left on device` | `vllm/vllm-openai:latest` layers decompress to **~35 GB**, filling up a 50 GB root EBS volume. | Bind-mounted `/var/lib/docker` and `/var/lib/containerd` onto the 150 GB secondary `gp3` volume (`/mnt/disks/workspace`) in `startup.sh`. |
| **5. Orphaned `VLLM::EngineCore` Processes Holding VRAM**<br>`ValueError: No available memory for the cache blocks` | Stopping a vLLM container can leave zombie GPU compute processes occupying 14+ GB of A10G VRAM. | `cleanup_gpu()` in `switch-vllm.sh` queries `nvidia-smi --query-compute-apps=pid` and runs `kill -9` on lingering PIDs before starting new containers. |
| **6. Single-AZ `G5` GPU Capacity Stockout**<br>`InsufficientInstanceCapacity: We currently do not have sufficient g5.xlarge capacity in the Availability Zone you requested` | High regional demand for `g5` instances in a single Mumbai AZ (e.g., `ap-south-1a`). | `base-infra` pre-provisions subnets in **all 3 AZs (`ap-south-1a`, `1b`, `1c`)**. Switch AZs instantaneously with `-var="az=ap-south-1b"`. |
| **7. Open-WebUI Tool Calling `HTTP 400`**<br>`"auto" tool choice requires --enable-auto-tool-choice and --tool-call-parser` | Open-WebUI sends `tool_choice: "auto"` by default in chat requests. | Enabled `--enable-auto-tool-choice --tool-call-parser hermes` on all vLLM endpoints. |

---

## 📂 5. Repository Structure & Deployment Options

```text
aws/
├── README.md                        # 🚀 Overall AWS Architecture, Model Matrix & Troubleshooting (this file)
├── ollama/                          # 🦙 Stack 1: Ollama + Open-WebUI on AWS G5 (Single & Multi-Instance)
│   ├── README.md                    # Detailed AWS Ollama guide (Single-Node & Multi-Node ALB Cluster)
│   ├── single-instance/             # 1x g5.xlarge (24GB A10G) + 150GB EBS Snapshot Re-hydration
│   │   ├── base-infra/main.tf       # VPC, 3x AZ Subnets, Security Group, S3 Bucket & IAM Profile
│   │   ├── compute/main.tf          # EC2 g5.xlarge, EBS Snapshot lookup & S3 installer upload
│   │   ├── compute/startup.sh       # 3-Tier Ollama installer, Open-WebUI, S3 backup & auto-shutdown
│   │   ├── compute/install.sh       # Offline Ollama installer uploaded to S3 for Tier-3 fallback
│   │   ├── connect.sh               # SSH tunnel helper
│   │   ├── teardown.sh              # 5-step checkpointed S3 backup, EBS snapshot & terraform destroy
│   │   └── command.txt
│   └── multi-instances/             # 2x g5.xlarge Cluster + Application Load Balancer (ALB)
│       ├── base-infra/main.tf       # Multi-AZ VPC, Subnets, Security Groups & S3
│       ├── compute/main.tf          # 2x g5.xlarge (Node 0: Coder 14B + WebUI | Node 1: DeepSeek-R1 14B) + ALB
│       ├── compute/startup.sh       # Node-index-aware provisioning script
│       ├── teardown.sh              # Checkpointed cluster teardown
│       └── command.txt
└── vLLM/                            # ⚡ Stack 2: Multi-Model vLLM + Open-WebUI
    ├── README.md                    # Detailed AWS vLLM guide and deployment layout
    ├── single-instance/             # One g5.2xlarge deployment
    │   ├── base-infra/
    │   └── compute/                 # Startup and model-switching scripts
    └── multi-instance/              # Two-node vLLM configurations
        ├── base-infra/
        ├── compute-vLLM/
        └── compute-vLLM-LoRA/
```

---

## ⚖️ 6. Choosing Your AWS Deployment Pattern

| Deployment Stack | EC2 Instance(s) | Total GPU VRAM | Best Used For | Documentation Link |
| :--- | :---: | :---: | :--- | :--- |
| **1. Ollama Single-Instance** (`./ollama/single-instance`) | `1x g5.xlarge` | 24 GB A10G | Lowest-cost daily coding & documentation with simple GGUF model pulls. | 👉 [**AWS Ollama Guide**](./ollama/README.md) |
| **2. Ollama Multi-Instance + ALB** (`./ollama/multi-instances`) | `2x g5.xlarge` + ALB | **48 GB** (2x 24GB A10G) | Dedicated full-GPU isolation: **Node 0** runs `qwen2.5-coder:14b` + Open-WebUI behind an ALB while **Node 1** runs `deepseek-r1:14b` concurrently with zero VRAM sharing. | 👉 [**AWS Ollama Guide**](./ollama/README.md) |
| **3. vLLM Single-Instance** (`./vLLM/single-instance`) | `1x g5.2xlarge` | 24 GB A10G | Production OpenAI API throughput, **Symmetric (7B+7B)** or **Asymmetric (14B+7B)** Split-VRAM concurrency on a single GPU, and runtime **Multi-LoRA** hot-swapping. | 👉 [**AWS vLLM Guide**](./vLLM/README.md) |
| **4. vLLM Multi-Instance + ALB** (`./vLLM/multi-instance`) | `2x g5.xlarge` + ALB | **48 GB** (2x 24GB A10G) | Dedicated full-GPU 14B Coder (Node 0) + 14B DeepSeek-R1 (Node 1) behind an ALB, with standard (`compute-vLLM/`) and Dynamic LoRA (`compute-vLLM-LoRA/`) variants. | 👉 [**AWS vLLM Guide**](./vLLM/README.md) |


---

© 2026 Saurabh Sinha ([DigitalCloudNest.com](https://DigitalCloudNest.com)). All rights reserved.
