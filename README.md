# Self-Hosted Qwen4 Inference + Pi CLI (Local or AWS Cloud)

Run **Qwen4 (`unsloth/Qwen4-35B-A3B-GGUF:UD-IQ4_XS`)** with **`llama.cpp` (`llama-server`)** and the **[Pi coding agent](https://pi.dev)** (`pi`) — either **directly on your own GPU machine** or on an **on-demand AWS EC2 GPU instance** provisioned with OpenTofu.

Both setups expose the exact same local OpenAI-compatible endpoint at **`http://127.0.0.1:6969/v1`** (plus `llama-server`'s built-in web UI at `http://127.0.0.1:6969`), so your local `pi` configuration works identically with either.

For architecture diagrams, GPU instance comparisons, and cost estimates, see [`docs/setup.md`](./docs/setup.md).

---

## Repository Structure

```text
.
├── docs/
│   └── setup.md                          # Architecture, pricing, and design notes
└── infra/
    ├── docker/
    │   ├── docker-compose.yml            # Local/standalone llama-server (CUDA) + optional open-webui profile
    │   ├── llama-server/Dockerfile       # Optional custom CUDA build from ggml-org/llama.cpp source
    │   └── pi-client/Dockerfile          # Optional containerized Pi CLI + pi-llama-cpp
    ├── tofu/                             # OpenTofu AWS IaC (EC2 g6.2xlarge, persistent EBS, SSM IAM, 0-inbound SG)
    │   ├── main.tf
    │   ├── variables.tf
    │   ├── outputs.tf
    │   ├── versions.tf
    │   ├── user_data.sh.tftpl            # First-boot bootstrap: /data EBS mount, Docker Compose, idle watchdog
    │   └── terraform.tfvars.example
    └── scripts/
        └── qwen-ctl.sh                   # AWS lifecycle helper: up, start, stop, status, tunnel, shell, logs
```

---

## Local Setup (Own Machine)

Best if you already have a dedicated machine with a **24 GB+ VRAM NVIDIA GPU** and **32–64 GB RAM** (the ~20B Engram lookup table is offloaded to host RAM while the MoE backbone + 128K `q8_0` KV cache run on GPU).

### Prerequisites
- Linux (or WSL2) with [Docker](https://docs.docker.com/engine/install/) + Docker Compose plugin + [NVIDIA Container Toolkit](https://docs.nvidia.com/datacenter/cloud-native/container-toolkit/latest/install-guide.html)
- ~40 GB free disk space for the cached GGUF model weights

### Start `llama-server` Locally (Docker)
```bash
mkdir -p ./data/models ./data/hf-cache ./data/open-webui

cd infra/docker
DATA_DIR="$(pwd)/../../data" docker compose up -d
```

Watch the first-run model download (~32 GB) and verify health:
```bash
docker compose logs -f llama-server

# Once loaded (in another terminal):
curl -s http://127.0.0.1:6969/health
curl -s http://127.0.0.1:6969/v1/models
```

Optional local commands:
```bash
# Start with optional Open WebUI (http://127.0.0.1:3000):
DATA_DIR="$(pwd)/../../data" docker compose --profile webui up -d

# Stop local stack:
docker compose down

# Build custom llama-server CUDA image from latest ggml-org/llama.cpp source:
docker build -t qwen4-llama-server:cuda infra/docker/llama-server
# Optional build args: --build-arg LLAMA_CPP_REF=master --build-arg CUDA_ARCHITECTURES="86;89;90"
```

> **Apple Silicon (64 GB+ unified memory) note:** Instead of the CUDA container, install `llama.cpp` natively (`brew install llama.cpp`) and run `llama-server` with the same flags from [`infra/docker/docker-compose.yml`](./infra/docker/docker-compose.yml) on `--host 127.0.0.1 --port 6969` (omitting `-ot per_layer_token_embd=CPU` since unified memory is shared).

Once `http://127.0.0.1:6969/health` returns `{"status":"ok"}`, jump to **[Configure & Run Pi CLI](#configure--run-pi-cli-local--cloud)**.

---

## Cloud Setup (On-Demand AWS EC2 GPU)

Use this if you don't have a 24 GB GPU locally. Provisions a `g6.2xlarge` (1× NVIDIA L4 24 GB VRAM, 32 GiB RAM) with a persistent 100 GiB `/data` EBS volume, **zero open inbound ports** (accessed over an encrypted AWS SSM port-forward tunnel), and a 45-minute idle auto-shutdown watchdog.

### Prerequisites
1. **AWS EC2 GPU Quota:** Verify/request at least **8 vCPUs** for *Running On-Demand G and VT instances* (`L-DB2E81BA`) in your target region:
   ```bash
   aws service-quotas get-service-quota \
     --region eu-central-1 \
     --service-code ec2 \
     --quota-code L-DB2E81BA
   ```
2. **Local CLI tools:**
   - [OpenTofu](https://opentofu.org/) (`tofu >= 1.6`)
   - [AWS CLI v2](https://docs.aws.amazon.com/cli/latest/userguide/getting-started-install.html) + [Session Manager Plugin](https://docs.aws.amazon.com/systems-manager/latest/userguide/session-manager-working-with-install-plugin.html)

### 1. Provision with OpenTofu
```bash
cd infra/tofu
cp terraform.tfvars.example terraform.tfvars
# Edit terraform.tfvars (aws_region, aws_profile, instance_type, etc.)

tofu init
tofu plan
tofu apply
```

Useful OpenTofu commands:
```bash
tofu -chdir=infra/tofu output       # Show instance_id, data_volume_id, tunnel/start/stop commands
tofu -chdir=infra/tofu destroy      # Tear down all AWS resources (including the /data EBS volume)
```

> **First boot:** `user_data` formats and mounts the 100 GiB `/data` EBS volume, starts `qwen4-llama-server` via Docker Compose, enables the 45-minute idle auto-shutdown watchdog, and downloads ~32 GB of GGUF weights (~3–5 min). Subsequent starts load from `/data/models` in ~20–40 seconds.

### 2. Start & Open the SSM Tunnel
```bash
# Terminal 1: start EC2 (if stopped), wait for SSM, forward 127.0.0.1:6969 -> EC2:8080
./infra/scripts/qwen-ctl.sh up

# Terminal 2: verify health & model
curl -s http://127.0.0.1:6969/health
curl -s http://127.0.0.1:6969/v1/models
```

All `qwen-ctl.sh` lifecycle commands:
```bash
./infra/scripts/qwen-ctl.sh up      # Start instance + open SSM port-forward tunnel
./infra/scripts/qwen-ctl.sh start   # Start instance only
./infra/scripts/qwen-ctl.sh tunnel  # Open SSM port-forward tunnel (127.0.0.1:6969 -> EC2:8080)
./infra/scripts/qwen-ctl.sh status  # Show EC2 state and local tunnel health
./infra/scripts/qwen-ctl.sh logs    # Tail qwen4-llama-server Docker logs via SSM
./infra/scripts/qwen-ctl.sh shell   # Open interactive SSM shell on EC2
./infra/scripts/qwen-ctl.sh stop    # Stop EC2 ($0/hr compute; EBS persists)
```

---

## Configure & Run Pi CLI (Local & Cloud)

Both the Local Setup and Cloud Setup expose `http://127.0.0.1:6969/v1`, so this step is identical for either.

### 1. Install Pi CLI
```bash
curl -fsSL https://pi.dev/install.sh | sh
pi install npm:pi-llama-cpp
```

### 2. Set `qwen4-35b` as the Default Model
Configure `~/.pi/agent/models.json` and `~/.pi/agent/settings.json` once so `pi` points at port `6969` and uses a Qwen4-supported thinking level (`low`, `high`, or `xhigh` — Qwen4's chat template rejects `medium`):

```bash
mkdir -p ~/.pi/agent

cat > ~/.pi/agent/models.json <<'EOF'
{
  "providers": {
    "llama-cpp": {
      "baseUrl": "http://127.0.0.1:6969/v1",
      "api": "openai-completions",
      "apiKey": "none",
      "models": [
        {
          "id": "qwen4-35b",
          "name": "Qwen4 35B-A3B",
          "reasoning": true,
          "contextWindow": 131072,
          "maxTokens": 16384
        }
      ]
    }
  }
}
EOF

cat > ~/.pi/agent/settings.json <<'EOF'
{
  "defaultProvider": "llama-cpp",
  "defaultModel": "qwen4-35b",
  "defaultThinkingLevel": "high",
  "packages": [
    "npm:pi-llama-cpp"
  ],
  "llamaSettings": {
    "servers": [
      {
        "url": "http://127.0.0.1:6969",
        "name": "Local Qwen4"
      }
    ],
    "serverTimeout": 5000
  }
}
EOF
```

### 3. Run Pi in Any Local Project
```bash
cd ~/src/your-project

# Normal interactive coding mode:
pi

# Strict read-only mode (great for code reviews/audits — disables write, edit, bash):
pi --tools read,grep,find,ls

# Or open llama-server's built-in browser chat UI at:
#   http://127.0.0.1:6969
```

*(Optional) Run Pi inside a container instead of installing it on your host:*
```bash
docker build -t qwen4-pi-client infra/docker/pi-client

docker run --rm -it --network host \
  -v "$(pwd):/workspace" \
  -v "$HOME/.pi:/root/.pi" \
  -e LLAMA_SERVER_URL=http://127.0.0.1:6969 \
  qwen4-pi-client
```
