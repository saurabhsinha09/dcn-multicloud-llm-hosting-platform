# 🦙 Self-Hosted Ollama + Open-WebUI on AWS (`ap-south-1`)

![Engine](https://img.shields.io/badge/Inference-Ollama_Daemon-000000)
![GPU](https://img.shields.io/badge/GPU-NVIDIA_A10G_(24GB_VRAM)-76B900?logo=nvidia&logoColor=white)
![Topologies](https://img.shields.io/badge/Topologies-Single_Node_%7C_Multi--Node_ALB-FF9900?logo=amazonaws&logoColor=white)
![Storage](https://img.shields.io/badge/Backup-S3_%2B_EBS_Snapshots-34A853)

This directory contains the Terraform Infrastructure-as-Code (IaC) and fault-tolerant automation scripts to deploy **Self-Hosted Ollama LLM Servers** with **Open-WebUI** on AWS `g5.xlarge` (NVIDIA A10G 24GB GPU) instances in the Mumbai (`ap-south-1`) region.

> 🔗 **Related Guides:** [🚀 Overall AWS README](../README.md) | [⚡ AWS vLLM Guide](../vLLM/README.md) | [📚 LLM Models & Architecture Deep-Dive](../../LLM_Models.md) | [🖥️ Open-WebUI Usage Guide](../../openwebui.md)

---

## 🏗️ 1. Two Architectural Topologies: Single-Node vs. Multi-Node ALB Cluster

This directory provides **two production-ready architectures** depending on whether you want **minimum cost on 1 GPU (`single-instance/`)** or **dedicated dual-GPU concurrency behind an Application Load Balancer (`multi-instances/`)**:

### 🔹 Topology A: `single-instance/` (1x `g5.xlarge` — 24GB A10G)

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

---

### 🔹 Topology B: `multi-instances/` (2x `g5.xlarge` — 48GB Total VRAM + ALB)

In the **Multi-Instance** architecture, Terraform provisions **two `g5.xlarge` GPU instances across separate Availability Zones (`ap-south-1a` and `ap-south-1b`)** fronted by an **AWS Application Load Balancer (`llm-webui-alb`)**:
- **Node 0 (`primary-webui` in `ap-south-1a`):** Dedicates its entire 24GB A10G GPU (`OLLAMA_MAX_LOADED_MODELS=1`) to **`qwen2.5-coder:14b`** (Coding & Documentation Specialist) and hosts the **Open-WebUI** container (`:8080`).
- **Node 1 (`worker-node` in `ap-south-1b`):** Dedicates its entire 24GB A10G GPU to **`deepseek-r1:14b`** (Reasoning & Code Simulation Specialist) on port `11434`.
- **Unified Control Plane:** Connect Node 1's private IP (`http://<NODE_1_PRIVATE_IP>:11434`) into Node 0's Open-WebUI settings so you can run **two full 14B models simultaneously with zero VRAM contention!**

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

---

## 🛡️ 2. Engineering Highlight: 3-Tier Resilient Ollama Installation

Cloud-init scripts often fail in production when upstream CDNs throttle connections or when EC2 `user_data` exceeds AWS's strict **16,384-byte (16 KB) limit**. Both `single-instance` and `multi-instances` solve this with a **3-Tier Installation Fallback** inside `startup.sh`:

```mermaid
flowchart LR
    Start["🚀 Cloud-Init Boot"] --> T1{"1️⃣ Tier 1:<br/>curl ollama.com/install.sh"}
    T1 -->|"Success"| Done["✅ Configure Systemd<br/>& Pull Models"]
    T1 -->|"Timeout / Error"| T2{"2️⃣ Tier 2:<br/>GitHub Releases API<br/>ollama-linux-amd64.tgz"}
    T2 -->|"Success"| Done
    T2 -->|"Rate Limit / Error"| T3{"3️⃣ Tier 3:<br/>aws s3 cp s3://bucket/scripts/install.sh<br/>(Pre-uploaded by Terraform)"}
    T3 -->|"Success"| Done
```

1. **Tier 1 (Official CDN):** Attempts `curl -fsSL --connect-timeout 10 https://ollama.com/install.sh | sh`.
2. **Tier 2 (GitHub Releases Binary):** Queries `api.github.com/repos/ollama/ollama/releases/latest` and extracts `ollama-linux-amd64.tgz` directly to `/usr/local`.
3. **Tier 3 (Private S3 Fallback):** Terraform uploads the local `compute/install.sh` to `s3://<YOUR_AWS_BACKUP_BUCKET>/scripts/install.sh` during `terraform apply`. If both external CDNs fail, the instance pulls `install.sh` from S3.

---

## 🧠 3. Recommended Ollama Models on AWS `g5.xlarge` (NVIDIA A10G 24GB)

| 🦙 Ollama Model Tag | 📏 Params | 🗜️ Quantization | 💾 VRAM Usage | ⚡ Speed on A10G (tok/s) | 🎯 Deployment Topology & Use Case |
| :--- | :---: | :---: | :---: | :---: | :--- |
| `qwen2.5-coder:7b` | 7.6B | `Q4_K_M` (4-bit) | ~4.7 GB | ~90 – 110 t/s | ✅ **Default (`single-instance`):** Fast code generation, unit tests & docstrings. |
| `qwen2.5:7b` | 7.6B | `Q4_K_M` (4-bit) | ~4.7 GB | ~90 – 110 t/s | ✅ **Default (`single-instance`):** Technical documentation & general Q&A. |
| `qwen2.5-coder:14b` | 14.7B | `Q4_K_M` (4-bit) | ~9.0 GB | ~52 – 65 t/s | 🏆 **Default (`multi-instances` Node 0):** Complex multi-file architecture & coding. |
| `deepseek-r1:14b` | 14.7B | `Q4_K_M` (4-bit) | ~9.0 GB | ~50 – 62 t/s | 🧠 **Default (`multi-instances` Node 1):** Step-by-step code simulation & debugging. |
| `codestral:22b` | 22.2B | `Q4_0` (4-bit) | ~13.0 GB | ~35 – 42 t/s | 🏋️ High-capacity multi-language code synthesis on a single 24GB A10G. |

---

## 🚀 4. Step-by-Step Deployment Guide

### 📋 Prerequisites
1. Configure AWS CLI credentials for `ap-south-1`:
   ```bash
   aws configure
   ```
2. Create or choose an S3 bucket for Terraform state and an AWS EC2 key pair in `ap-south-1`.
3. Set your environment-specific values:
   ```bash
   STATE_BUCKET="YOUR_AWS_TERRAFORM_STATE_BUCKET"
   BACKUP_BUCKET="YOUR_AWS_BACKUP_BUCKET"
   AWS_KEY_NAME="YOUR_EC2_KEY_PAIR_NAME"
   ```
   Terraform backend bucket values are supplied at `terraform init` with `-backend-config` (backend blocks cannot read normal Terraform input variables). Use a separate state bucket or backend key for each deployment variant.

---

### 🛡️ Phase 1: One-Time Base Infrastructure Setup (`base-infra/`)

Navigate to `single-instance/base-infra/` (or `multi-instances/base-infra/`) and run once. This creates the VPC (`10.0.0.0/16`), public subnets across **all 3 AZs (`ap-south-1a`, `1b`, `1c`)**, Security Group locked to your `/32` IP, your S3 backup bucket, and the EC2 IAM Instance Profile:

```bash
cd single-instance/base-infra

terraform init -backend-config="bucket=${STATE_BUCKET}"
terraform validate

MY_IP="$(curl -s ifconfig.me)/32"

terraform plan -var="my_ip=$MY_IP" -var="backup_bucket_name=${BACKUP_BUCKET}"
terraform apply -var="my_ip=$MY_IP" -var="backup_bucket_name=${BACKUP_BUCKET}" -auto-approve

cd ../..
```

---

### ⚡ Phase 2: Daily GPU Compute Spin-Up

#### Option A: Single-Instance Spin-Up (`single-instance/compute/`)
```bash
cd single-instance/compute

terraform init -backend-config="bucket=${STATE_BUCKET}"
terraform plan -var="state_bucket_name=${STATE_BUCKET}" -var="key_name=${AWS_KEY_NAME}" -var="az=ap-south-1b"
terraform apply -var="state_bucket_name=${STATE_BUCKET}" -var="key_name=${AWS_KEY_NAME}" -var="az=ap-south-1b" -auto-approve

cd ../..
```
> 💡 **Multi-AZ Capacity Tip:** If `ap-south-1a` reports `InsufficientInstanceCapacity` for `g5.xlarge`, simply pass `-var="az=ap-south-1b"` or `-var="az=ap-south-1c"`.

#### Option B: Multi-Instance + ALB Spin-Up (`multi-instances/compute/`)
```bash
cd multi-instances/compute

terraform init -backend-config="bucket=${STATE_BUCKET}"
terraform apply -var="state_bucket_name=${STATE_BUCKET}" -var="key_name=${AWS_KEY_NAME}" -auto-approve
```
When complete, Terraform outputs `alb_dns_name` (`http://ollama-webui-alb-xxxx.ap-south-1.elb.amazonaws.com`), `public_ips`, `private_ips`, `instance_ids`, and `volume_ids`.
- Security group rules for **ALB $\rightarrow$ Port `8080`** and **inter-node Ollama Port `11434`** (`self = true`) are automatically provisioned by `multi-instances/compute/main.tf`.
- To link **Node 1 (`deepseek-r1:14b`)** into **Node 0's Open-WebUI**:
  1. Open `http://<alb_dns_name>` (or `http://<node_1_public_ip>:8080`).
  2. Go to **Admin Panel $\rightarrow$ Settings $\rightarrow$ Connections $\rightarrow$ Ollama API**.
  3. Add a second connection: `http://<node_2_private_ip>:11434` and click **Save**.

---

## 🔍 5. Verification Checklist Inside the EC2 Instance

SSH into your instance (`ssh -i <PATH_TO_EC2_PRIVATE_KEY> ubuntu@<PUBLIC_IP>`) and run:

0. **📜 Verify Cloud-Init Startup Completion:**
   ```bash
   sudo tail -n 30 /var/log/cloud-init-output.log
   ```
1. **💾 Verify 150 GB EBS Mount:**
   ```bash
   df -h | grep /mnt/disks/workspace
   ls -la /mnt/disks/workspace
   ```
2. **🦙 Verify Ollama Service, Loaded Models & GPU Residency:**
   *(Single-instance configures `OLLAMA_KEEP_ALIVE=-1` and `OLLAMA_LOAD_TIMEOUT=30m` so models remain warm in VRAM without cold-load timeouts).*
   ```bash
   ollama list
   ollama ps
   curl -s http://127.0.0.1:11434/api/tags | jq .
   ```
3. **🐳 Verify Open-WebUI Container:**
   ```bash
   sudo docker ps --filter "name=open-webui"
   ```
4. **🪣 Test Manual S3 Backup Script:**
   ```bash
   # Single-instance:
   sudo /usr/local/bin/backup_workspace.sh
   # Multi-instances (pass bucket name and node index):
   sudo /usr/local/bin/backup_workspace.sh "${BACKUP_BUCKET}" node-0

   aws s3 ls "s3://${BACKUP_BUCKET}/$(date +%Y-%m-%d)/"
   ```
5. **⏲️ Verify 30-Minute Backup Timer & Auto-Shutdown Schedule:**
   ```bash
   systemctl list-timers | grep llm-backup
   cat /run/systemd/shutdown/scheduled
   # To cancel auto-shutdown if extending your session:
   sudo shutdown -c
   ```

---

## 🧹 6. Fault-Tolerant Teardown & EBS Snapshot Workflow (`teardown.sh`)

At the end of your daily coding session, run `./teardown.sh` from `single-instance/` (or `multi-instances/`):

```bash
export STATE_BUCKET BACKUP_BUCKET
export AWS_KEY_NAME="YOUR_EC2_KEY_PAIR_NAME"
export SSH_KEY_PATH="<PATH_TO_EC2_PRIVATE_KEY>"
chmod +x teardown.sh
./teardown.sh
```

```mermaid
flowchart LR
    S1["1️⃣ Fetch S3 Remote State<br/>& Live EC2 State/IP"] --> S2["2️⃣ SSH Final Backup<br/>(webui.db + /code -> S3)"]
    S2 --> S3["3️⃣ Create EBS Snapshot<br/>(tag: llm-model-cache-snapshot)"]
    S3 --> S4["4️⃣ Prune Old Snapshots<br/>(Retain Latest 2)"]
    S4 --> S5["5️⃣ Terraform Destroy<br/>(EC2 & EBS Deleted - Base Intact)"]
```

- **Single-Instance (`single-instance/teardown.sh`):** Uses `.teardown_checkpoint` for fault-tolerant resume, snapshots the 150 GB EBS volume (`llm-model-cache-snapshot`), prunes older snapshots keeping the latest 2, and destroys `./compute`.
- **Multi-Instance (`multi-instances/teardown.sh`):** Triggers node-scoped S3 backups on both nodes, creates per-node EBS snapshots (`ollama-model-cache-snapshot-node-1` and `ollama-model-cache-snapshot-node-2`), prunes older snapshots per node (retaining the latest 2), and destroys the multi-node compute + ALB stack while leaving `base-infra` intact.


---

© 2026 Saurabh Sinha ([DigitalCloudNest.com](https://DigitalCloudNest.com)). All rights reserved.
