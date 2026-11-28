# 🌐 Multi-Cloud Enterprise Self-Hosted LLM Platform (AWS & GCP — Mumbai Region)

![AWS](https://img.shields.io/badge/AWS-ap--south--1_(NVIDIA_A10G_24GB)-FF9900?logo=amazonaws&logoColor=white)
![GCP](https://img.shields.io/badge/GCP-asia--south1_(NVIDIA_L4_24GB)-4285F4?logo=googlecloud&logoColor=white)
![IaC](https://img.shields.io/badge/IaC-Terraform_%3E%3D1.3-7B42BC?logo=terraform&logoColor=white)
![Engines](https://img.shields.io/badge/Engines-Ollama_%7C_vLLM-FF6F00)
![UI](https://img.shields.io/badge/Frontend-Open_WebUI_(:8080)-000000)
![Status](https://img.shields.io/badge/Tested-AWS_%26_GCP_Verified-2EA44F)

An automated, repeatable, and FinOps-optimized **Infrastructure-as-Code (Terraform)** platform for deploying **Self-Hosted Multi-Model Large Language Models (LLMs)** across **Amazon Web Services (`ap-south-1`)** and **Google Cloud Platform (`asia-south1`)** in the Mumbai region.

---

## 🎯 1. Executive Overview & Enterprise Business Case

Enterprises adopting Generative AI for **code generation, technical documentation, architectural design, and code execution simulation** face critical security, compliance, and cost-predictability barriers when relying on public third-party frontier model APIs.

This project solves those challenges by automating the deployment of a **private, ephemeral, self-hosted LLM workspace** on either **AWS** or **GCP** GPU instances:

| 🏛️ Business Driver | ⚠️ Risk with Public Frontier LLM APIs | ✅ How This Multi-Cloud Platform Solves It |
| :--- | :--- | :--- |
| **🔒 a. Enterprise Data Privacy & Sovereignty** | Sharing proprietary source code, internal architecture specs, and database schemas with external SaaS model providers introduces IP leakage and regulatory compliance risks. | **100% Cloud-Local Execution:** Models run inside your isolated AWS VPC (`10.0.0.0/16`) or GCP VPC (`10.0.1.0/24`) in Mumbai. Ingress is restricted to authorized `/32` IPs, and all model weights, prompts, chat histories, and generated code remain strictly inside your private S3 / GCS buckets and encrypted disk snapshots. |
| **💰 b. Predictable Budgets (Zero Token Overruns)** | Pay-per-token pricing scales unpredictably with large repository contexts, multi-turn debugging, side-by-side model evaluations, and agentic tool loops. | **Flat Infrastructure Billing Only:** Zero per-token fees. Run unlimited prompts, 32k-context code reviews, and iterative dry-run simulations at a fixed, predictable hourly GPU rate. |
| **📉 c. Scale-to-Zero Ephemeral Cost Control** | Running dedicated GPU instances 24/7 costs **$650–$1,000+/month** even when engineering teams only actively use the LLM for a few hours per day. | **Decoupled Two-Tier IaC (`base-infra` + `compute`):** Separates zero-cost permanent networking/IAM from hourly GPU compute. Spin up the GPU VM for a 3-hour daily session (**~$0.90–$1.35/day on Spot** or **~$2.70–$4.00/day On-Demand**) and destroy it via `./teardown.sh` while retaining 100% of models and chat history via snapshots. |
| **⏱️ d. Automated Idle / Duration Shutdown** | Engineers may forget to stop or destroy GPU instances after finishing their daily coding or simulation sessions. | **Built-in Auto-Shutdown Guardrails:** Every instance registers a kernel-level `shutdown -h +<minutes>` timer on boot (`+60`, `+120`, `+180`, or `+240` minutes), guaranteeing automatic shutdown even if a session is left unattended. |
| **⚙️ e. Dual Inference Engine Choice (Ollama & vLLM)** | Different engineering workflows require either simple one-command GGUF model management or high-concurrency OpenAI-compatible multi-model serving. | **Full Support for Both Engines:** Deploy **Ollama** (Single-Node or Multi-Node ALB cluster) or **vLLM** (supporting 14B AWQ Sequential Swap, Concurrent Split-VRAM 7B+7B / 14B+7B, and Dynamic Multi-LoRA hot-loading). |
| **🖥️ f. Unified Open-WebUI Control Plane** | Raw CLI or API endpoints lack usability for team onboarding, prompt management, side-by-side model evaluation, and conversation memory. | **Pre-Integrated Open-WebUI (`:8080`):** Automatically connects to local Ollama (`:11434`) or vLLM (`:8000` / `:8001`), backed by persistent SQLite storage (`webui.db`) that is periodically synced to **AWS S3** or **Google Cloud Storage** under `YYYY-MM-DD/`. |

---

## 🏗️ 2. Multi-Cloud Architecture Overview (AWS & GCP)

Both clouds share a unified, cloud-agnostic architectural pattern: a **permanent zero-cost base layer (`base-infra`)**, an **ephemeral GPU compute layer (`compute`)** with a **150 GB secondary workspace disk (`/mnt/disks/workspace`)**, **periodic object-storage backups (`S3` / `GCS`)**, and **point-in-time disk snapshots** for instant daily re-hydration.

```mermaid
flowchart TB
    subgraph Users["👨‍💻 Engineering Team & IDEs"]
        Web["🌐 Browser (Open-WebUI :8080 / ALB :80)"]
        IDE["💻 VS Code (Continue / Cline API)"]
        Ops["⌨️ Terraform + ./teardown.sh"]
    end

    subgraph Cloud["☁️ Choice of Hyperscaler in Mumbai Region"]
        direction LR

        subgraph AWS_Stack["🟧 AWS Mumbai (ap-south-1)"]
            AWS_Base["🛡️ Base Infra: VPC + 3 AZ Subnets + SG + IAM"]
            AWS_VM["⚡ Compute: EC2 g5.xlarge / g5.2xlarge<br/>1x NVIDIA A10G (24GB VRAM - 600 GB/s)"]
            AWS_Disk["💾 150GB gp3 EBS (/mnt/disks/workspace)<br/>Hydrated from EBS Snapshot"]
            AWS_S3["🪣 S3 Bucket (s3://.../YYYY-MM-DD/)<br/>chat/webui.db + code/*"]
            AWS_Base --> AWS_VM --> AWS_Disk --> AWS_S3
        end

        subgraph GCP_Stack["🟦 GCP Mumbai (asia-south1)"]
            GCP_Base["🛡️ Base Infra: Custom VPC + Firewall + IAM SA"]
            GCP_VM["⚡ Compute: GCE g2-standard-8<br/>1x NVIDIA L4 (24GB VRAM - 300 GB/s)"]
            GCP_Disk["💾 150GB pd-balanced (/mnt/disks/workspace)<br/>Hydrated from llm-model-cache-latest"]
            GCP_GCS["🪣 GCS Bucket (gs://.../YYYY-MM-DD/)<br/>chat/webui.db + code/*"]
            GCP_Base --> GCP_VM --> GCP_Disk --> GCP_GCS
        end
    end

    Web -->|"HTTP / Bearer Token"| AWS_VM
    Web -->|"HTTP / Bearer Token"| GCP_VM
    IDE -->|"HTTP / Bearer Token"| AWS_VM
    IDE -->|"HTTP / Bearer Token"| GCP_VM
    Ops -->|"terraform apply / ./teardown.sh"| AWS_Stack
    Ops -->|"terraform apply / ./teardown.sh"| GCP_Stack
```

---

## 🧭 3. Complete Documentation Hub (AWS, GCP & Core Guides)

### 🌐 Core Multi-Cloud Reference Guides (Root Directory)
| 📘 Document | 📍 Link | 📝 Key Topics Covered |
| :--- | :--- | :--- |
| **🧠 LLM Models & Architecture Guide** | [**`./LLM_Models.md`**](./LLM_Models.md) | 1. Genesis of LLMs $\cdot$ 2. Model Taxonomy (Code, Reasoning, Vision, MoE) $\cdot$ 3. 4-Bit Quantization (`AWQ` vs `GGUF`) $\cdot$ 4. Ollama Internals $\cdot$ 5. vLLM & PagedAttention $\cdot$ 6. Ollama vs. vLLM Matrix $\cdot$ 7. Performance (`TTFT`/`TPOT` on A10G & L4) $\cdot$ 8. Observability (`Prometheus`, `nvidia-smi`). |
| **🖥️ Open-WebUI Admin & Usage Guide** | [**`./openwebui.md`**](./openwebui.md) | a. User Onboarding & RBAC (`Admin`/`User`/`Pending`) $\cdot$ b. Models Onboarding (Ollama & vLLM Dual-Ports) $\cdot$ c. Model Access, Side-by-Side Comparison & VS Code Integration $\cdot$ d. Parameter Tuning (`temperature`, `num_ctx`) $\cdot$ e. S3 & GCS Chat History Restoration. |
| **📊 Mermaid Diagrams Gallery** | [**`./MERMAID_DIAGRAMS.md`**](./MERMAID_DIAGRAMS.md) | Consolidated gallery of all 24 verified Mermaid architecture, multi-model serving, quantization, teardown, and onboarding diagrams. |

---

### 🟧 Amazon Web Services (`./aws`) Documentation (`ap-south-1` — NVIDIA A10G 24GB)
| 📘 Document | 📍 Link | 📝 Key Topics Covered |
| :--- | :--- | :--- |
| **🚀 AWS Platform Overview** | [**`./aws/README.md`**](./aws/README.md) | Overall AWS architecture (`g5.xlarge` & `g5.2xlarge`), Multi-AZ subnet failover (`ap-south-1a/1b/1c`), NVIDIA A10G 24GB Model Sizing Matrix, S3 + EBS snapshot lifecycle, and AWS troubleshooting guide. |
| **🦙 AWS Ollama Deployment Guide** | [**`./aws/ollama/README.md`**](./aws/ollama/README.md) | Covers **Topology A (`single-instance/`)** on `1x g5.xlarge` and **Topology B (`multi-instances/`)** on `2x g5.xlarge` fronted by an **Application Load Balancer (ALB)** running `qwen2.5-coder:14b` (Node 0) + `deepseek-r1:14b` (Node 1), plus the **3-Tier Resilient Ollama Installer**. |
| **⚡ AWS vLLM Deployment Guide** | [**`./aws/vLLM/README.md`**](./aws/vLLM/README.md) | Multi-Model vLLM on `g5.2xlarge` (24GB A10G), **3-Method Nitro NVMe Volume Resolver (`ebsnvme-id`)**, and deep-dive into **Option 1 (14B Swap @ 32k)**, **Option 2A (Symmetric 7B+7B @ 32k)**, **Option 2B (Asymmetric 14B+7B)**, and **Option 3 (Dynamic Multi-LoRA)**. |

---

### 🟦 Google Cloud Platform (`./gcp`) Documentation (`asia-south1` — NVIDIA L4 24GB)
| 📘 Document | 📍 Link | 📝 Key Topics Covered |
| :--- | :--- | :--- |
| **🚀 GCP Platform Overview** | [**`./gcp/README.md`**](./gcp/README.md) | Overall GCP architecture (`g2-standard-8` NVIDIA L4 24GB), Model Compatibility & Sizing Matrix, repeatable daily create/destroy lifecycle, and GCP error mitigation matrix. |
| **🦙 GCP Ollama Deployment Guide** | [**`./gcp/ollama/README.md`**](./gcp/ollama/README.md) | Covers three GCP topologies (`base-infra` + `compute`, `mono-code-gpu`, `default-vpc-gpu`), SSH port-forwarding (`connect.sh`), 15-minute `systemd` GCS backups, and checkpointed `teardown.sh`. |
| **⚡ GCP vLLM Deployment Guide** | [**`./gcp/vLLM/README.md`**](./gcp/vLLM/README.md) | Fast-boot pre-baked DLVM (`compute-prebaked-image`) vs bare-metal driver install (`compute-install-nvidia`), Docker bind-mounts, and deep-dive into **Option 1 (14B Swap)**, **Option 2 (Concurrent Split-VRAM)**, and **Option 3 (Dynamic Multi-LoRA)**. |

---

## ⚖️ 4. Hyperscaler Comparison: AWS (`ap-south-1`) vs. GCP (`asia-south1`)

| 📊 Dimension | 🟧 AWS Mumbai (`./aws`) | 🟦 GCP Mumbai (`./gcp`) |
| :--- | :--- | :--- |
| **Region & Availability Zones** | `ap-south-1` (`ap-south-1a`, `1b`, `1c`) | `asia-south1` (`asia-south1-a`, `b`, `c`) |
| **GPU Instance Types** | `g5.xlarge` (4 vCPU, 16 GB) / `g5.2xlarge` (8 vCPU, 32 GB) | `g2-standard-8` (8 vCPU, 32 GB RAM) |
| **GPU Accelerator (24GB VRAM)** | **1x NVIDIA A10G** (Ampere, **600 GB/s bandwidth**) | **1x NVIDIA L4** (Ada Lovelace, **300 GB/s bandwidth**) |
| **14B AWQ Generation Speed** | **~55 – 68 tokens/sec** *(Faster due to 2x memory bandwidth)* | **~38 – 50 tokens/sec** |
| **7B AWQ Generation Speed** | **~95 – 115 tokens/sec** | **~60 – 80 tokens/sec** |
| **On-Demand Cost (3 hrs/day)** | ~$1.12–$1.36/hr (**~$3.36–$4.08/day**) | ~$0.90/hr (**~$2.70/day**) |
| **Spot Cost (3 hrs/day)** | **~$0.40–$0.50/hr (~$1.35/day or ~$40/mo)** | **~$0.30/hr (~$0.90/day or ~$27/mo)** |
| **Workspace Block Storage** | 150 GB `gp3` EBS Volume (`/mnt/disks/workspace`) | 150 GB `pd-balanced` Persistent Disk (`/mnt/disks/workspace`) |
| **Snapshot Re-hydration** | EBS Snapshot (`tag:Name = llm-model-cache-snapshot`) | Disk Snapshot (`llm-model-cache-latest`) |
| **Daily Object Backup Path** | `s3://<BUCKET_NAME>/YYYY-MM-DD/{chat,code}` | `gs://<BUCKET_NAME>/YYYY-MM-DD/{chat,code}` |
| **Multi-Model Highlights** | • Single-GPU Symmetric (`7B+7B`) & Asymmetric (`14B+7B`) Split<br>• Multi-Instance `2x g5.xlarge` + ALB Cluster (`48GB` VRAM) | • Single-GPU Sequential `14B` Swap, `7B+7B` Split-VRAM & Dynamic Multi-LoRA |

---

## 📂 5. Complete Repository Directory Tree

```text
dcn-multicloud-llm-hosting-platform/
├── README.md                          # 🌐 Master Multi-Cloud Overview & Business Case (this file)
├── LLM_Models.md                      # 🧠 Deep-Dive: LLM Genesis, Quantization, Ollama vs vLLM & Observability
├── openwebui.md                       # 🖥️ Open-WebUI Onboarding, RBAC, Multi-Model & Parameter Tuning Guide
├── aws/                               # 🟧 Amazon Web Services (ap-south-1) Deployments
│   ├── README.md                      # Overall AWS Architecture, A10G Model Matrix & Troubleshooting
│   ├── ollama/
│   │   ├── README.md                  # AWS Ollama Guide (Single-Instance & Multi-Instance ALB Cluster)
│   │   ├── single-instance/           # 1x g5.xlarge + 150GB EBS Snapshot + 3-Tier Installer
│   │   └── multi-instances/           # 2x g5.xlarge (Node 0: Coder 14B | Node 1: R1 14B) + ALB
│   └── vLLM/
│       ├── README.md                  # AWS vLLM Guide (Options 1, 2 Symmetric/Asymmetric, & Option 3 LoRA)
│       ├── single-instance/           # g5.2xlarge, EBS cache, startup.sh & switch-vllm.sh
│       └── multi-instance/            # Two-node vLLM and LoRA configurations
└── gcp/                               # 🟦 Google Cloud Platform (asia-south1) Deployments
    ├── README.md                      # Overall GCP Architecture, L4 Model Matrix & Troubleshooting
    ├── ollama/
    │   ├── README.md                  # GCP Ollama Guide (Modular, Monolithic & Default-VPC)
    │   ├── base-infra/                # Custom VPC, Firewall, Service Account & GCS IAM
    │   ├── compute/                   # g2-standard-8 (L4 24GB) + Snapshot-hydrated 150GB disk
    │   ├── mono-code-gpu/             # All-in-one single-state deployment
    │   └── default-vpc-gpu/           # Default VPC quickstart deployment
    └── vLLM/
        ├── README.md                  # GCP vLLM Guide (Options 1, 2 Split-VRAM, & Option 3 LoRA)
        ├── base-infra/                # VPC, Firewall, Service Account & GCS State Backend
        ├── compute-prebaked-image/    # Fast-boot CUDA 12.9 DLVM + switch-vllm.sh
        └── compute-install-nvidia/    # Bare-metal Ubuntu 22.04 + NVIDIA Driver 550 installer
```

---

© 2026 Saurabh Sinha ([DigitalCloudNest.com](https://DigitalCloudNest.com)). All rights reserved.
