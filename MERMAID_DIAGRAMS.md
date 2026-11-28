# 📊 Architecture & Workflow Diagrams Gallery (Mermaid)

![Mermaid](https://img.shields.io/badge/Diagrams-24_Verified_Mermaid_Charts-FF3670?logo=mermaid&logoColor=white)
![AWS](https://img.shields.io/badge/AWS-ap--south--1-FF9900?logo=amazonaws&logoColor=white)
![GCP](https://img.shields.io/badge/GCP-asia--south1-4285F4?logo=googlecloud&logoColor=white)

A consolidated, GitHub-verified reference of all **24 Mermaid architecture, lifecycle, multi-model serving, quantization, and onboarding diagrams** used across the **Multi-Cloud Self-Hosted LLM Platform** documentation.

> 🔗 **Navigation:** [🌐 Root README](./README.md) | [🟧 AWS README](./aws/README.md) | [🟦 GCP README](./gcp/README.md) | [🧠 LLM Models](./LLM_Models.md) | [🖥️ Open-WebUI Guide](./openwebui.md)

---

## 📑 Table of Contents
1. [🌐 1. Multi-Cloud Architecture Overview](#-1-multi-cloud-architecture-overview)
2. [🟧 2. AWS Diagrams (Architecture, Ollama, vLLM & Teardown)](#-2-aws-diagrams-architecture-ollama-vllm--teardown)
3. [🟦 3. GCP Diagrams (Architecture, Lifecycle, Ollama & vLLM)](#-3-gcp-diagrams-architecture-lifecycle-ollama--vllm)
4. [🧠 4. LLM Architecture, Quantization, PagedAttention & Observability](#-4-llm-architecture-quantization-pagedattention--observability)
5. [🖥️ 5. Open-WebUI Control Plane, User Onboarding & Model Onboarding](#️-5-open-webui-control-plane-user-onboarding--model-onboarding)

---

## 🌐 1. Multi-Cloud Architecture Overview

### 1.1 Multi-Cloud Platform Architecture (`README.md`)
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

## 🟧 2. AWS Diagrams (Architecture, Ollama, vLLM & Teardown)

### 2.1 High-Level AWS Multi-AZ Architecture (`aws/README.md`)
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

### 2.2 AWS Ollama Single-Instance Topology (`aws/ollama/README.md`)
```mermaid
flowchart LR
    subgraph User["👨‍💻 Engineer"]
        Browser["🌐 Browser (:8080 / :3000)"]
        CLI["⌨️ Terraform / teardown.sh"]
    end

    subgraph AWS["☁️ AWS VPC (ap-south-1a / 1b / 1c)"]
        subgraph EC2["🖥️ EC2 g5.xlarge (1x NVIDIA A10G 24GB)"]
            UI["🐳 Open-WebUI (:8080)"]
            Ollama["🦙 Ollama Daemon (:11434)<br/>qwen2.5-coder:7b & qwen2.5:7b"]
            EBS["💾 150GB gp3 EBS (/mnt/disks/workspace)"]
        end

        S3["🪣 S3 Backup Bucket<br/>s3://YOUR_AWS_BACKUP_BUCKET/YYYY-MM-DD/"]
        Snap["📸 EBS Snapshot<br/>(llm-model-cache-snapshot)"]
    end

    Browser --> UI --> Ollama --> EBS
    EC2 -->|"Every 30m + Teardown"| S3
    CLI -->|"teardown.sh"| Snap
    Snap -.->|"Restores on Next Apply"| EBS
```

### 2.3 AWS Ollama Multi-Instance + ALB Topology (`aws/ollama/README.md`)
```mermaid
flowchart TB
    User["🌐 Engineer Browser"] -->|"HTTP :80"| ALB["⚖️ AWS Application Load Balancer<br/>(ollama-webui-alb - Multi-AZ)"]

    subgraph AZ_A["📍 Availability Zone: ap-south-1a"]
        Node0["🖥️ Node 0: g5.xlarge (primary-webui)<br/>• Open-WebUI Container (:8080)<br/>• Ollama (:11434) -> qwen2.5-coder:14b<br/>• 150GB gp3 EBS Volume 1"]
    end

    subgraph AZ_B["📍 Availability Zone: ap-south-1b"]
        Node1["🖥️ Node 1: g5.xlarge (worker-node)<br/>• Ollama (:11434) -> deepseek-r1:14b<br/>• 150GB gp3 EBS Volume 2"]
    end

    ALB -->|"Target Group :8080 (/health)"| Node0
    Node0 <-->|"Intra-VPC Private IP :11434"| Node1
```

### 2.4 AWS 3-Tier Resilient Ollama Installation (`aws/ollama/README.md`)
```mermaid
flowchart LR
    Start["🚀 Cloud-Init Boot"] --> T1{"1️⃣ Tier 1:<br/>curl ollama.com/install.sh"}
    T1 -->|"Success"| Done["✅ Configure Systemd<br/>& Pull Models"]
    T1 -->|"Timeout / Error"| T2{"2️⃣ Tier 2:<br/>GitHub Releases API<br/>ollama-linux-amd64.tgz"}
    T2 -->|"Success"| Done
    T2 -->|"Rate Limit / Error"| T3{"3️⃣ Tier 3:<br/>aws s3 cp s3://bucket/scripts/install.sh<br/>(Pre-uploaded by Terraform)"}
    T3 -->|"Success"| Done
```

### 2.5 AWS Teardown & EBS Snapshot Workflow (`aws/ollama/README.md`)
```mermaid
flowchart LR
    S1["1️⃣ Fetch S3 Remote State<br/>& Live EC2 State/IP"] --> S2["2️⃣ SSH Final Backup<br/>(webui.db + /code -> S3)"]
    S2 --> S3["3️⃣ Create EBS Snapshot<br/>(tag: llm-model-cache-snapshot)"]
    S3 --> S4["4️⃣ Prune Old Snapshots<br/>(Retain Latest 2)"]
    S4 --> S5["5️⃣ Terraform Destroy<br/>(EC2 & EBS Deleted - Base Intact)"]
```

### 2.6 AWS vLLM Multi-Model Serving Architectures (`aws/vLLM/README.md`)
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

### 2.7 AWS Nitro NVMe Volume Detection (`aws/vLLM/README.md`)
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

## 🟦 3. GCP Diagrams (Architecture, Lifecycle, Ollama & vLLM)

### 3.1 High-Level GCP Architecture (`gcp/README.md`)
```mermaid
flowchart TB
    subgraph Admin["💻 Engineer Workstation"]
        Browser["🌐 Browser (Open-WebUI :8080)"]
        CLI["⌨️ Terraform / SSH / teardown.sh"]
    end

    subgraph GCP["☁️ Google Cloud Platform — Mumbai (asia-south1)"]
        subgraph BaseInfra["🛡️ Base Infrastructure (Persistent - $0/hr Idle)"]
            VPC["🌐 Custom VPC (10.0.1.0/24)"]
            FW["🔥 Firewall Rules<br/>SSH (:22) -> Admin /32 IP<br/>WebUI/API (:8080, :8000, :11434)"]
            SA["🔑 Service Account<br/>(roles/storage.objectAdmin)"]
        end

        subgraph Compute["⚡ Ephemeral Compute Layer (Created on Demand & Destroyed Daily)"]
            VM["🖥️ GCE g2-standard-8<br/>8 vCPUs - 32GB RAM - 1x NVIDIA L4 (24GB VRAM)"]
            Engine["🧠 Inference Engine<br/>Ollama (:11434) OR vLLM (:8000/:8001)"]
            WebUI["💬 Open-WebUI Container (:8080)"]
            Timers["⏲️ Systemd Timers<br/>• 15/30m GCS Backup<br/>• Auto-Shutdown Guardrail"]

            subgraph Disk["💾 Secondary Persistent Disk (150GB pd-balanced -> /mnt/disks/workspace)"]
                Weights["📦 ollama/ or huggingface/<br/>(Cached Model Weights)"]
                ChatDB["🗄️ open-webui/webui.db<br/>(SQLite Chat History & Memory)"]
                CodeDir["📂 code/<br/>(Generated Code, Docs & Simulations)"]
                DockerRoot["🐳 docker/ & containerd/<br/>(Bind-Mounted Layer Storage)"]
            end
        end

        subgraph Storage["🗄️ Long-Term Persistence (Survives Teardown)"]
            GCS["🪣 GCS Bucket (gs://YOUR_GCP_BACKUP_BUCKET/YYYY-MM-DD/)<br/>├── chat/webui.db<br/>└── code/*"]
            Snap["📸 GCP Disk Snapshot<br/>(llm-model-cache-latest)<br/>Retains latest 2 timestamped backups"]
        end
    end

    Browser -->|"HTTP :8080 / SSH Tunnel"| WebUI
    CLI -->|"Terraform Apply / Destroy"| Compute
    WebUI -->|"Local API"| Engine
    Engine --> Weights
    WebUI --> ChatDB
    Timers -->|"sqlite3 .backup & gcloud storage rsync"| GCS
    CLI -->|"teardown.sh Step 3"| Snap
    Snap -.->|"Re-hydrates Disk on Next Apply"| Disk
```

### 3.2 GCP Repeatable Daily Session Lifecycle (`gcp/README.md`)
```mermaid
sequenceDiagram
    autonumber
    actor Dev as 👨‍💻 Engineer
    participant TF as 🏗️ Terraform (compute/)
    participant GCE as 🖥️ G2 L4 GPU VM
    participant Disk as 💾 150GB Workspace Disk
    participant GCS as 🪣 GCS Backup Bucket
    participant Snap as 📸 GCP Snapshot Service

    Dev->>TF: terraform apply (Start 3-Hr Daily Session)
    Snap-->>Disk: Re-hydrate from 'llm-model-cache-latest' (Weights & DB intact!)
    TF->>GCE: Boot g2-standard-8 + Attach 150GB Disk
    GCE->>GCE: Mount /mnt/disks/workspace, start Ollama/vLLM + Open-WebUI
    GCE->>GCE: Schedule Auto-Shutdown (+180m) & Backup Timer (every 15–30m)
    loop Every 15–30 Minutes During Active Coding
        GCE->>GCS: Backup webui.db (chat memory) & /code folder under YYYY-MM-DD/
    end
    Dev->>GCE: Execute ./teardown.sh (End of Session)
    GCE->>GCS: Final SSH Triggered Backup (backup_workspace.sh && sync)
    Disk->>Snap: Create async snapshot & update 'llm-model-cache-latest'
    Snap->>Snap: Prune old snapshots (retain latest 2)
    TF->>GCE: terraform destroy (Compute billing drops to $0/hr)
```

### 3.3 GCP Ollama Architecture (`gcp/ollama/README.md`)
```mermaid
flowchart LR
    subgraph User["👨‍💻 Developer"]
        Web["🌐 Browser (:8080 / :3000)"]
        SSH["🔑 SSH / teardown.sh"]
    end

    subgraph GCE["☁️ GCP g2-standard-8 (NVIDIA L4 24GB)"]
        UI["🐳 Open-WebUI Container<br/>(Port 8080)"]
        Ollama["🦙 Ollama Systemd Daemon<br/>(Port 11434)"]
        Timer["⏲️ llm-backup.timer (15m)<br/>& Auto-Shutdown (+60m/+180m)"]

        subgraph Disk["💾 150GB Persistent Disk (/mnt/disks/workspace)"]
            M["📦 /ollama<br/>(GGUF Model Blobs)"]
            DB["🗄️ /open-webui/webui.db<br/>(SQLite Chat History)"]
            Code["📂 /code<br/>(Generated Code & Docs)"]
        end
    end

    subgraph CloudStorage["🗄️ GCP Persistence"]
        GCS["🪣 GCS Bucket<br/>gs://YOUR_GCP_BACKUP_BUCKET/YYYY-MM-DD/"]
        Snap["📸 Disk Snapshot<br/>llm-model-cache-latest"]
    end

    Web --> UI
    UI -->|"http://127.0.0.1:11434"| Ollama
    Ollama --> M
    UI --> DB
    Timer -->|"backup_workspace.sh"| GCS
    SSH -->|"teardown.sh"| Snap
    Snap -.->|"Restores on terraform apply"| Disk
```

### 3.4 GCP Ollama Checkpointed Teardown (`gcp/ollama/README.md`)
```mermaid
flowchart LR
    S1["1️⃣ Query Live State<br/>(Terraform + gcloud)"] --> S2["2️⃣ SSH Final Backup<br/>(webui.db + /code -> GCS)"]
    S2 --> S3["3️⃣ Disk Snapshot<br/>(Update llm-model-cache-latest)"]
    S3 --> S4["4️⃣ Prune Old Snapshots<br/>(Keep Latest 2)"]
    S4 --> S5["5️⃣ Terraform Destroy<br/>(Compute Billing = $0/hr)"]
```

### 3.5 GCP vLLM Multi-Model Serving Strategies (`gcp/vLLM/README.md`)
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

---

## 🧠 4. LLM Architecture, Quantization, PagedAttention & Observability

### 4.1 Evolutionary Timeline of LLMs (`LLM_Models.md`)
```mermaid
flowchart LR
    A["📊 1990s–2012<br/>Statistical NLP & N-Grams<br/>(Bag-of-Words, TF-IDF)"] --> B["🔤 2013–2016<br/>Word Embeddings & RNNs<br/>(Word2Vec, LSTM, Seq2Seq)"]
    B --> C["⚡ 2017<br/>The Transformer Era<br/>('Attention Is All You Need')"]
    C --> D["🧱 2018–2020<br/>Foundation Pre-Training<br/>(BERT, GPT-1/2/3, T5)"]
    D --> E["🎯 2022–2023<br/>Instruction Tuning & RLHF<br/>(ChatGPT, Llama 1/2, Mistral)"]
    E --> F["🧠 2024–2026+<br/>Open-Weights & Reasoning<br/>(Qwen2.5, DeepSeek-R1, Llama 3.3)"]
```

### 4.2 Foundation Model Taxonomy (`LLM_Models.md`)
```mermaid
flowchart TD
    Root["🌐 Foundation Model Taxonomy"]
    Root --> Text["📝 Text & General Instruct<br/>(Qwen2.5, Llama-3.1, Gemma-2)"]
    Root --> Code["💻 Code & Software Engineering<br/>(Qwen2.5-Coder, Codestral, DeepSeek-Coder)"]
    Root --> Reason["🧠 Reasoning & Simulation (CoT)<br/>(DeepSeek-R1-Distill, QwQ)"]
    Root --> Vision["👁️ Vision-Language / Multimodal<br/>(Llama-3.2-Vision, Qwen2.5-VL, Pixtral)"]
    Root --> Embed["🧭 Embedding & Rerankers (RAG)<br/>(BGE-M3, Nomic-Embed, Qwen3-Embedding)"]
    Root --> Arch["⚙️ Structural Variants<br/>• Dense (All params active)<br/>• MoE (Sparse Expert Routing)"]
```

### 4.3 4-Bit Quantization Pipeline (`LLM_Models.md`)
```mermaid
flowchart LR
    subgraph Step1["1️⃣ Pre-Trained Model (BF16)"]
        W16["14B Weights in 16-bit<br/>(~29.4 GB VRAM)"]
    end

    subgraph Step2["2️⃣ Calibration & Salient Weight Analysis"]
        Cal["Pass small calibration dataset<br/>(e.g., 128 code/text samples)<br/>to measure activation magnitudes"]
        Protect["Protect top 1% salient channels<br/>by scaling activations (AWQ)<br/>or Hessian compensation (GPTQ)"]
        Cal --> Protect
    end

    subgraph Step3["3️⃣ 4-Bit Integer Packing"]
        W4["Pack weights into INT4 groups<br/>(group_size = 128) + FP16 scales<br/>(~9.2 GB VRAM)"]
    end

    subgraph Step4["4️⃣ Fast On-Chip Dequantization"]
        GPU["Load INT4 from VRAM -> SRAM<br/>Fused CUDA kernel dequantizes to FP16<br/>in registers during Matrix Multiply"]
    end

    Step1 --> Step2 --> Step3 --> Step4
```

### 4.4 Ollama Internal Architecture (`LLM_Models.md`)
```mermaid
flowchart LR
    CLI["⌨️ ollama pull / run"] --> Daemon["🦙 Ollama Go Server<br/>(127.0.0.1:11434)"]
    WebUI["🌐 Open-WebUI (:8080)"] -->|"REST API /api/chat"| Daemon
    Daemon --> Runner["⚙️ llama.cpp C++ Subprocess<br/>(CUDA GGML Backend)"]
    Runner --> Store["💾 /mnt/disks/workspace/ollama<br/>├── manifests/<br/>└── blobs/ (GGUF + Modelfile)"]
```

### 4.5 vLLM PagedAttention vs. Traditional KV Cache (`LLM_Models.md`)
```mermaid
flowchart TB
    subgraph Traditional["❌ Traditional Contiguous KV Cache (60–80% VRAM Wasted)"]
        direction LR
        T1["Request A: 500 tokens<br/>(Used)(----Reserved Empty Space for 8192----)"]
        T2["Request B: 1200 tokens<br/>(Used)(----Reserved Empty Space for 8192----)"]
    end

    subgraph Paged["✅ vLLM PagedAttention (Near-Zero Fragmentation, under 4% Waste)"]
        direction LR
        Logical["📄 Logical KV Token Stream<br/>(Prompt: 'Write Python code...')"] --> PT["🗺️ Block Table<br/>(Virtual-to-Physical Map)"]
        PT --> P1["🧱 Physical Block 7<br/>(16 tokens)"]
        PT --> P2["🧱 Physical Block 2<br/>(16 tokens)"]
        PT --> P3["🧱 Physical Block 19<br/>(16 tokens)"]
    end
```

### 4.6 Engine Decision Flowchart: Ollama vs. vLLM (`LLM_Models.md`)
```mermaid
flowchart TD
    Start["🤔 Which Serving Engine Should I Choose?"] --> Q1{"Are multiple users/agents<br/>querying concurrently OR do you<br/>need Dynamic LoRAs / Split-VRAM?"}
    Q1 -->|"Yes"| UseVLLM["⚡ Choose vLLM Stack (./aws/vLLM or ./gcp/vLLM)<br/>• 2x–5x Higher Concurrent Throughput<br/>• PagedAttention + Continuous Batching<br/>• Dual Split-VRAM (:8000 & :8001) + Hot LoRAs"]
    Q1 -->|"No"| Q2{"Do you want one-command CLI<br/>model pulls & automatic<br/>GGUF on-demand loading?"}
    Q2 -->|"Yes"| UseOllama["🦙 Choose Ollama Stack (./aws/ollama or ./gcp/ollama)<br/>• Simplest Setup & Model Management<br/>• Automatic LRU Model Swapping<br/>• CPU+GPU Hybrid Offload Fallback"]
    Q2 -->|"No"| UseVLLM
```

### 4.7 LLM Inference Phases: Prefill vs. Decode (`LLM_Models.md`)
```mermaid
flowchart LR
    subgraph Prefill["⚡ 1. Prefill Phase (Compute-Bound)"]
        P_In["Input Prompt<br/>(e.g., 4,000 tokens of source code)"] --> P_Compute["Parallel Matrix-Matrix Multiplication<br/>Saturates Tensor Cores<br/>Populates initial KV Cache"]
    end

    subgraph Decode["🔁 2. Decode Phase (Memory-Bandwidth-Bound)"]
        D_Loop["Autoregressive Loop (1 token per step)<br/>Must read ALL 9.2 GB of 14B weights<br/>from GDDR6 VRAM for EVERY token"]
    end

    P_Compute -->|"Produces 1st Token (TTFT)"| D_Loop
    D_Loop -->|"Repeats per token (TPOT)"| D_Loop
```

### 4.8 Four-Layer LLM Observability Stack (`LLM_Models.md`)
```mermaid
flowchart TB
    subgraph L1["🖥️ Layer 1: GPU Hardware & OS Telemetry"]
        SMI["nvidia-smi / NVIDIA DCGM Exporter<br/>• VRAM Used vs Total (24GB)<br/>• GPU SM Utilization (%) & Power TDP<br/>• PCIe Bandwidth & Thermal Throttling"]
    end

    subgraph L2["⚡ Layer 2: Inference Engine Metrics (vLLM /metrics & Ollama)"]
        Prom["Prometheus Scraper (:8000/metrics)<br/>• vllm:time_to_first_token_seconds<br/>• vllm:time_per_output_token_seconds<br/>• vllm:gpu_cache_usage_perc (KV Cache %)<br/>• vllm:num_requests_waiting (Queue Depth)"]
    end

    subgraph L3["🔍 Layer 3: Application, Prompt & Agent Tracing"]
        OTel["Open-WebUI SQLite / OpenTelemetry / Langfuse<br/>• Prompt & Completion Token Counts<br/>• Tool Call Success/Failure Rates<br/>• Model Side-by-Side Win Rates"]
    end

    subgraph L4["💰 Layer 4: FinOps, Backup & Guardrail Auditing"]
        Fin["CloudWatch / Cloud Monitoring & Systemd Logs<br/>• Active Instance Uptime vs Auto-Shutdown Timer<br/>• 15/30m S3/GCS Backup Verification (webui.db & /code)<br/>• Snapshot Retention Audit (Latest 2)"]
    end

    L1 --> L2 --> L3 --> L4
```

---

## 🖥️ 5. Open-WebUI Control Plane, User Onboarding & Model Onboarding

### 5.1 Open-WebUI Stack Architecture (`openwebui.md`)
```mermaid
flowchart LR
    subgraph Clients["👨‍💻 Enterprise Users & IDEs"]
        Browser["🌐 Web Browser<br/>(http://PUBLIC_IP:8080 or localhost:3000)"]
        IDE["💻 VS Code (Continue / Cline)<br/>Bearer API Key"]
    end

    subgraph WebUI["🐳 Open-WebUI Container (:8080)"]
        Auth["🔐 RBAC & Auth Engine<br/>(Admin / User / Groups)"]
        Router["🔀 Multi-Backend Router<br/>& Side-by-Side Arena"]
        RAG["📚 Local RAG & Code Interpreter<br/>(Vector DB + Pyodide)"]
    end

    subgraph Engines["🧠 Local GPU Inference Engines (127.0.0.1)"]
        Ollama["🦙 Ollama Daemon<br/>http://127.0.0.1:11434"]
        vLLM1["⚡ vLLM Endpoint 1 (Coder / LoRA)<br/>http://127.0.0.1:8000/v1"]
        vLLM2["🔍 vLLM Endpoint 2 (Reasoner Split-VRAM)<br/>http://127.0.0.1:8001/v1"]
    end

    subgraph Storage["💾 Persistent Disk (/mnt/disks/workspace/open-webui)"]
        SQLite["🗄️ webui.db<br/>(Users, Chats, Memories, Prompts)"]
        Uploads["📂 uploads/ & vector_db/<br/>(Uploaded Code & Docs)"]
    end

    Browser --> Auth
    IDE --> Auth
    Auth --> Router
    Router --> Ollama
    Router --> vLLM1
    Router --> vLLM2
    Router --> RAG
    Auth --> SQLite
    RAG --> SQLite
    RAG --> Uploads
```

### 5.2 Enterprise User Onboarding Sequence (`openwebui.md`)
```mermaid
sequenceDiagram
    autonumber
    actor Admin as 🛡️ Platform Admin
    actor Dev as 👨‍💻 Team Developer
    participant UI as 🖥️ Open-WebUI (:8080)
    participant DB as 🗄️ webui.db (SQLite)

    Note over Admin,DB: Phase 1: Initial Admin Claim (First Boot Only)
    Admin->>UI: Navigate to http://PUBLIC_IP:8080 & Click "Sign Up"
    UI->>DB: First registered account is automatically granted 'Admin' role!
    Admin->>UI: Admin Panel -> Settings -> General -> Set Default User Role = "Pending"

    Note over Dev,DB: Phase 2: Team Member Onboarding
    Dev->>UI: Navigate to http://PUBLIC_IP:8080 & Submit Sign-Up Form
    UI->>DB: Create account in 'Pending' state (Cannot access GPU models yet)
    Admin->>UI: Open Admin Panel -> Users -> Change Dev role from 'Pending' to 'User'
    Admin->>UI: Assign Dev to User Group (e.g., "Backend-Devs" or "QA-Simulation")
    Dev->>UI: Refresh browser -> Full access to assigned models & isolated chat history!
```

### 5.3 Model Onboarding Flow (`openwebui.md`)
```mermaid
flowchart TB
    Conn["⚙️ Admin Panel -> Settings -> Connections"]
    Conn --> OllamaConn["🦙 Ollama API<br/>URL: http://127.0.0.1:11434"]
    Conn --> OpenAIConn["⚡ OpenAI-Compatible API (vLLM)<br/>URL 1: http://127.0.0.1:8000/v1 (Key: none)<br/>URL 2: http://127.0.0.1:8001/v1 (Key: none)"]

    OllamaConn --> PullUI["📥 Pull GGUF Models Directly in UI<br/>Admin Panel -> Settings -> Models<br/>Type: 'qwen2.5-coder:14b' -> Click Download"]
    OpenAIConn --> SyncVLLM["🔄 Auto-Discovers Active vLLM Models<br/>• Option 1: 14B Coder / 14B Reasoner (:8000)<br/>• Option 2: 7B Coder (:8000) + 7B Reasoner (:8001)<br/>• Option 3: Base 7B + All Hot-Loaded LoRAs (:8000)"]
```

---

© 2026 Saurabh Sinha ([DigitalCloudNest.com](https://DigitalCloudNest.com)). All rights reserved.
