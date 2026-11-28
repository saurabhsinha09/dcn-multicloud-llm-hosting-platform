# 🧠 Comprehensive Guide to Large Language Models (LLMs): Architecture, Quantization, Serving Engines, Performance & Observability

![LLM Guide](https://img.shields.io/badge/Reference-Enterprise_LLM_Architecture-4285F4)
![Quantization](https://img.shields.io/badge/Quantization-AWQ_%7C_GGUF_%7C_GPTQ-9C27B0)
![Engines](https://img.shields.io/badge/Engines-Ollama_vs_vLLM-FF6F00)
![Observability](https://img.shields.io/badge/Observability-Prometheus_%7C_DCGM_%7C_OpenTelemetry-34A853)

> 🔗 **Multi-Cloud Navigation Hub:**
> - **Master Overview & Guides:** [🌐 Root README](./README.md) | [🖥️ Open-WebUI Administration & Usage Guide](./openwebui.md)
> - **AWS Documentation (`ap-south-1` — NVIDIA A10G 24GB):** [🟧 AWS Overview](./aws/README.md) | [🦙 AWS Ollama Guide](./aws/ollama/README.md) | [⚡ AWS vLLM Guide](./aws/vLLM/README.md)
> - **GCP Documentation (`asia-south1` — NVIDIA L4 24GB):** [🟦 GCP Overview](./gcp/README.md) | [🦙 GCP Ollama Guide](./gcp/ollama/README.md) | [⚡ GCP vLLM Guide](./gcp/vLLM/README.md)

---

## 📑 Table of Contents
1. [🧬 1. Overview & Genesis of LLMs](#-1-overview--genesis-of-llms)
2. [🗂️ 2. Types of LLMs & Model Taxonomy](#️-2-types-of-llms--model-taxonomy)
3. [🗜️ 3. Quantization of Models: Process, Formats & Benefits](#️-3-quantization-of-models-process-formats--benefits)
4. [🦙 4. What is Ollama?](#-4-what-is-ollama)
5. [⚡ 5. What is vLLM?](#-5-what-is-vllm)
6. [⚖️ 6. Detailed Comparison: Ollama vs. vLLM](#️-6-detailed-comparison-ollama-vs-vllm)
7. [🚀 7. Performance of LLM Models](#-7-performance-of-llm-models)
8. [🔭 8. Observability of Self-Hosted LLM Models](#-8-observability-of-self-hosted-llm-models)

---

## 🧬 1. Overview & Genesis of LLMs

Large Language Models (LLMs) are deep neural networks—typically comprising billions of parameters—trained on massive corpora of text, source code, and multimodal data to predict the probability distribution of the next token given preceding context:

$$P(w_t \mid w_1, w_2, \dots, w_{t-1})$$

### 📜 Evolutionary Timeline: From Statistical N-Grams to Reasoning Engines

```mermaid
flowchart LR
    A["📊 1990s–2012<br/>Statistical NLP & N-Grams<br/>(Bag-of-Words, TF-IDF)"] --> B["🔤 2013–2016<br/>Word Embeddings & RNNs<br/>(Word2Vec, LSTM, Seq2Seq)"]
    B --> C["⚡ 2017<br/>The Transformer Era<br/>('Attention Is All You Need')"]
    C --> D["🧱 2018–2020<br/>Foundation Pre-Training<br/>(BERT, GPT-1/2/3, T5)"]
    D --> E["🎯 2022–2023<br/>Instruction Tuning & RLHF<br/>(ChatGPT, Llama 1/2, Mistral)"]
    E --> F["🧠 2024–2026+<br/>Open-Weights & Reasoning<br/>(Qwen2.5, DeepSeek-R1, Llama 3.3)"]
```

| 🕰️ Era | 🔑 Architectural Breakthrough | 💡 Why It Mattered |
| :--- | :--- | :--- |
| **1. Statistical & Recurrent Era (Pre-2017)** | Recurrent Neural Networks (RNNs), LSTMs, and GRUs processed tokens sequentially ($t_1 \rightarrow t_2 \rightarrow t_n$). | Suffered from vanishing gradients on long sequences and could not be parallelized across GPUs during training. |
| **2. The Transformer Revolution (2017)** | Vaswani et al. introduced **Self-Attention** (`Attention Is All You Need`), replacing recurrence with parallel matrix multiplications. | Enabled models to attend to any token across the entire context window simultaneously and unlocked massive GPU cluster scaling. |
| **3. Scaling Laws & Foundation Models (2018–2021)** | Decoder-only autoregressive scaling (GPT-2, GPT-3 175B) demonstrated emergent few-shot reasoning capabilities. | Proved that scaling parameters, dataset tokens, and compute FLOPs predictably reduces cross-entropy loss (Chinchilla Scaling Laws). |
| **4. Alignment: SFT & RLHF / DPO (2022–2023)** | Supervised Fine-Tuning (SFT) + Reinforcement Learning from Human Feedback (RLHF) and Direct Preference Optimization (DPO). | Transformed raw text completers into helpful, safe instruction-following assistants capable of writing code and structured docs. |
| **5. Open-Weights & Test-Time Reasoning (2024–Present)** | Grouped-Query Attention (GQA), Mixture-of-Experts (MoE), 4-bit Quantization, and RL-driven Chain-of-Thought distillation (`DeepSeek-R1`, `Qwen2.5-Coder`). | Allows **7B–14B open-weights models** running on a single **24GB NVIDIA L4 GPU** to match or exceed 2023-era 70B+ frontier models in coding and simulation. |

---

## 🗂️ 2. Types of LLMs & Model Taxonomy

Modern foundation models are no longer monolithic text predictors; they are specialized by **modality, architecture, and training objective**:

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

| 🏷️ Model Category | 🧠 Core Mechanism & Capabilities | 🏆 Representative Open Models | 🎯 Enterprise Use Case in Your Stack |
| :--- | :--- | :--- | :--- |
| **1. General Instruct LLMs** | Autoregressive decoder-only transformers fine-tuned for dialogue, summarization, and structured extraction. | `Qwen2.5-7B/14B-Instruct`, `Llama-3.1-8B-Instruct`, `Gemma-2-9B-It` | Writing project documentation, RFCs, API specs, and general knowledge assistance. |
| **2. Code-Specialized LLMs** | Trained on trillions of source code tokens across 80+ languages with **Fill-in-the-Middle (FIM)** and repository-level context objectives. | `Qwen2.5-Coder-7B/14B/32B`, `Codestral-22B`, `DeepSeek-Coder-V2` | Automated code generation, unit test creation, legacy code refactoring, and SQL generation. |
| **3. Reasoning / CoT Models** | Trained via Reinforcement Learning (RL) to emit an internal `<think>...</think>` reasoning trace before producing the final answer. | `DeepSeek-R1-Distill-Qwen-14B`, `DeepSeek-R1-Distill-Qwen-7B`, `QwQ-32B` | **Dry-run code simulation**, step-by-step execution tracing, concurrency bug detection, and complex math/logic validation. |
| **4. Vision-Language Models (VLMs)** | Pairs a Vision Transformer (ViT) encoder with a language decoder via a projection adapter to process images + text jointly. | `Llama-3.2-11B-Vision`, `Qwen2.5-VL-7B-Instruct` | Converting whiteboard architecture diagrams, UI wireframes, and error screenshots into working code or Markdown docs. |
| **5. Dense vs. Mixture-of-Experts (MoE)** | **Dense:** Every token activates 100% of weights.<br>**MoE:** A router network activates only top-$k$ experts per token (e.g., 3B active out of 30B total). | *Dense:* `Qwen2.5-14B`<br>*MoE:* `Mixtral-8x7B`, `Qwen1.5-MoE-A2.7B` | **Dense (7B–14B AWQ)** is preferred on a single 24GB L4 GPU because MoE requires holding all expert weights in VRAM even if few are active per token. |
| **6. Embedding & Reranker Models** | Bi-encoder or cross-encoder networks that map text/code chunks into dense vector spaces ($\mathbb{R}^d$). | `BAAI/bge-m3`, `nomic-embed-text` | Powering local **RAG (Retrieval-Augmented Generation)** inside Open-WebUI over your internal codebases and PDF docs. |

---

## 🗜️ 3. Quantization of Models: Process, Formats & Benefits

### 📐 Why Quantization is Mandatory for Cost-Effective GPU Hosting

An LLM's raw parameter weights are typically trained in 16-bit floating point (`FP16` or `BF16`, requiring **2 bytes per parameter**). Including ~20% overhead for activations and CUDA context, the VRAM needed just to load model weights is:

$$\text{VRAM}_{\text{weights}} \approx \text{Parameters} \times \frac{\text{Bits per Weight}}{8} \times 1.2$$

For a **14.7 Billion parameter model (`Qwen2.5-Coder-14B`)**:
- **In Native 16-bit (`BF16`):** $14.7 \times 2\text{ GB} \approx \mathbf{29.4\text{ GB}}$ $\rightarrow$ ❌ **Crashes with CUDA OOM on a 24GB NVIDIA L4 GPU!**
- **In 4-bit Quantization (`AWQ` / `GGUF Q4_K_M`):** $14.7 \times 0.5\text{ GB} \times 1.25 \approx \mathbf{9.2\text{ GB}}$ $\rightarrow$ ✅ **Fits easily in 24GB L4 VRAM with ~12.8 GB left over for a 16k–32k KV cache!**

---

### ⚙️ How the Quantization Process Works

Post-Training Quantization (PTQ) maps continuous high-precision weights ($W_{\text{FP16}}$) into discrete low-bit integer buckets ($W_{\text{INT4}} \in [-8, 7]$) using a scale factor ($S$) and zero-point ($Z$):

$$W_{\text{INT4}} = \text{round}\left(\frac{W_{\text{FP16}}}{S}\right) + Z \quad \Longleftrightarrow \quad \hat{W}_{\text{FP16}} = (W_{\text{INT4}} - Z) \cdot S$$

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

### 📊 Comparison of Quantization Formats

| 🗜️ Format | 🔧 Primary Engine | 🧠 Algorithmic Approach | ⚡ GPU Speed | 🎯 Best Use Case |
| :--- | :--- | :--- | :---: | :--- |
| **`AWQ` (Activation-Aware Weight Quantization)** | **vLLM**, TensorRT-LLM | Observes that ~1% of weights handle the largest activation magnitudes; scales those channels prior to 4-bit quantization to prevent precision loss. | 🚀 **Fastest** (Fused Marlin / AWQ CUDA kernels) | **Recommended for vLLM ([AWS](./aws/vLLM/README.md) & [GCP](./gcp/vLLM/README.md))** on NVIDIA A10G & L4 GPUs. |
| **`GGUF` (`Q4_K_M`, `Q5_K_M`, `Q8_0`)** | **Ollama**, `llama.cpp` | Uses "K-quants" (super-blocks where important attention/FFN tensors get 5–6 bits while standard layers get 4 bits). Supports CPU+GPU split offloading. | ⚡ Fast | **Recommended for Ollama ([AWS](./aws/ollama/README.md) & [GCP](./gcp/ollama/README.md))**. Single-file portable distribution. |
| **`GPTQ`** | vLLM, ExLlama | Uses second-order Hessian matrix information (Optimal Brain Quantization) to iteratively adjust remaining weights as each column is quantized. | 🚀 Very Fast | Older alternative to AWQ; occasionally slightly more prone to overfitting calibration data. |
| **`FP8` (`E4M3`)** | vLLM, TensorRT-LLM | Hardware-native 8-bit floating point supported on Ada Lovelace (L4) and Hopper (H100) Tensor Cores. | 🚀 Extreme | Ideal for 7B–8B models on L4 when maximum precision is needed, though 14B FP8 (~16 GB) leaves less room for long KV caches. |

### 🎁 Key Benefits of 4-Bit Quantization (`AWQ` & `GGUF Q4_K_M`)
1. **3.2x Memory Reduction:** Shrinks 14B models from ~29.4 GB to ~9.2 GB, enabling a single \$0.30/hr Spot L4 GPU to do the work of a \$3.50/hr A100-80GB GPU.
2. **2x–3x Faster Token Generation (Decode Speedup):** Autoregressive token generation is **memory-bandwidth bound** (limited by how fast weights move from GDDR6 VRAM to GPU compute cores). Fetching 4-bit weights transfers 4x fewer bytes over the L4's 300 GB/s memory bus, doubling tokens/second!
3. **Negligible Accuracy Drop (<1% Perplexity Delta):** On coding benchmarks (HumanEval, MBPP), `Qwen2.5-Coder-14B-Instruct-AWQ` retains >98.5% of the native BF16 score—and significantly outperforms an unquantized 7B BF16 model while using less VRAM.

---

## 🦙 4. What is Ollama?

**Ollama** is a lightweight, self-contained local LLM runner and model package manager written in Go around the C/C++ **`llama.cpp` (GGML)** inference engine. Think of Ollama as **"Docker for LLMs."**

```mermaid
flowchart LR
    CLI["⌨️ ollama pull / run"] --> Daemon["🦙 Ollama Go Server<br/>(127.0.0.1:11434)"]
    WebUI["🌐 Open-WebUI (:8080)"] -->|"REST API /api/chat"| Daemon
    Daemon --> Runner["⚙️ llama.cpp C++ Subprocess<br/>(CUDA GGML Backend)"]
    Runner --> Store["💾 /mnt/disks/workspace/ollama<br/>├── manifests/<br/>└── blobs/ (GGUF + Modelfile)"]
```

### 🔑 Core Architectural Features of Ollama
1. **OCI-Style Registry & Layered Storage (`Modelfile`):** Models are distributed as content-addressed SHA256 blobs (weights, system prompt templates, stop tokens, and default parameters like `temperature` and `num_ctx`).
2. **Zero-Config Hardware Detection:** Automatically detects the NVIDIA L4 GPU via `nvidia-smi` / CUDA libraries and offloads transformer layers to VRAM (or falls back gracefully to system RAM if a model slightly exceeds 24 GB).
3. **Automatic On-Demand Swapping (`OLLAMA_KEEP_ALIVE`):** You can `ollama pull` ten different models to your 150 GB disk; Ollama only loads a model into GPU VRAM when an API request arrives for it, keeps it warm for 5 minutes (default), and automatically unloads it when another model is requested.

---

## ⚡ 5. What is vLLM?

**vLLM (Virtual Large Language Model)** is a high-throughput, memory-efficient, open-source production inference and serving engine developed at UC Berkeley, purpose-built for GPU clusters and enterprise OpenAI-compatible APIs.

### 🧠 The Core Innovation: PagedAttention & Continuous Batching

In traditional LLM engines, the **Key-Value (KV) Cache**—which stores attention tensors for all previous tokens in a conversation—must be allocated in **contiguous chunks of GPU VRAM** up to the maximum possible sequence length (`max_model_len`). This wastes **60%–80% of GPU memory** due to internal and external fragmentation.

**vLLM solves this using `PagedAttention`**, inspired by operating system virtual memory and paging:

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

### 🔑 Core Architectural Features of vLLM
1. **PagedAttention:** Partitions the KV cache into fixed-size physical memory blocks (e.g., 16 tokens per block) allocated dynamically on demand. Eliminates memory fragmentation and increases maximum concurrent requests by **2x–4x**.
2. **Continuous (Iteration-Level) Batching:** Instead of waiting for an entire batch of requests to finish generating before starting a new request, vLLM inserts new incoming requests into the GPU execution batch at the **single-token iteration level** and immediately frees finished sequences.
3. **Automatic Prefix Caching (APC):** Shared system prompts, repository context, or multi-turn chat histories are hashed per block and reused across requests without recomputing the prefill phase.
4. **Dynamic Multi-LoRA Serving (`Punica` Kernels):** Keeps a single quantized base model (`Qwen2.5-7B-AWQ`) fixed in VRAM while dynamically applying different LoRA adapter weights per request inside the same GPU batch (`Option 3` in our `switch-vllm.sh`).
5. **Drop-In OpenAI API Compatibility:** Natively serves `/v1/chat/completions`, `/v1/completions`, `/v1/models`, and structured tool/function calling (`--enable-auto-tool-choice --tool-call-parser hermes`).

---

## ⚖️ 6. Detailed Comparison: Ollama vs. vLLM

```mermaid
flowchart TD
    Start["🤔 Which Serving Engine Should I Choose?"] --> Q1{"Are multiple users/agents<br/>querying concurrently OR do you<br/>need Dynamic LoRAs / Split-VRAM?"}
    Q1 -->|"Yes"| UseVLLM["⚡ Choose vLLM Stack (./aws/vLLM or ./gcp/vLLM)<br/>• 2x–5x Higher Concurrent Throughput<br/>• PagedAttention + Continuous Batching<br/>• Dual Split-VRAM (:8000 & :8001) + Hot LoRAs"]
    Q1 -->|"No"| Q2{"Do you want one-command CLI<br/>model pulls & automatic<br/>GGUF on-demand loading?"}
    Q2 -->|"Yes"| UseOllama["🦙 Choose Ollama Stack (./aws/ollama or ./gcp/ollama)<br/>• Simplest Setup & Model Management<br/>• Automatic LRU Model Swapping<br/>• CPU+GPU Hybrid Offload Fallback"]
    Q2 -->|"No"| UseVLLM
```

| 📊 Evaluation Dimension | 🦙 Ollama ([AWS](./aws/ollama/README.md) & [GCP](./gcp/ollama/README.md)) | ⚡ vLLM ([AWS](./aws/vLLM/README.md) & [GCP](./gcp/vLLM/README.md)) |
| :--- | :--- | :--- |
| **Core Runtime Engine** | Go wrapper around `llama.cpp` (C/C++) | Python / PyTorch + Custom CUDA / Triton / FlashAttention Kernels |
| **Primary Model Format** | **GGUF** (`Q4_K_M`, `Q5_K_M`, `Q8_0`) | **Hugging Face Safetensors** (`AWQ`, `GPTQ`, `FP8`, `BF16`) |
| **KV Cache Memory Management** | Static ring/contiguous buffer per slot | **PagedAttention** (Non-contiguous virtual memory blocks) |
| **Batching Strategy** | Basic slot-based parallel decoding (`OLLAMA_NUM_PARALLEL`) | **Continuous Iteration-Level Batching** + Chunked Prefill |
| **Single-User Speed (14B 4-bit)** | • **GCP L4:** ~35–45 tok/s<br>• **AWS A10G:** ~50–62 tok/s | • **GCP L4:** ~42–55 tok/s<br>• **AWS A10G:** ~55–68 tok/s (via Marlin kernels) |
| **Multi-User / Agent Throughput (8+ Streams)** | Degrades rapidly as parallel slots contend for VRAM | **3x–6x higher total tokens/sec** with stable latency |
| **VRAM Allocation Behavior** | **Dynamic:** Allocates only what the loaded model + context needs; frees after idle timeout | **Pre-Allocated Pool:** Reserves `--gpu-memory-utilization` (e.g., `0.85` or `0.43`) upfront at startup for KV cache blocks |
| **Multi-Model Handling** | • **Single-Node:** Auto-loads/unloads models from disk (`~5–10s`)<br>• **AWS Multi-Node ([aws/ollama/multi-instances](./aws/ollama/README.md)):** 2x `g5.xlarge` behind ALB (`Coder 14B` + `Reasoner 14B`) | **3 Explicit Modes (`switch-vllm.sh`):**<br>1. Sequential 14B Swap<br>2. Concurrent Split-VRAM (`7B+7B` Symmetric or AWS `14B+7B` Asymmetric)<br>3. Dynamic Multi-LoRA |
| **Runtime LoRA Hot-Loading** | Requires building a static `Modelfile` per adapter | **Native HTTP API (`/v1/load_lora_adapter`)** with zero downtime |
| **CPU Offloading (Model > 24GB)** | ✅ **Supported** (spills overflowing layers to system RAM, albeit slower) | ❌ **Strict GPU Execution** (or limited CPU swap space; throws OOM if weights exceed VRAM) |
| **Observability & Metrics** | Basic logs + `/api/ps` | **Rich Prometheus `/metrics`** (TTFT, TPOT, KV cache %, queue depth) |

---

## 🚀 7. Performance of LLM Models

Understanding LLM inference performance on an **NVIDIA L4 (24GB GDDR6, 300 GB/s bandwidth, 121 TFLOPS FP16)** requires separating inference into its two distinct hardware phases:

### ⚙️ Phase 1: Prefill (Compute-Bound) vs. Phase 2: Decode (Memory-Bandwidth-Bound)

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

### 📏 Key LLM Performance Metrics (AWS NVIDIA A10G vs. GCP NVIDIA L4)

| 📈 Metric | 🧮 Definition & Formula | 🟧 Target on AWS A10G (`g5.xlarge` / `g5.2xlarge` — 600 GB/s) | 🟦 Target on GCP L4 (`g2-standard-8` — 300 GB/s) |
| :--- | :--- | :--- | :--- |
| **1. TTFT (Time To First Token)** | Latency from sending the prompt to receiving the very first generated token (measures **Prefill** speed). | **< 0.35s** (short prompt)<br>**1.0s – 2.0s** (8k token code file) | **< 0.4s** (short prompt)<br>**1.2s – 2.5s** (8k token code file) |
| **2. TPOT (Time Per Output Token) / ITL** | Average latency to generate each subsequent output token during the **Decode** phase. | **9 ms – 11 ms** (7B AWQ)<br>**15 ms – 18 ms** (14B AWQ) | **12 ms – 18 ms** (7B AWQ)<br>**20 ms – 26 ms** (14B AWQ) |
| **3. Generation Speed (Tokens/sec)** | $\text{TPS} = \frac{1000}{\text{TPOT (ms)}}$. Upper-bounded for batch size 1 by $\frac{\text{Memory Bandwidth}}{\text{Model Weight Size (GB)}}$. | **~95–115 tok/s** (7B 4-bit)<br>**~55–68 tok/s** (14B 4-bit) | **~60–80 tok/s** (7B 4-bit)<br>**~38–50 tok/s** (14B 4-bit) |
| **4. End-to-End Request Latency** | $\text{Latency} = \text{TTFT} + (\text{TPOT} \times N_{\text{output\_tokens}})$ | **~7.5–9.5 seconds** for a 500-token code solution on 14B AWQ | **~10–13 seconds** for a 500-token code solution on 14B AWQ |
| **5. KV Cache Memory per Token** | $\text{Bytes/Token} = 2 \times n_{\text{layers}} \times n_{\text{kv\_heads}} \times d_{\text{head}} \times \text{precision\_bytes}$ | ~192 KB/token on `Qwen2.5-14B` (8k tokens $\approx 1.5\text{ GB}$ KV cache) | ~192 KB/token on `Qwen2.5-14B` (8k tokens $\approx 1.5\text{ GB}$ KV cache) |

---

## 🔭 8. Observability of Self-Hosted LLM Models

To operate self-hosted LLMs reliably in an enterprise environment, observability should be structured across **four telemetry layers**:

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

### 🛠️ Practical Observability Commands Available Right Now on Your VM

1. **Real-Time GPU & VRAM Inspection (`switch-vllm.sh status` or `nvidia-smi`):**
   ```bash
   # Watch live GPU compute utilization, VRAM consumption, temperature, and active PIDs every 1 second
   watch -n 1 nvidia-smi

   # Concise status check via your helper script
   sudo /usr/local/bin/switch-vllm.sh status
   ```

2. **Native vLLM Prometheus Metrics Endpoint (`:8000/metrics`):**
   vLLM exposes a built-in Prometheus endpoint out of the box with zero extra configuration:
   ```bash
   curl -s http://127.0.0.1:8000/metrics | grep -E "vllm:(gpu_cache_usage_perc|num_requests_running|time_to_first_token|prompt_tokens_total|generation_tokens_total)"
   ```
   *Key Metrics to Alert On:*
   - `vllm:gpu_cache_usage_perc > 0.90`: Indicates your KV cache blocks are nearly full (reduce `--max-model-len` or concurrent requests).
   - `vllm:num_requests_waiting > 0`: Indicates requests are queuing waiting for free KV cache blocks.

3. **Ollama Active Model & VRAM Residency Check:**
   ```bash
   # Shows currently loaded models, exact % of GPU vs CPU offload, and time until auto-eviction
   ollama ps
   ```

4. **Backup & Auto-Shutdown Observability:**
   ```bash
   # Check last & next execution of your S3/GCS workspace backup service
   systemctl status llm-backup.service
   systemctl list-timers --all | grep llm-backup

   # Check remaining time before the safety auto-shutdown triggers:
   sudo shutdown --show                    # GCP (Ubuntu 24.04 / Debian)
   cat /run/systemd/shutdown/scheduled     # AWS (Ubuntu 22.04 DLAMI)

   # Cancel auto-shutdown if extending your session:
   sudo shutdown -c
   ```

---

## 💡 Summary Recommendations for Your Use Case

1. **For Daily 3-Hour Deep Coding & Architecture Sessions:**
   Use **vLLM Option 1 (`Qwen/Qwen2.5-Coder-14B-Instruct-AWQ`)** on port `8000`. It delivers near-frontier coding quality at ~45–68 tokens/sec with full tool-calling support in Open-WebUI.
2. **For Side-by-Side Code Generation + Simulation Verification:**
   Use **vLLM Option 2 (`switch-vllm.sh option2`)** to run **`Qwen2.5-Coder-7B-AWQ` (`:8000`)** and **`DeepSeek-R1-Distill-Qwen-7B-AWQ` (`:8001`)** simultaneously on the same 24GB GPU, and use Open-WebUI's `+` multi-model view to generate code with Qwen and dry-run/verify edge cases with DeepSeek-R1 in a single prompt.
3. **For Optional Full Grafana Dashboards:**
   If you want visual charts alongside Open-WebUI, you can launch a lightweight `prom/prometheus` + `grafana/grafana` container pair pointed at `http://127.0.0.1:8000/metrics` and import the official **vLLM Grafana Dashboard** (stored on `/mnt/disks/workspace` so your historical performance graphs persist across daily snapshots).

---

© 2026 Saurabh Sinha ([DigitalCloudNest.com](https://DigitalCloudNest.com)). All rights reserved.

