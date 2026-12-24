# Local-First Qwen4 Inference on AWS + Pi CLI

On-demand AWS EC2 GPU inference for **Qwen4 (`unsloth/Qwen4-35B-A3B-GGUF:UD-IQ4_XS`)** via **`llama.cpp` (`llama-server`)** in Docker, provisioned with **OpenTofu**, accessed over a zero-open-port **AWS SSM tunnel** on `http://127.0.0.1:6969`, and driven locally by the **[Pi coding agent](https://pi.dev)** (`pi`) or any OpenAI-compatible client.

For architecture diagrams, GPU instance comparisons, and cost estimates, see [`docs/setup.md`](./docs/setup.md).

---

## Repository Structure

```text
.
├── docs/
│   └── setup.md                          # Architecture, pricing, and design notes
└── infra/
    ├── tofu/                             # OpenTofu AWS IaC (EC2 g6.2xlarge, persistent EBS, SSM IAM, 0-inbound SG)
    │   ├── main.tf
    │   ├── variables.tf
    │   ├── outputs.tf
    │   ├── versions.tf
    │   ├── user_data.sh.tftpl            # First-boot bootstrap: /data EBS mount, Docker Compose, idle watchdog
    │   └── terraform.tfvars.example
    ├── docker/
    │   ├── docker-compose.yml            # Standalone llama-server (CUDA) + optional open-webui profile
    │   ├── llama-server/Dockerfile       # Optional custom CUDA build from ggml-org/llama.cpp source
    │   └── pi-client/Dockerfile          # Optional containerized Pi CLI + pi-llama-cpp
    └── scripts/
        └── qwen-ctl.sh                   # Lifecycle helper: up, start, stop, status, tunnel, shell, logs
```

---

## Prerequisites

1. **AWS EC2 GPU Quota:** Request/verify at least **8 vCPUs** for *Running On-Demand G and VT instances* (`L-DB2E81BA`) in your target region:
   ```bash
   aws service-quotas get-service-quota \
     --region eu-central-1 \
     --service-code ec2 \
     --quota-code L-DB2E81BA
   ```
2. **Local CLI tools:**
   - [OpenTofu](https://opentofu.org/) (`tofu >= 1.6`)
   - [AWS CLI v2](https://docs.aws.amazon.com/cli/latest/userguide/getting-started-install.html) + [Session Manager Plugin](https://docs.aws.amazon.com/systems-manager/latest/userguide/session-manager-working-with-install-plugin.html)
   - [Pi CLI](https://pi.dev):
     ```bash
     curl -fsSL https://pi.dev/install.sh | sh
     pi install npm:pi-llama-cpp
     ```

---

## 1. Provision AWS Infrastructure (OpenTofu)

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

---

## 2. Configure Pi CLI (`qwen4-35b` as Default)

Configure `~/.pi/agent/models.json` and `~/.pi/agent/settings.json` once so `pi` connects to the tunnel on port `6969` and uses a Qwen4-supported thinking level (`low`, `high`, or `xhigh` — Qwen4's chat template rejects `medium`):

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
          "name": "Qwen4 35B-A3B (AWS L4)",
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
        "name": "AWS L4 Qwen4"
      }
    ],
    "serverTimeout": 5000
  }
}
EOF
```

---

## 3. Daily Usage (`qwen-ctl.sh` + Pi)

```bash
# Terminal 1: start EC2 (if stopped), wait for SSM, forward 127.0.0.1:6969 -> EC2:8080
./infra/scripts/qwen-ctl.sh up

# Terminal 2: verify health & model
curl -s http://127.0.0.1:6969/health
curl -s http://127.0.0.1:6969/v1/models

# Run Pi inside any local project directory
cd ~/src/your-project
pi

# Or open the built-in browser chat UI at:
#   http://127.0.0.1:6969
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

## 4. Docker Commands (Standalone / Custom Builds)

### Run `llama-server` on Any Local Linux GPU Host (NVIDIA Container Toolkit)
```bash
cd infra/docker
DATA_DIR=/data docker compose up -d

# With optional Open WebUI (127.0.0.1:3000):
DATA_DIR=/data docker compose --profile webui up -d

# Logs / stop:
docker compose logs -f llama-server
docker compose down
```

### Build Custom `llama-server` CUDA Image From Source
Use if you need a newer `ggml-org/llama.cpp` commit than `ghcr.io/ggml-org/llama.cpp:server-cuda`:
```bash
docker build -t qwen4-llama-server:cuda infra/docker/llama-server
# Optional build args:
#   --build-arg LLAMA_CPP_REF=master
#   --build-arg CUDA_ARCHITECTURES="86;89;90"
```

### Build & Run Containerized Pi Client (Optional)
```bash
docker build -t qwen4-pi-client infra/docker/pi-client

docker run --rm -it --network host \
  -v "$(pwd):/workspace" \
  -v "$HOME/.pi:/root/.pi" \
  -e LLAMA_SERVER_URL=http://127.0.0.1:6969 \
  qwen4-pi-client
```
