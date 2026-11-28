# 🦙 Self-Hosted Ollama + Open-WebUI on GCP (`asia-south1`)

![Engine](https://img.shields.io/badge/Inference-Ollama_Daemon-000000)
![GPU](https://img.shields.io/badge/GPU-NVIDIA_L4_(24GB_VRAM)-76B900?logo=nvidia&logoColor=white)
![UI](https://img.shields.io/badge/UI-Open_WebUI_(:8080)-4285F4)
![Storage](https://img.shields.io/badge/Backup-GCS_%2B_Disk_Snapshots-34A853)

This directory contains the Terraform Infrastructure-as-Code (IaC) and operational automation scripts to deploy a **Self-Hosted Ollama LLM Server** paired with **Open-WebUI** on a Google Cloud `g2-standard-8` (1x NVIDIA L4 24GB GPU) instance in Mumbai (`asia-south1`).

> 🔗 **Related Guides:** [🚀 Overall GCP README](../README.md) | [📚 LLM Models & Architecture Deep-Dive](../../LLM_Models.md) | [🖥️ Open-WebUI Administration & Usage Guide](../../openwebui.md) | [⚡ vLLM Multi-Model Guide](../vLLM/README.md)

---

## 🏗️ 1. Architecture & Workflow Diagram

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

---

## 🧠 2. Ollama Models Supported on NVIDIA L4 (24GB VRAM)

Ollama uses **GGUF quantized models** (defaulting to `Q4_K_M` / `Q4_0`) and automatically swaps models in and out of VRAM on demand. Below are the recommended models for your `g2-standard-8` instance:

| 🦙 Ollama Model Tag | 📏 Params | 🗜️ Quantization | 💾 VRAM Usage | 📐 Recommended Context (`num_ctx`) | ⚡ Speed (Tokens/sec) | 🎯 Primary Use Case |
| :--- | :---: | :---: | :---: | :---: | :---: | :--- |
| `ollama pull qwen2.5-coder:7b` | 7.6B | `Q4_K_M` (4-bit) | ~4.7 GB | 16k – 32k | ~65 – 80 t/s | ✅ **Pre-installed:** Fast code generation, unit tests & docstrings. |
| `ollama pull qwen2.5:7b` | 7.6B | `Q4_K_M` (4-bit) | ~4.7 GB | 16k – 32k | ~65 – 80 t/s | ✅ **Pre-installed:** General documentation, Q&A, and text summarization. |
| `ollama pull qwen2.5-coder:14b` | 14.7B | `Q4_K_M` (4-bit) | ~9.0 GB | 16k – 32k | ~35 – 45 t/s | 🏆 **Sweet Spot for 24GB L4:** Multi-file architecture, complex refactoring & simulation. |
| `ollama pull deepseek-r1:14b` | 14.7B | `Q4_K_M` (4-bit) | ~9.0 GB | 16k – 32k | ~35 – 42 t/s | 🧠 **Reasoning & Dry-Run Simulation:** Chain-of-thought code verification & bug hunting. |
| `ollama pull codestral:22b` | 22.2B | `Q4_0` (4-bit) | ~13.0 GB | 8k – 16k | ~22 – 28 t/s | 🏋️ High-capacity code completion across 80+ programming languages. |
| `ollama pull llama3.2-vision:11b` | 11B | `Q4_K_M` (4-bit) | ~7.9 GB | 8k – 16k | ~40 – 50 t/s | 👁️ **Vision-to-Code:** Convert UI screenshots and architecture diagrams into code. |
| `ollama pull qwen2.5-coder:32b` | 32.5B | `Q4_K_M` (4-bit) | ~19.8 GB | 2k – 4k (Tight) | ~12 – 15 t/s | ⚠️ Fits barely in 24GB VRAM (requires minimal context or partial CPU offload). |

---

## 📂 3. Directory Layout & Deployment Topologies

This folder provides **three deployment topologies** depending on your infrastructure isolation needs:

```text
gcp/ollama/
├── README.md                  # 📘 Detailed Ollama deployment & operations guide (this file)
├── command.txt                # ⌨️ Quick CLI reference commands
├── teardown.sh                # 🧹 Resilient 5-step checkpointed backup, snapshot & teardown script
├── base-infra/                # 🛡️ [Recommended - Part 1] Persistent VPC, Subnet, Firewalls & IAM SA
│   ├── main.tf
│   └── output.tf
├── compute/                   # ⚡ [Recommended - Part 2] Ephemeral G2 GPU VM + Snapshot Disk
│   ├── main.tf
│   ├── output.tf
│   └── startup.sh
├── mono-code-gpu/             # 📦 [Alternative A] Single-folder combined VPC + Compute deployment
│   ├── main.tf
│   ├── startup.sh
│   ├── connect.sh             # SSH Local Port-Forwarding helper
│   └── teardown.sh
└── default-vpc-gpu/           # 🚀 [Alternative B] Lightweight deployment into GCP's Default VPC
    ├── main.tf
    └── startup.sh
```

| 🏛️ Topology | 📁 Folder(s) | 🎯 When to Use |
| :--- | :--- | :--- |
| **1. Two-Tier Modular (Recommended)** | `base-infra/` + `compute/` | Best for daily create/destroy cycles. Keeps VPC, firewall rules, and IAM permanently provisioned at **$0/hr** while destroying and recreating only the GPU instance and disk via `teardown.sh`. |
| **2. All-in-One Monolithic** | `mono-code-gpu/` | Best for isolated single-run testing where networking, IAM, and GPU compute are created and destroyed together in a single Terraform state. |
| **3. Default VPC Quickstart** | `default-vpc-gpu/` | Best for quick sandbox evaluations inside an existing project's `default` network without creating a custom VPC. |

---

## 🚀 4. Step-by-Step Deployment Guide (Modular Topology)

Set these values for your environment before running Terraform:

```bash
PROJECT_ID="YOUR_GCP_PROJECT_ID"
BACKUP_BUCKET="YOUR_GCP_BACKUP_BUCKET"
GCP_SSH_USERNAME="<GCP_SSH_USERNAME>"
SSH_PUBLIC_KEY_PATH="$HOME/.ssh/id_rsa.pub"
SSH_PRIVATE_KEY_PATH="$HOME/.ssh/id_rsa"
MY_IP="$(curl -s ifconfig.me)/32"
```

### 📋 Prerequisites
1. Authenticate with Google Cloud:
   ```bash
   gcloud auth login
   gcloud auth application-default login
   ```
2. Ensure your GCS backup bucket exists:
   ```bash
   gcloud storage buckets create "gs://${BACKUP_BUCKET}" --location=asia-south1
   ```
3. Ensure you have a local SSH keypair (default `~/.ssh/id_rsa` and `~/.ssh/id_rsa.pub`), or generate one via `ssh-keygen -t rsa -b 4096 -f ~/.ssh/id_rsa`. You can override the public key path with `-var="ssh_public_key_path=/path/to/key.pub"`. Keep private keys local; never commit them.

---

### 🛡️ Phase 1: Provision Base Infrastructure (One-Time Setup)

Navigate to `base-infra/` and deploy the custom VPC (`llm-workspace-vpc`), subnet (`10.0.1.0/24`), firewall rules (port `22` restricted to your `/32` IP; ports `3000`, `8080`, `11434` for WebUI/Ollama), and GCS Service Account:

```bash
cd base-infra

terraform init
terraform validate

terraform plan \
  -var="project_id=${PROJECT_ID}" \
  -var="bucket_name=${BACKUP_BUCKET}" \
  -var="zone=asia-south1-c" \
  -var="my_ip=${MY_IP}"

terraform apply \
  -var="project_id=${PROJECT_ID}" \
  -var="bucket_name=${BACKUP_BUCKET}" \
  -var="zone=asia-south1-c" \
  -var="my_ip=${MY_IP}" \
  -auto-approve

cd ..
```

---

### ⚡ Phase 2: Provision Daily GPU Compute Stack

Whenever you want to start your daily coding/simulation session, apply the `compute/` configuration:

```bash
cd compute

terraform init
terraform validate

# Day 1 (fresh 150GB disk, no snapshot yet): pass -var="use_latest_snapshot=false"
# Day 2+ (after first teardown snapshot): use_latest_snapshot defaults to true!
terraform apply \
  -var="project_id=${PROJECT_ID}" \
  -var="bucket_name=${BACKUP_BUCKET}" \
  -var="zone=asia-south1-c" \
  -var="ssh_username=${GCP_SSH_USERNAME}" \
  -var="ssh_public_key_path=${SSH_PUBLIC_KEY_PATH}" \
  -var="use_latest_snapshot=false" \
  -auto-approve

cd ..
```

> 💡 **Cost & Duration Tuning Tips:**
> - **Spot Pricing (~65% Cheaper):** Uncomment the `scheduling` block in [compute/main.tf](./compute/main.tf#L80-L86) to provision `g2-standard-8` as a Spot VM.
> - **3-Hour Session Auto-Shutdown:** In [compute/startup.sh](./compute/startup.sh#L117), update `shutdown -h +60` to `shutdown -h +180` for a 3-hour automatic shutdown window.

---

## 🔍 5. Accessing & Verifying the Environment

Once `terraform apply` completes, retrieve the instance's `public_ip` output. Note that the startup script takes ~5–7 minutes on a fresh disk (or ~5 minutes on a snapshot-restored disk) to mount `/mnt/disks/workspace`, start Ollama, pull models, and launch Open-WebUI.

### 🌐 Accessing Open-WebUI
- **Direct Browser Access:** Navigate to `http://<PUBLIC_IP>:8080`
- **Via SSH Tunnel (Recommended for Security, see `mono-code-gpu/connect.sh`):**
  ```bash
  ssh -i ~/.ssh/id_rsa \
    -L 127.0.0.1:3000:localhost:8080 \
    -L 127.0.0.1:11434:localhost:11434 \
    ${GCP_SSH_USERNAME}@<PUBLIC_IP>
  ```
  Then open `http://localhost:3000` in your browser.

### ✅ Post-Deployment Verification Checklist
SSH into the instance (`ssh -i ~/.ssh/id_rsa ${GCP_SSH_USERNAME}@<PUBLIC_IP>`) and run:

0. **📜 Verify Startup Script Execution:**
   ```bash
   sudo journalctl -u google-startup-scripts.service
   ```

1. **💾 Verify Persistent Disk Mount & Storage Paths:**
   ```bash
   df -h | grep /mnt/disks/workspace
   ls -la /mnt/disks/workspace
   ```
   *Expected:* 150 GB volume mounted at `/mnt/disks/workspace` containing `ollama/`, `open-webui/`, and `code/`.

2. **🦙 Verify Ollama Daemon & Downloaded Models:**
   ```bash
   ollama list
   curl -s http://127.0.0.1:11434/api/tags | jq .
   ```
   *Expected:* Shows `qwen2.5-coder:7b` and `qwen2.5:7b` (plus any additional models you pulled).

3. **🐳 Verify Open-WebUI Container:**
   ```bash
   sudo docker ps --filter "name=open-webui"
   ```
   *Expected:* Container `open-webui` is `Up` with host network binding on port `8080`.

4. **🪣 Verify SQLite3 Hot-Backup & GCS Sync Script:**
   ```bash
   sudo /usr/local/bin/backup_workspace.sh
   ```
   *Expected:* Safely backs up `/mnt/disks/workspace/open-webui/webui.db` to `gs://<BUCKET_NAME>/YYYY-MM-DD/chat/webui.db` and syncs `/mnt/disks/workspace/code` to `gs://<BUCKET_NAME>/YYYY-MM-DD/code/`.

5. **⏲️ Verify Systemd Backup Timer & Auto-Shutdown Schedule:**
   ```bash
   systemctl list-timers | grep llm-backup
   sudo shutdown --show
   # To cancel auto-shutdown if extending your session:
   sudo shutdown -c
   ```

---

## 🛠️ 6. Troubleshooting Common Ollama & GCP Errors

| 🚨 Error / Symptom | 🔍 Root Cause | 🛠️ Fix / Resolution |
| :--- | :--- | :--- |
| **`panic: $HOME is not defined`** during startup script execution | GCP metadata startup scripts execute as `root` without `$HOME` set in the environment, causing the Ollama CLI/installer to panic. | Fixed in `startup.sh` via `export HOME="/root"` at line 6 and `/etc/systemd/system/ollama.service.d/override.conf`. |
| **Models disappear after reboot or fill up `/usr/share/ollama`** | Default Ollama installation stores weights on the 50 GB root disk under `/usr/share/ollama/.ollama/models`. | Overridden via systemd environment variable `OLLAMA_MODELS=/mnt/disks/workspace/ollama` so weights persist on the 150 GB disk. |
| **Open-WebUI shows "Unable to connect to Ollama"** | Ollama binds to `127.0.0.1:11434` by default, or Docker bridge network cannot reach host loopback. | Configured `OLLAMA_HOST=0.0.0.0:11434` in systemd override and launched Open-WebUI with `--network=host`. |
| **`Error: Snapshot llm-model-cache-latest not found`** on first `terraform apply` | On Day 1 in a new project, `llm-model-cache-latest` does not exist yet (`compute/main.tf` defaults `use_latest_snapshot = true` for Day 2+ convenience). | Pass `-var="use_latest_snapshot=false"` on your very first Day-1 apply to create a fresh disk. Omit it on Day 2+ to automatically re-hydrate from `llm-model-cache-latest`. |
| **High VRAM usage when switching between multiple models** | By default, Ollama keeps recently used models in VRAM for 5 minutes (`OLLAMA_KEEP_ALIVE=5m`). | Set `Environment="OLLAMA_MAX_LOADED_MODELS=1"` in `/etc/systemd/system/ollama.service.d/override.conf` to immediately evict the previous model when loading a new 14B model. |

---

## 🧹 7. Preserving Memory, Code & Teardown Workflow (`teardown.sh`)

At the end of your daily session, **do not** run `terraform destroy` directly. Instead, run `teardown.sh` from the `gcp/ollama/` directory:

```bash
export PROJECT_ID="YOUR_GCP_PROJECT_ID"
export BUCKET_NAME="YOUR_GCP_BACKUP_BUCKET"
export GCP_SSH_USERNAME="<GCP_SSH_USERNAME>"
export SSH_PRIVATE_KEY_PATH="$HOME/.ssh/id_rsa"
export SSH_PUBLIC_KEY_PATH="$HOME/.ssh/id_rsa.pub"
chmod +x teardown.sh
./teardown.sh
```

```mermaid
flowchart LR
    S1["1️⃣ Query Live State<br/>(Terraform + gcloud)"] --> S2["2️⃣ SSH Final Backup<br/>(webui.db + /code -> GCS)"]
    S2 --> S3["3️⃣ Disk Snapshot<br/>(Update llm-model-cache-latest)"]
    S3 --> S4["4️⃣ Prune Old Snapshots<br/>(Keep Latest 2)"]
    S4 --> S5["5️⃣ Terraform Destroy<br/>(Compute Billing = $0/hr)"]
```

### Why `teardown.sh` is Fault-Tolerant
- Saves progress after each stage in `.teardown_checkpoint`. If your internet connection drops during snapshot creation, simply re-run `./teardown.sh` and it will attach to the in-flight GCP snapshot and resume from where it left off.


---

© 2026 Saurabh Sinha ([DigitalCloudNest.com](https://DigitalCloudNest.com)). All rights reserved.
