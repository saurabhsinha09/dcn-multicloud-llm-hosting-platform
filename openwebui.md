# 🖥️ Open-WebUI Enterprise Administration, Onboarding & Usage Guide

![Open-WebUI](https://img.shields.io/badge/Frontend-Open_WebUI_(:8080)-000000)
![Backends](https://img.shields.io/badge/Backends-Ollama_(:11434)_%7C_vLLM_(:8000%2F:8001)-FF6F00)
![Persistence](https://img.shields.io/badge/Database-SQLite_(webui.db)_%2B_S3_%2F_GCS_Backup-34A853)
![Security](https://img.shields.io/badge/Access-RBAC_%7C_JWT_API_Keys_%7C_SSH_Tunnel-4285F4)

**Open-WebUI** (`ghcr.io/open-webui/open-webui:main`) serves as the unified control plane, chat interface, RAG workspace, and API gateway across both the **Ollama** and **vLLM** deployments in this repository.

> 🔗 **Multi-Cloud Navigation Hub:**
> - **Master Overview & Guides:** [🌐 Root README](./README.md) | [🧠 LLM Models & Architecture Deep-Dive](./LLM_Models.md)
> - **AWS Documentation (`ap-south-1`):** [🟧 AWS Overview](./aws/README.md) | [🦙 AWS Ollama (Single & Multi-Node ALB)](./aws/ollama/README.md) | [⚡ AWS vLLM (Symmetric & Asymmetric Split)](./aws/vLLM/README.md)
> - **GCP Documentation (`asia-south1`):** [🟦 GCP Overview](./gcp/README.md) | [🦙 GCP Ollama](./gcp/ollama/README.md) | [⚡ GCP vLLM](./gcp/vLLM/README.md)

---

## 📑 Table of Contents
1. [🏗️ 1. Open-WebUI Architecture in Our Stack](#️-1-open-webui-architecture-in-our-stack)
2. [👥 2. User Onboarding & Enterprise Access Control](#-2-user-onboarding--enterprise-access-control)
3. [🧠 3. Models Onboarding: Ollama, vLLM & Custom Presets](#-3-models-onboarding-ollama-vllm--custom-presets)
4. [🔐 4. Models Access, Multi-Model Chat & IDE Integration](#-4-models-access-multi-model-chat--ide-integration)
5. [🎛️ 5. Necessary Parameters & Optimal Tuning Matrix](#️-5-necessary-parameters--optimal-tuning-matrix)
6. [💾 6. Preserving Memory, Chat History & RAG Knowledge Bases](#-6-preserving-memory-chat-history--rag-knowledge-bases)
7. [💡 7. Enterprise Best Practices & Suggestions](#-7-enterprise-best-practices--suggestions)

---

## 🏗️ 1. Open-WebUI Architecture in Our Stack

Open-WebUI runs as a host-networked Docker container on port **`8080`** and persists all state onto the **150 GB secondary persistent disk (`/mnt/disks/workspace/open-webui`)**:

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

---

## 👥 2. User Onboarding & Enterprise Access Control

Open-WebUI supports two authentication postures depending on whether the instance is used by a **single developer** or a **multi-user engineering team**:

### 🔀 Authentication Modes (`WEBUI_AUTH`)

| Mode | Environment Flag | Behavior & When to Use |
| :--- | :---: | :--- |
| **1. Multi-User Enterprise RBAC (Default)** | `WEBUI_AUTH="true"` *(or omitted)* | **Recommended for Teams:** Enables login screen, role-based access control (`Admin`, `User`, `Pending`), isolated private chat histories per user, and model visibility permissions. |
| **2. Single-User Instant Mode** | `-e WEBUI_AUTH="false"` | **Local testing only:** Bypasses login. Do not use when the WebUI is reachable by other users or from the public internet. |

---

### 🔄 Step-by-Step User Onboarding Workflow (Multi-User RBAC Mode)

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

1. **Claiming the Master Admin Account:**
   - The **very first user** to sign up on a fresh `/mnt/disks/workspace/open-webui/webui.db` automatically becomes the **Super Admin**.
2. **Securing New Sign-Ups (`Admin Panel` $\rightarrow$ `Settings` $\rightarrow$ `General`):**
   - **Enable New Sign Ups:** Toggle **ON** while onboarding your team (or **OFF** to allow only Admin-created accounts).
   - **Default User Role:** Set to **`pending`** so nobody who discovers the IP can run GPU inference until explicitly approved by the Admin.
3. **Creating Users Manually or via CSV Import (`Admin Panel` $\rightarrow$ `Users`):**
   - Click **`+ Add User`** in the top-right to manually provision a team member's `Name`, `Email`, `Password`, and `Role` (`User` or `Admin`), or bulk-import users via CSV.
4. **Creating User Groups (`Admin Panel` $\rightarrow$ `Users` $\rightarrow$ `Groups`):**
   - Create functional groups (e.g., `Code-Gen-Team`, `SQL-Analysts`, `Simulation-Reviewers`) and configure group-level permissions (such as whether users can upload files, execute Python code, or delete chats).

---

## 🧠 3. Models Onboarding: Ollama, vLLM & Custom Presets

Depending on which inference engine you deployed, models are onboarded into Open-WebUI through **Admin Panel $\rightarrow$ Settings $\rightarrow$ Connections**.

```mermaid
flowchart TB
    Conn["⚙️ Admin Panel -> Settings -> Connections"]
    Conn --> OllamaConn["🦙 Ollama API<br/>URL: http://127.0.0.1:11434"]
    Conn --> OpenAIConn["⚡ OpenAI-Compatible API (vLLM)<br/>URL 1: http://127.0.0.1:8000/v1 (Key: none)<br/>URL 2: http://127.0.0.1:8001/v1 (Key: none)"]

    OllamaConn --> PullUI["📥 Pull GGUF Models Directly in UI<br/>Admin Panel -> Settings -> Models<br/>Type: 'qwen2.5-coder:14b' -> Click Download"]
    OpenAIConn --> SyncVLLM["🔄 Auto-Discovers Active vLLM Models<br/>• Option 1: 14B Coder / 14B Reasoner (:8000)<br/>• Option 2: 7B Coder (:8000) + 7B Reasoner (:8001)<br/>• Option 3: Base 7B + All Hot-Loaded LoRAs (:8000)"]
```

### 🦙 Path A: Onboarding Models in the Ollama Stack ([AWS](./aws/ollama/README.md) & [GCP](./gcp/ollama/README.md))

1. **Verify Local Connection (`Single-Instance` on AWS & GCP):**
   - Go to **Admin Panel $\rightarrow$ Settings $\rightarrow$ Connections**.
   - Ensure **Ollama API** is enabled and set to `http://127.0.0.1:11434`. Click the **Verify (🔄)** icon.
2. **Onboarding a Second GPU Node (`AWS Multi-Instance ALB Cluster` — [aws/ollama/multi-instances](./aws/ollama/README.md)):**
   - When deploying the 2-node AWS cluster (`Node 0` running `qwen2.5-coder:14b` + Open-WebUI and `Node 1` running `deepseek-r1:14b`), go to **Admin Panel $\rightarrow$ Settings $\rightarrow$ Connections $\rightarrow$ Ollama API**, click **`+` (Add Connection)**, and enter `http://<NODE_1_PRIVATE_IP>:11434`. Both 14B models across both GPUs now appear in one unified dropdown!
3. **Pulling Additional Models Without SSH (Directly from Open-WebUI):**
   - Go to **Admin Panel $\rightarrow$ Settings $\rightarrow$ Models**.
   - Under **"Pull a model from Ollama.com"**, enter any model tag (e.g., `qwen2.5-coder:14b` or `deepseek-r1:14b`) and click the **Download** icon.
   - Open-WebUI streams a live download progress bar and stores the weights directly on `/mnt/disks/workspace/ollama`.

---

### ⚡ Path B: Onboarding Models in the vLLM Stack ([AWS](./aws/vLLM/README.md) & [GCP](./gcp/vLLM/README.md))

1. **Single-Port Onboarding (Option 1 Sequential 14B & Option 3 Multi-LoRA):**
   - Go to **Admin Panel $\rightarrow$ Settings $\rightarrow$ Connections**.
   - Under **OpenAI API**, verify `http://127.0.0.1:8000/v1` is listed (with API Key set to `none`).
   - Whenever you swap models via `sudo switch-vllm.sh option1 reasoner` or hot-load a LoRA adapter via `sudo switch-vllm.sh load-lora qwen-sql ...`, simply click the **Refresh/Verify (🔄)** icon in Connections (or refresh your browser) and the newly loaded model/LoRA immediately appears in the model selector dropdown!
2. **Dual-Port Onboarding (Option 2 Concurrent Split-VRAM — Symmetric `7B+7B` or AWS Asymmetric `14B+7B`):**
   - When running `sudo switch-vllm.sh option2` (or `sudo switch-vllm.sh option2 asymmetric` on AWS), vLLM serves the Primary Coder model on port `8000` and the Secondary Reasoner/Assistant model on port `8001`.
   - In **Admin Panel $\rightarrow$ Settings $\rightarrow$ Connections $\rightarrow$ OpenAI API**, click the **`+` (Add Connection)** button:
     - **URL:** `http://127.0.0.1:8001/v1`
     - **API Key:** `none`
   - Click **Save**. Both models are now simultaneously available in the chat dropdown!

---

### 🛠️ Path C: Creating Custom Task-Specific Model Presets (`Workspace` $\rightarrow$ `Models`)

You can wrap any base model (`Qwen2.5-Coder-14B` or `DeepSeek-R1-14B`) into a specialized enterprise assistant with a pre-configured **System Prompt**, **Temperature**, and **Knowledge Base**:

1. Click **Workspace** (left sidebar) $\rightarrow$ **Models** $\rightarrow$ **`+ Create Model`**.
2. Configure two presets for your workflow:
   - **Preset 1: `Enterprise-Code-Architect`**
     - *Base Model:* `Qwen/Qwen2.5-Coder-14B-Instruct-AWQ`
     - *System Prompt:* `"You are a Principal Cloud & Software Architect. Produce production-ready, modular, well-documented code with error handling, type hints, and unit tests."`
     - *Temperature:* `0.15`
   - **Preset 2: `Code-Simulator-and-Auditor`**
     - *Base Model:* `casperhansen/deepseek-r1-distill-qwen-14b-awq`
     - *System Prompt:* `"You are a formal verification and dry-run code simulation engine. Trace variable states step-by-step, identify concurrency/memory edge cases, and simulate execution outputs for given inputs."`
     - *Temperature:* `0.60`

---

## 🔐 4. Models Access, Multi-Model Chat & IDE Integration

### 🛡️ 1. Configuring Model Visibility & RBAC Access
By default, newly discovered models from Ollama or vLLM may be set to **Private (Admin-only)** in newer versions of Open-WebUI. To grant access to your users:
1. Go to **Admin Panel $\rightarrow$ Settings $\rightarrow$ Models** (or **Workspace $\rightarrow$ Models**).
2. Click the **Edit (Pencil ✏️)** icon next to the model (e.g., `Qwen/Qwen2.5-Coder-14B-Instruct-AWQ`).
3. Under **Visibility**:
   - Select **Public** (accessible to all approved signed-in users), **OR**
   - Select **Private** and assign specific **User Groups** (e.g., grant `qwen-sql` LoRA access to the `SQL-Analysts` group).
4. Click **Save & Update**.

---

### ⚖️ 2. Side-by-Side Multi-Model Evaluation (Code + Simulation Workflow)

When running **vLLM Option 2** (or multiple Ollama models), you can prompt two models simultaneously in the same chat window:

1. Open a **New Chat** in Open-WebUI.
2. Select **`Qwen/Qwen2.5-Coder-7B-Instruct-AWQ`** in the top-left model selector.
3. Click the **`+` (Add Model)** icon right next to the model name and select **`casperhansen/deepseek-r1-distill-qwen-7b-awq`**.
4. Submit your prompt (e.g., *"Write a Python rate-limiter using the token-bucket algorithm and simulate its behavior under a burst of 50 requests/sec"*).
5. Both models stream responses **side-by-side in parallel**—and you can click **"Merge Responses"** at the bottom to synthesize the best code and simulation trace!

---

### 💻 3. Connecting VS Code / JetBrains IDEs via Open-WebUI API Keys

Engineers can connect IDE extensions (**Continue.dev**, **Cline**, **Roo Code**) directly to your self-hosted LLM:

1. In Open-WebUI, click your **User Avatar (bottom-left) $\rightarrow$ Settings $\rightarrow$ Account**.
2. Scroll to **API Keys** and click **Create new secret key** (`sk-...`).
   *(Note: Admin can enable/disable user API key creation under **Admin Panel $\rightarrow$ Settings $\rightarrow$ General $\rightarrow$ Enable API Key**).*
3. Configure your VS Code `Continue` (`config.json`) to point to Open-WebUI's OpenAI-compatible proxy endpoint:
   ```json
   {
     "models": [
       {
         "title": "Self-Hosted Qwen 2.5 Coder 14B (GCP L4)",
         "provider": "openai",
         "model": "Qwen/Qwen2.5-Coder-14B-Instruct-AWQ",
         "apiBase": "http://<PUBLIC_IP>:8080/api",
         "apiKey": "sk-your-openwebui-jwt-api-key"
       }
     ]
   }
   ```

---

## 🎛️ 5. Necessary Parameters & Optimal Tuning Matrix

### 🐳 A. Container Environment Parameters (`docker run` Flags)

| 🔧 Environment Variable | 📋 Current / Recommended Value | 📝 Purpose & Impact |
| :--- | :--- | :--- |
| `OLLAMA_BASE_URL` | `http://127.0.0.1:11434` | Connects Open-WebUI to local Ollama daemon (used in `./aws/ollama` and `./gcp/ollama`). |
| `OPENAI_API_BASE_URL` | `http://127.0.0.1:8000/v1` (or `;http://127.0.0.1:8001/v1`) | Connects Open-WebUI to vLLM. **Tip:** Separate multiple URLs with a semicolon `;` to pre-register both Split-VRAM ports (`8000` and `8001`) automatically! |
| `OPENAI_API_KEY` | `none` (or `none;none` for dual URLs) | Dummy key required by Open-WebUI's OpenAI client when talking to local vLLM. |
| `WEBUI_AUTH` | `true` (Multi-user) or `false` (Single-user) | Controls whether login/RBAC authentication is enforced. |
| `WEBUI_SECRET_KEY` | `<persistent-random-hex>` | **Recommended Addition:** Signs user JWT session tokens so users aren't logged out when the container restarts. |
| `ENABLE_OAUTH_SIGNUP` | `false` (or `true` with Google OAuth) | Allows enterprise SSO login with Google Workspace accounts. |

---

### 🎚️ B. Model Generation Parameters (Per-Task Tuning Guide)

You can tune these parameters per-chat (**Chat Controls ⚙️ icon** in top-right of Open-WebUI) or globally per model (**Workspace $\rightarrow$ Models $\rightarrow$ Edit $\rightarrow$ Advanced Params**):

| 🎛️ Parameter | 💻 Code Generation & Refactoring | 📝 Technical Documentation | 🧪 Code Simulation & DeepSeek-R1 Reasoning | 💡 What the Parameter Controls |
| :--- | :---: | :---: | :---: | :--- |
| **`temperature`** | **`0.10 – 0.20`** | **`0.30 – 0.50`** | **`0.60`** *(DeepSeek-R1 official recommendation)* | Lower values enforce deterministic syntax; `0.60` prevents repetitive loops in Chain-of-Thought `<think>` blocks. |
| **`Context Length` (`num_ctx` / `max_tokens`)** | **`8192 – 16384`** | **`8192 – 16384`** | **`8192 – 16384`** | **Critical in Ollama:** Ollama defaults `num_ctx` to `2048` unless increased here! In vLLM, bounded by `--max-model-len`. |
| **`top_p`** | **`0.90`** | **`0.90`** | **`0.95`** | Nucleus sampling threshold; prunes low-probability tail tokens. |
| **`repeat_penalty` / `frequency_penalty`** | **`1.05`** | **`1.10`** | **`1.00`** *(Avoid penalizing repeated variable names in traces)* | Prevents the model from getting stuck repeating boilerplate lines. |
| **`Function Calling`** | **`Native` (or `Default`)** | **`Default`** | **`Default`** | Set to `Native` when using vLLM with `--enable-auto-tool-choice --tool-call-parser hermes`. |

> ⚠️ **Important Note for Ollama Users (`num_ctx` Default Trap):**
> By default, Ollama sets `num_ctx = 2048` tokens even if the model supports 32k tokens—which causes long code files to be silently truncated! Always go to **Admin Panel $\rightarrow$ Settings $\rightarrow$ Models $\rightarrow$ Edit Model $\rightarrow$ Advanced Params** and set **`Context Length (num_ctx)` = `8192` or `16384`**.

---

## 💾 6. Preserving Memory, Chat History & RAG Knowledge Bases

To preserve conversation memory, chat history, and domain context across daily GPU teardowns and fresh deployments, Open-WebUI provides **four built-in mechanisms**:

1. **Automatic SQLite Persistence (`webui.db` on EBS/GCP Disk Snapshots & S3/GCS):**
   - Every chat thread, system prompt, user account, and memory entry is stored in `/mnt/disks/workspace/open-webui/webui.db`.
   - Our `backup_workspace.sh` runs `sqlite3 /mnt/disks/workspace/open-webui/webui.db ".backup /tmp/webui.db"` every 15–30 minutes and uploads it to **AWS S3 (`s3://<BUCKET_NAME>/YYYY-MM-DD/chat/webui.db`)** or **GCP GCS (`gs://<BUCKET_NAME>/YYYY-MM-DD/chat/webui.db`)**.
   - **To Restore a Previous Day's `webui.db` from AWS S3 ([AWS Stack](./aws/README.md)):**
     ```bash
     sudo docker stop open-webui
     sudo aws s3 cp s3://<BUCKET_NAME>/2026-11-13/chat/webui.db /mnt/disks/workspace/open-webui/webui.db
     sudo chmod 666 /mnt/disks/workspace/open-webui/webui.db
     sudo docker start open-webui
     ```
   - **To Restore a Previous Day's `webui.db` from GCP Cloud Storage ([GCP Stack](./gcp/README.md)):**
     ```bash
     sudo docker stop open-webui
     sudo gcloud storage cp gs://<BUCKET_NAME>/2026-11-13/chat/webui.db /mnt/disks/workspace/open-webui/webui.db
     sudo chmod 666 /mnt/disks/workspace/open-webui/webui.db
     sudo docker start open-webui
     ```
2. **Built-In User Memory Feature (`Settings` $\rightarrow$ `Personalization` $\rightarrow$ `Memory`):**
   - Open-WebUI has a native **Memory** toggle where you can store persistent facts about your tech stack (e.g., *"We use Python 3.12, FastAPI, Terraform 1.5+, and GCP asia-south1"*). These memories are automatically injected into future chat sessions.
3. **JSON Chat Export & Import (UI-Level Backup):**
   - Go to **Settings $\rightarrow$ Chats $\rightarrow$ Export Chats** to download all your conversations as a portable `.json` file, and click **Import Chats** on any new instance to restore them in seconds.
4. **RAG Knowledge Bases (`Workspace` $\rightarrow$ `Knowledge`):**
   - Upload your project's architecture docs, markdown specs, or Python/Terraform files into a **Knowledge Collection**. In any chat, type **`#`** to attach that collection so the model answers with full awareness of your repository.

---

## 💡 7. Enterprise Best Practices & Suggestions

1. **Pre-Register Both vLLM Split-VRAM Endpoints in `startup.sh`:**
   In your AWS or GCP vLLM `startup.sh`, passing semicolon-separated URLs to Open-WebUI automatically registers both port `8000` and port `8001` at container launch without manual UI setup:
   ```bash
   -e OPENAI_API_BASE_URL="http://127.0.0.1:8000/v1;http://127.0.0.1:8001/v1" \
   -e OPENAI_API_KEY="none;none" \
   ```
2. **Enable Built-In Code Execution / Simulation (`Code Interpreter`):**
   In **Admin Panel $\rightarrow$ Settings $\rightarrow$ Code Execution**, enable **Code Execution** (uses browser-side Pyodide or Jupyter). When the model generates a Python algorithm or simulation script, a **"Run" ▶️ button** appears directly below the code block in the chat so you can execute and verify the output immediately inside Open-WebUI!
3. **Use `#` File Context & `@` Model Switching Inside a Single Thread:**
   You don't even need to start a new chat to switch models: type **`@`** in the chat input box to switch from `Qwen2.5-Coder` (after it writes the code) to `DeepSeek-R1` (to simulate and review the code) while keeping the exact same conversation history in context.

---

© 2026 Saurabh Sinha ([DigitalCloudNest.com](https://DigitalCloudNest.com)). All rights reserved.

