# 🚀 Enterprise Self-Hosted LLM Platform on Google Cloud (GCP)

![Cloud](https://img.shields.io/badge/Google_Cloud-asia--south1_(Mumbai)-4285F4?logo=googlecloud&logoColor=white)
![GPU](https://img.shields.io/badge/GPU-NVIDIA_L4_(24GB_VRAM)-76B900?logo=nvidia&logoColor=white)
![IaC](https://img.shields.io/badge/IaC-Terraform_%3E%3D1.3-7B42BC?logo=terraform&logoColor=white)
![Serving](https://img.shields.io/badge/Engines-Ollama_%7C_vLLM-FF6F00)
![UI](https://img.shields.io/badge/Frontend-Open_WebUI-000000)

An automated, repeatable, and cost-optimized Infrastructure-as-Code (Terraform) platform for deploying **Self-Hosted Multi-Model Large Language Models (LLMs)** on Google Cloud GPU instances (`g2-standard-8` with **1x NVIDIA L4 24GB VRAM**) in the **Mumbai (`asia-south1`)** region.

> 📚 **Deep-Dive Companion Guides:**
> - [**LLM_Models.md**](../LLM_Models.md) — Genesis of LLMs, Model Taxonomies, Quantization (AWQ/GGUF), Ollama vs. vLLM Internals, LLM Performance Benchmarks, and Enterprise Observability.
> - [**openwebui.md**](../openwebui.md) — Open-WebUI Administration, User Onboarding (RBAC), Model Onboarding, Side-by-Side Multi-Model Evaluation, IDE Integration, and Parameter Tuning.
> - [**AWS Platform Guide**](../aws/README.md) — Equivalent deployment architecture for Amazon Web Services (`ap-south-1`).

---

## 🎯 1. Executive Summary & Enterprise Business Case

Enterprises adopting Generative AI for software engineering, code generation, documentation, and algorithmic simulation face critical governance, security, and financial hurdles with public frontier APIs. This platform solves those challenges by providing an **ephemeral, private, self-hosted LLM workspace**:

| 🏛️ Business Driver | ⚠️ Challenge with Public Frontier APIs | ✅ Our Self-Hosted GCP Solution |
| :--- | :--- | :--- |
| **🔒 a. Data Privacy & Security** | Sending proprietary source code, internal architecture docs, and sensitive schemas to external third-party APIs creates compliance and IP leakage risks. | **100% Data Sovereignty:** Models run locally inside an isolated GCP VPC (`10.0.1.0/24`). SSH access is locked strictly to authorized `/32` CIDR IPs, and all weights, prompts, chat histories, and generated code stay inside your GCP project and private GCS buckets. |
| **💰 b. Token Budget Predictability** | Pay-per-token pricing scales unpredictably with long context windows, multi-turn debugging, agentic loops, and team-wide usage—leading to budget overruns. | **Zero Token Cost:** Unlimited prompt and completion tokens at fixed hourly infrastructure rates. Run heavy code generation, repo-level documentation, and iterative simulations without token metering. |
| **📉 c. Ephemeral Infra Cost Control** | Leaving GPU instances running 24/7 (~$650+/month) wastes budget when engineers only actively use models for a few hours per day. | **Scale-to-Zero Compute:** Decouples zero-cost base networking/IAM (`base-infra`) from hourly GPU compute (`compute`). Spin up the GPU VM for your daily 2–3 hour session (~$0.30/hr Spot or ~$0.90/hr On-Demand) and destroy it afterward while retaining all state via snapshots. |
| **⏱️ d. Automated Idle / Duration Shutdown** | Engineers may forget to terminate expensive GPU instances after completing their work sessions. | **Built-in Auto-Shutdown Guardrails:** Every instance registers a kernel-level `shutdown -h +<minutes>` timer on boot (configurable for 60, 120, 180, or 240 minutes), guaranteeing the VM halts automatically even if left unattended. |
| **⚙️ e. Dual Inference Engine Flexibility** | Different workloads require different serving characteristics—either lightweight local simplicity or high-throughput concurrent serving. | **Ollama & vLLM Stacks:** Choose between **Ollama** (streamlined GGUF model management) or **vLLM** (production OpenAI-compatible engine supporting AWQ quantization, Split-VRAM multi-model concurrency, and dynamic runtime LoRA adapters). |
| **🖥️ f. Unified Chat & Workspace UI** | CLI-only models lack usability for iterative code review, side-by-side model evaluation, and persistent prompt history. | **Open-WebUI Control Plane:** Pre-configured Docker deployment of **Open-WebUI** on port `8080`, providing a ChatGPT-like interface, multi-model side-by-side comparison, tool calling, and SQLite-backed conversation persistence. |

---

## 🏗️ 2. High-Level Architecture & Daily Lifecycle

### 🌐 Infrastructure Architecture Diagram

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

### 🔄 Repeatable Daily Session Lifecycle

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

---

## 🧠 3. GPU Model Compatibility & Sizing Matrix (NVIDIA L4 — 24GB VRAM)

The `g2-standard-8` instance provides **1x NVIDIA L4 GPU** with **24 GB physical GDDR6 memory** (**~22.03 GiB usable CUDA VRAM**). Below is the complete matrix of models that can be loaded for **Code Generation, Documentation, Reasoning, and Simulation**:

| 🤖 Model Name | 📏 Params | 🗜️ Quantization | 💾 Weight VRAM | 📐 Max Context (on 24GB L4) | ⚡ Serving Engine | 🤝 Concurrent Capable? | 🎯 Ideal Enterprise Use Case |
| :--- | :---: | :---: | :---: | :---: | :---: | :---: | :--- |
| **`Qwen2.5-Coder-14B-Instruct`** | 14.7B | **4-bit AWQ / Q4_K_M** | ~9.2 GB | **16k – 32k** | vLLM / Ollama | Single (or Asym Split w/ 7B) | 🏆 **Primary Choice:** Complex multi-file code generation, refactoring, and technical documentation. |
| **`DeepSeek-R1-Distill-Qwen-14B`** | 14.7B | **4-bit AWQ / Q4_K_M** | ~9.2 GB | **16k – 32k** | vLLM / Ollama | Single (Sequential Swap) | 🧠 **Simulation & Verification:** Step-by-step dry-run code execution traces, algorithmic edge-case analysis. |
| **`Qwen2.5-Coder-7B-Instruct`** | 7.6B | **4-bit AWQ / Q4_K_M** | ~4.5 GB | **8k – 32k** | vLLM / Ollama | ✅ **Yes** (43% VRAM Split) | ⚡ Fast inline code completion, unit test generation, and dual-model side-by-side serving. |
| **`DeepSeek-R1-Distill-Qwen-7B`** | 7.6B | **4-bit AWQ / Q4_K_M** | ~4.5 GB | **8k – 32k** | vLLM / Ollama | ✅ **Yes** (43% VRAM Split) | 🔍 Paired on Port `8001` alongside Coder-7B (`:8000`) to review and simulate generated code in real time. |
| **`Qwen2.5-7B-Instruct` (+ LoRAs)** | 7.6B | **4-bit AWQ** + FP16 LoRA | ~4.6 GB + ~150 MB/LoRA | **16k – 32k** | vLLM (`option3`) | ✅ **Yes** (Up to 4 active LoRAs) | 🔌 **Dynamic Multi-LoRA:** Shared base model hot-loading domain adapters (e.g., Text-to-SQL, internal API specs). |
| **`Llama-3.2-11B-Vision-Instruct`** | 11B | **4-bit AWQ / Q4_K_M** | ~6.8 GB | **8k – 16k** | vLLM / Ollama | Single | 👁️ **Multimodal Vision:** Extracting architecture diagrams, UI mockups, and screenshots into code/docs. |
| **`Qwen2.5-VL-7B-Instruct`** | 7.6B | **4-bit AWQ / Q4_K_M** | ~5.2 GB | **8k – 16k** | vLLM / Ollama | ✅ **Yes** (with 7B Coder) | 📊 Parsing PDFs, flowcharts, and system diagrams into Markdown documentation and code stubs. |
| **`Codestral-22B-v0.1`** | 22B | **4-bit GGUF (Q4_K_M)** | ~13.0 GB | **8k – 12k** | Ollama / vLLM | Single (Tight KV Cache) | 🏋️ Maximum parameter density on a single L4 for heavy multi-language code synthesis. |
| **`Gemma-2-9B-It`** | 9.2B | **4-bit AWQ / Q4_K_M** | ~5.8 GB | **16k** | vLLM / Ollama | ✅ **Yes** (with 3B/7B model) | 📝 High-clarity technical writing, PR summaries, and docstring generation. |
| **`Qwen2.5-Coder-14B-Instruct` (Native)**| 14.7B | ❌ **BF16 / FP16** | ~29.4 GB | ❌ **OOM Error** | N/A | ❌ Exceeds 24GB L4 VRAM | ⚠️ *Cannot run unquantized on 1x L4—requires 4-bit AWQ/GGUF quantization.* |

---

## 🛠️ 4. Common Self-Hosted LLM Errors & Engineering Mitigations

During the engineering and testing of this platform on GCP `g2-standard-8` instances, several critical infrastructure and runtime errors were encountered and solved. Keep this reference handy when operating or customizing the stack:

| 🚨 Error / Symptom | 🔍 Root Cause | 🛠️ Built-In Fix / Mitigation in This Repo |
| :--- | :--- | :--- |
| **1. Root Volume Disk Exhaustion**<br>`write /var/lib/containerd/...: no space left on device` | `vllm/vllm-openai:latest` layers decompress to **~35 GB**, filling up a standard 50 GB root boot partition before Hugging Face weights even download. | Relocated `/var/lib/docker` and `/var/lib/containerd` via filesystem `mount --bind` onto the 150 GB secondary disk (`/mnt/disks/workspace/docker`) in `startup.sh`. |
| **2. CUDA Out of Memory (OOM) on 14B Models**<br>`torch.OutOfMemoryError: CUDA out of memory` | Loading `Qwen2.5-Coder-14B` in native 16-bit (`BF16`) requires **~29.4 GB** of VRAM, exceeding the L4's 22.03 GiB usable CUDA memory. | Standardized on **4-bit AWQ** (`--quantization awq`) for vLLM and **GGUF Q4** for Ollama, shrinking 14B weights to **~9.2 GB** while preserving ~99% accuracy and leaving ~10 GB for KV cache. |
| **3. Orphaned `VLLM::EngineCore` GPU Processes**<br>`ValueError: No available memory for the cache blocks. Estimated maximum model length is 1456` | Force-killing or restarting a vLLM Docker container can leave zombie `VLLM::EngineCore` Python processes holding 14+ GB of GPU VRAM. | `switch-vllm.sh` includes a `cleanup_gpu()` function that queries `nvidia-smi --query-compute-apps=pid`, runs `kill -9` on lingering PIDs, and verifies free VRAM before starting a new container. |
| **4. Open-WebUI Tool Calling `HTTP 400`**<br>`"auto" tool choice requires --enable-auto-tool-choice and --tool-call-parser to be set` | Open-WebUI passes `tool_choice: "auto"` by default in chat completion payloads, which vLLM rejects unless a parser is explicitly registered. | Added `--enable-auto-tool-choice` and `--tool-call-parser hermes` to all vLLM container launch commands. |
| **5. Non-Interactive GPG Failure in Startup Script**<br>`gpg: cannot open '/dev/tty': No such device or address` | GCP startup scripts execute non-interactively via `google-metadata-script-runner`. Running `gpg --dearmor` without batch flags hangs or crashes if the keyring file exists. | Added `--batch --yes --dearmor` flags to all `gpg` repository key imports in `startup.sh`. |
| **6. Ollama Daemon Panic in Cloud-Init**<br>`panic: $HOME is not defined` | GCP metadata startup scripts run as `root` with a stripped environment lacking `$HOME`, causing `ollama pull` and installer scripts to panic. | Explicitly exported `export HOME="/root"` and standard `PATH` at the top of `startup.sh` and configured `/etc/systemd/system/ollama.service.d/override.conf`. |
| **7. SQLite Database Corruption on Backup**<br>`Error: database is locked` or corrupted `webui.db` | Copying `/mnt/disks/workspace/open-webui/webui.db` directly with `cp` or `gsutil` while Open-WebUI is actively writing chat messages corrupts the WAL/SQLite state. | `/usr/local/bin/backup_workspace.sh` uses SQLite's online backup API (`sqlite3 webui.db ".backup /tmp/webui.db"`) before uploading `/tmp/webui.db` to GCS. |
| **8. Initial Terraform Apply Snapshot Error**<br>`Error: Snapshot llm-model-cache-latest not found` | On Day 1 in a new project, `llm-model-cache-latest` does not exist yet for `data.google_compute_snapshot`. | Pass `-var="use_latest_snapshot=false"` on Day 1 to create a fresh disk (`compute/main.tf` defaults `use_latest_snapshot = true` for Day 2+ automatic snapshot re-hydration; `mono-code-gpu/main.tf` defaults to `false`). |
| **9. GCP L4 GPU Quota / Zone Exhaustion**<br>`ZONE_RESOURCE_POOL_EXHAUSTED` or `Quota 'NVIDIA_L4_GPUS' exceeded` | Insufficient regional GPU quota or temporary L4 stockout in a single Mumbai zone (e.g., `asia-south1-c`). | Request `NVIDIA_L4_GPUS >= 1` quota in `asia-south1` and pass `-var="zone=asia-south1-b"` (or `asia-south1-a`) to switch zones seamlessly. |

---

## 📂 5. Repository Structure & Navigation

```text
gcp/
├── README.md                  # 🚀 Overall GCP Architecture, Model Matrix & Troubleshooting (this file)
├── ollama/                    # 🦙 Stack 1: Ollama + Open-WebUI Deployment
│   ├── README.md              # Detailed Ollama deployment & operations guide
│   ├── base-infra/            # VPC, Subnet, Firewalls, Service Account & GCS IAM
│   ├── compute/               # Modular G2 L4 GPU VM + Snapshot-hydrated 150GB disk
│   ├── default-vpc-gpu/       # Simplified deployment using GCP Default VPC
│   ├── mono-code-gpu/         # All-in-one single-state Terraform template
│   ├── teardown.sh            # Resilient 5-step checkpointed backup, snapshot & destroy
│   └── command.txt            # Quick CLI reference & verification commands
└── vLLM/                      # ⚡ Stack 2: vLLM + Open-WebUI Multi-Model Deployment
    ├── README.md              # Detailed vLLM deployment & multi-model serving guide
    ├── base-infra/            # VPC, Subnet, Firewalls (8000/8080), SA & GCS State Backend
    ├── compute-prebaked-image/# Fast-boot G2 VM using pre-baked CUDA 12.9 / NVIDIA 580 DLVM
    ├── compute-install-nvidia/# Bare-metal Ubuntu 22.04 build installing NVIDIA 550 drivers
    └── command.txt            # Quick CLI reference & verification commands
```

---

## ⚖️ 6. Quick Comparison: Ollama vs. vLLM Stack

| Feature / Criteria | 🦙 Ollama Stack (`./ollama`) | ⚡ vLLM Stack (`./vLLM`) |
| :--- | :--- | :--- |
| **Primary Use Case** | Rapid prototyping, single-developer coding/documentation workflows, and simple CLI model management. | Production-grade OpenAI API compatibility, PagedAttention high throughput, and concurrent multi-model serving. |
| **Quantization Format** | GGUF (`qwen2.5-coder:7b`, `qwen2.5-coder:14b`, `deepseek-r1:14b`) | 4-bit AWQ (`Qwen2.5-Coder-14B-Instruct-AWQ`, `deepseek-r1-distill-qwen-14b-awq`) |
| **Multi-Model Strategy** | Automatic on-demand model loading/unloading managed by Ollama daemon (`:11434`). | **3 Modes via `switch-vllm.sh`:**<br>1. Sequential 14B Swap (`:8000`)<br>2. Concurrent Split-VRAM 7B+7B (`:8000` & `:8001`)<br>3. Dynamic Multi-LoRA hot-loading |
| **Tool Calling / Agents** | Native Ollama tool support | `--enable-auto-tool-choice --tool-call-parser hermes` enabled out of the box |
| **Documentation Link** | 👉 [**Open Ollama README**](./ollama/README.md) | 👉 [**Open vLLM README**](./vLLM/README.md) |

---

## 💡 7. Architectural Recommendations & Future Enhancements

1. **Enable Spot Provisioning for 60–70% Cost Savings:**
   - For a 3-hour daily coding/simulation session in `asia-south1`, enabling the `SPOT` scheduling block in `compute/main.tf` drops your hourly GPU rate from **~$0.90/hr to ~$0.30/hr** (~$27/month vs. ~$81/month). Because `llm-backup.timer` backs up your SQLite chat history and `/code` workspace to GCS every 15–30 minutes, preemption risk causes zero data loss.
2. **Add an Idle GPU Activity Monitor (Smart Auto-Shutdown):**
   - Currently, `shutdown -h +180` enforces a fixed hard stop. You can pair it with a lightweight `systemd` script that checks `nvidia-smi --query-gpu=utilization.gpu` every 5 minutes and triggers `/usr/local/bin/backup_workspace.sh && shutdown -h now` if GPU utilization remains `0%` for 30 consecutive minutes.
3. **Automatic GCS Chat History Restore on Cold Disks:**
   - If you ever deploy into a fresh zone without a disk snapshot, adding a 3-line check in `startup.sh` to copy the latest `gs://<BUCKET_NAME>/*/chat/webui.db` into `/mnt/disks/workspace/open-webui/webui.db` before launching the `open-webui` container ensures 100% seamless chat memory continuity even without disk snapshots.
4. **GCP Application Ingress Is Admin-IP Restricted:**
   - The GCP Ollama and vLLM firewall rules use `var.my_ip` for application ports as well as SSH. Use your current public IP in CIDR notation (typically `/32`), or connect through an SSH tunnel.


---

© 2026 Saurabh Sinha ([DigitalCloudNest.com](https://DigitalCloudNest.com)). All rights reserved.
