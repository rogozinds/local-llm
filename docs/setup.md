# Cloud-Hosted Qwen4 + Pi Coding Agent on AWS

This document evaluates the feasibility and cost of running **Unsloth's quantized Qwen4 (`Qwen4-35B-A3B`)** on an on-demand AWS EC2 GPU machine, defines the day-to-day CLI interface, and specifies the **OpenTofu + Docker** architecture implemented under [`../infra/`](../infra/).

---

## 1. Feasibility & Why the Stack Works

Running Qwen4 at high coding quality on a 16 GB RAM laptop without a 24 GB GPU forces 2-bit quantization and aggressive SSD streaming, which hurts code/tool-calling accuracy and latency. Renting a single mid-tier GPU instance on AWS (and stopping it when idle) solves this cleanly.

### How the 6 Open-Source Components Fit Together

| Component | Role in This Architecture |
| :--- | :--- |
| **Alibaba Qwen4 (`Qwen4-35B-A3B`)** | Flagship hybrid architecture (~57B total params): **35B MoE backbone** (~3.8B active/token), **~20.5B Per-Layer N-gram (PLE / Engram) lookup table**, **~2B Multi-Token Prediction (MTP)** draft head, and hybrid Gated DeltaNet + Sparse Attention (compact KV cache, up to 1M native context). |
| **Mixture of Experts (Switch / MoE)** | Only ~3.8B parameters activate per token, giving fast generation speeds even on a single 24 GB GPU. |
| **DeepSeek Engram Pattern (PLE)** | The ~20.5B n-gram table is a static lookup table rather than dense GPU compute, so it can be offloaded to host RAM / memory-mapped storage without tanking throughput. |
| **Unsloth Dynamic GGUF (`unsloth/Qwen4-35B-A3B-GGUF`)** | Mixed-precision quantization (`UD-IQ4_XS` ~32 GB, `UD-Q4_K_XL` ~36.2 GB) that preserves coding and tool-calling quality while fitting in 24 GB VRAM when the Engram table is offloaded. |
| **`llama.cpp` (`llama-server`)** | Runs in a CUDA Docker container on AWS, exposing an OpenAI-compatible API (`/v1/chat/completions`, `/v1/models`) with `--load-mode mmap`, `--lazy-mode on`, `-ot per_layer_token_embd=CPU`, `--spec-type draft-mtp`, and `--jinja` tool-calling support. |
| **Pi (`pi.dev`) + `pi-llama-cpp`** | Minimal terminal coding agent harness (`read`, `write`, `edit`, `bash`) running **locally on your laptop**, talking to the remote `llama-server` over an encrypted tunnel. |

**Feasibility verdict:** **Highly feasible.** A single `g6.2xlarge` (1× NVIDIA L4 24 GB VRAM, 32 GiB RAM) runs `UD-IQ4_XS` comfortably with a 64K–128K coding context window and ~80+ tok/s generation speed with MTP draft decoding enabled.

---

## 2. Estimated AWS Pricing

All prices below are approximate Linux rates in `us-east-1` (`eu-central-1` is typically ~10–15% higher).

### EC2 Instance Comparison

| Instance | GPU (VRAM / Bandwidth) | vCPU / RAM | Local NVMe *(ephemeral)* | On-Demand | Spot *(typical)* | Recommendation |
| :--- | :--- | :---: | :---: | :---: | :---: | :--- |
| **`g6.2xlarge`** | 1× NVIDIA L4 (24 GB / 300 GB/s) | 8 / **32 GiB** | 450 GB | **~$0.98/hr** | ~$0.40–$0.57/hr | **Recommended default.** 32 GiB RAM caches the offloaded ~20B Engram table smoothly; runs `UD-IQ4_XS` + 64K–128K context. |
| **`g5.2xlarge`** | 1× NVIDIA A10G (24 GB / 600 GB/s) | 8 / **32 GiB** | 450 GB | ~$1.21/hr | ~$0.45–$0.55/hr | **Best Spot speed pick.** 2× L4 memory bandwidth → faster token generation for MoE models. |
| **`g6.xlarge`** | 1× NVIDIA L4 (24 GB / 300 GB/s) | 4 / 16 GiB | 250 GB | ~$0.80/hr | ~$0.25–$0.37/hr | Budget option, but 16 GiB RAM is tight for the Engram table (more disk streaming). |
| **`g6e.xlarge`** | 1× NVIDIA L40S (**48 GB** / 864 GB/s) | 4 / 32 GiB | 250 GB | ~$1.86/hr | ~$0.91/hr | Premium / zero-compromise. Fits `UD-Q4_K_XL` (~36.2 GB) + huge context mostly in VRAM. |
| `g6f.*` | Fractional L4 (3–12 GB) | 2–16 | — | ~$0.24+/hr | — | **Not recommended.** Too little VRAM for 4-bit Qwen4-35B-A3B + coding context. |

### Non-Compute & Fixed Monthly Costs

| Resource | Cost | Notes |
| :--- | :--- | :--- |
| **Root EBS (`gp3`, 80 GB)** | ~$6.40/mo | OS, Docker images, CUDA toolkit (DLAMI snapshot requires ≥ 75 GB). Persists while stopped. |
| **Model Data EBS (`gp3`, 100 GB)** | ~$8.00/mo | Persistent `/data` volume holding downloaded GGUF weights (~32–36 GB) so you never re-download on restart. |
| **AWS SSM Session Manager** | **$0.00** | Free for EC2 port forwarding (`StartPortForwardingSession`). No open SSH port required. |
| **Public IPv4 (while running)** | ~$0.005/hr | ~$0.20/mo at 40 hrs/mo (avoided if stopped; **do not** add a NAT Gateway, which costs ~$32/mo idle!). |
| **Egress Data Transfer** | ~$0.00 | First 100 GB/month outbound from AWS to the internet is free; CLI text/JSON traffic is a few MB/day. |

> **Important cost note on networking:** Putting the EC2 instance in a **public subnet with a zero-inbound Security Group** and connecting via **AWS SSM Session Manager** avoids the ~$32/mo NAT Gateway fee *and* keeps port 22 completely closed. You only pay $0.005/hr for the ephemeral public IP while the instance is actively running (needed for outbound pulls from Hugging Face / GHCR / SSM).

### Monthly Cost Scenarios (`g6.2xlarge` + 150 GB total EBS = ~$12/mo fixed)

*Assuming 20 working days/month and stopping the instance when done (auto-shutdown after idle timeout):*

| Usage Pattern | Hours / Month | On-Demand Total | Spot Total *(~50% off)* |
| :--- | :---: | :---: | :---: |
| Light (1 hr/day) | 20 hrs | **~$32 / mo** | **~$22 / mo** |
| Regular (2 hrs/day) | 40 hrs | **~$51 / mo** | **~$32 / mo** |
| Heavy (4 hrs/day) | 80 hrs | **~$90 / mo** | **~$52 / mo** |
| Full-time (8 hrs/day) | 160 hrs | **~$169 / mo** | **~$92 / mo** |
| Always-on 24/7 *(don't do this)* | 730 hrs | ~$728 / mo | ~$370 / mo |

**Cost guardrails built into our infra plan:**
1. **Idle auto-shutdown timer** on the EC2 instance (stops the box automatically after e.g. 45 minutes with no active `llama-server` requests or SSH/SSM sessions).
2. **One-command start/stop wrapper** (`infra/scripts/qwen-ctl.sh`).
3. **AWS Budget alert** (optional OpenTofu resource or console alert at e.g. $50/mo).

---

## 3. Working Interface: How You Interact With It

You do **not** need to SSH into the remote machine to chat or edit code. Since you're already comfortable with terminal coding CLIs like `agy` or `claude`, the cleanest UX keeps **the CLI and your codebase 100% local on your laptop**.

### Option A: Local CLI (`pi`) + Transparent Port-Forward Tunnel *(Recommended)*

This feels identical to running `agy` or `claude` in your terminal:

```text
You (laptop terminal, inside ~/src/my-project)
  └─▶ pi  (runs locally; reads/edits local files & runs local git/tests)
        └─▶ http://127.0.0.1:6969/v1  (OpenAI-compatible API)
              └─▶ Encrypted AWS SSM (or SSH) tunnel
                    └─▶ AWS EC2 g6.2xlarge (127.0.0.1:8080)
                          └─▶ Docker: llama-server (CUDA) + Qwen4-35B-A3B
```

**Daily workflow (2 commands):**
```bash
# 1. Start the EC2 box (if stopped) and open the local tunnel on 127.0.0.1:6969
./infra/scripts/qwen-ctl.sh up

# 2. In your project directory, launch Pi just like `agy` or `claude`
cd ~/src/my-project
pi

# 3. When finished coding, stop the GPU instance ($0/hr compute)
./infra/scripts/qwen-ctl.sh stop
```

**Why Option A is best:**
* Your source code, `.env` files, git SSH keys, and local tools stay on your laptop.
* `pi` executes `read`/`write`/`edit`/`bash` locally in your repo—zero repo syncing.
* Because `127.0.0.1:6969` is a standard OpenAI-compatible server, **any** other local tool can also share it (including `llama-server`'s built-in browser chat UI at `http://127.0.0.1:6969`, Aider, or OpenCode).

### Option B: Remote SSH / VS Code Remote-SSH *(Alternative)*

Run `pi` directly inside an SSH/SSM shell on the AWS machine (`tmux` + `pi`).
* **Pros:** Offloads heavy compilation/tests to the EC2's 8 vCPUs and 32 GiB RAM.
* **Cons:** Requires cloning repos and managing git credentials on the remote box; ephemeral local state if you recreate the instance.

### Option C: Browser Chat UI *(Optional Bonus)*

Once the tunnel is open, visiting `http://127.0.0.1:6969` in your browser immediately opens **`llama-server`'s built-in web UI** (zero extra containers needed). If you want conversation history and RAG in a browser, `infra/docker/docker-compose.yml` also includes an optional `open-webui` profile (`--profile webui`).

---

## 4. Architecture Diagram

```mermaid
flowchart LR
    subgraph Laptop["Your Laptop (16 GB RAM)"]
        Repo["Local Git Repo"]
        Pi["Pi Coding CLI (pi.dev)\n+ pi-llama-cpp"]
        Other["Optional: Browser UI\nor Other OpenAI Clients"]
        Ctl["qwen-ctl.sh\n(AWS SSM / SSH Tunnel)"]
        Repo <--> Pi
        Pi -->|"http://127.0.0.1:6969/v1"| Ctl
        Other -.->|"http://127.0.0.1:6969/v1"| Ctl
    end

    subgraph AWS["AWS Account (Single Region, e.g. us-east-1 or eu-central-1)"]
        subgraph EC2["EC2 g6.2xlarge (1x L4 24GB VRAM, 32GB RAM)\nSG: 0 Inbound Ports (SSM Mode)"]
            SSM["SSM Agent"]
            Docker["Docker + NVIDIA Container Toolkit"]
            Llama["llama-server (CUDA)\n127.0.0.1:8080\n--load-mode mmap --lazy-mode on\n-ot per_layer_token_embd=CPU\n--spec-type draft-mtp --jinja\n--no-mmproj -ctk q8_0 -ctv q8_0 --kv-unified"]
            Watchdog["Idle Auto-Stop Timer\n(45 min idle -> poweroff)"]
            SSM -->|"localhost:8080"| Llama
            Docker --- Llama
        end
        EBS[("Persistent EBS gp3 (100 GB)\n/data/models (GGUF cache)")]
        Llama <-->|"mmap + cache"| EBS
    end

    Ctl <==>|"Encrypted TLS (AWS SSM)\nor SSH Port Forward"| SSM
```

---

## 5. OpenTofu & Docker Infrastructure Plan

All infrastructure code lives under [`../infra/`](../infra/):

```text
infra/
├── tofu/                          # OpenTofu IaC for AWS
│   ├── versions.tf                # OpenTofu >= 1.6, hashicorp/aws ~> 5.0
│   ├── variables.tf               # Region, instance_type, spot toggle, access mode, model quant, idle timeout
│   ├── main.tf                    # IAM (SSM), Security Group, Deep Learning AMI lookup, persistent EBS, EC2
│   ├── outputs.tf                 # Instance ID, tunnel commands, start/stop helpers
│   ├── user_data.sh.tftpl         # First-boot bootstrap: mount /data, Docker compose, idle watchdog
│   └── terraform.tfvars.example   # Copy to terraform.tfvars and customize
├── docker/                        # Container definitions for all software components
│   ├── docker-compose.yml         # GPU llama-server (bound to 127.0.0.1:8080) + optional open-webui profile
│   ├── llama-server/
│   │   └── Dockerfile             # Optional custom CUDA build from latest ggml-org/llama.cpp source
│   └── pi-client/
│       └── Dockerfile             # Optional containerized Pi CLI harness (pi.dev + pi-llama-cpp)
└── scripts/
    └── qwen-ctl.sh                # Local CLI lifecycle helper: start, stop, status, tunnel, up, logs
```

### Design Decisions

1. **Separate Persistent EBS Data Volume (`/data`):**
   Model weights (~32–36 GB) are stored on a dedicated `aws_ebs_volume` mounted at `/data`. If you upgrade the AMI or switch from `g6.2xlarge` to `g6e.xlarge`, `/data` reattaches cleanly without re-downloading models.
2. **AWS SSM Session Manager Default (Zero Open Ports):**
   `access_mode = "ssm"` (default) attaches `AmazonSSMManagedInstanceCore` and creates a Security Group with **zero inbound rules**. You authenticate using your existing AWS CLI / SSO profile (`aws ssm start-session`). If you prefer plain SSH, set `access_mode = "ssh"` and provide `ssh_key_name` + `ssh_allowed_cidr`.
3. **Docker Images for Every Component:**
   * **Inference Engine (`llama-server`):** Uses the official `ghcr.io/ggml-org/llama.cpp:server-cuda` image by default for fast boot, with a fallback [`infra/docker/llama-server/Dockerfile`](../infra/docker/llama-server/Dockerfile) that compiles `ggml-org/llama.cpp` from source with `-DGGML_CUDA=ON -DLLAMA_CURL=ON` if you need a bleeding-edge Qwen4/MTP/Engram commit before the prebuilt image updates.
   * **Agent Harness (`pi`):** Can be installed natively on your laptop (`curl -fsSL https://pi.dev/install.sh | sh` + `pi install npm:pi-llama-cpp`), or run reproducibly via [`infra/docker/pi-client/Dockerfile`](../infra/docker/pi-client/Dockerfile) with `--network host` and your project directory bind-mounted.
   * **Optional Web UI (`open-webui`):** Included under Docker Compose `profiles: ["webui"]` so it stays disabled by default.
4. **Idle Auto-Shutdown Watchdog:**
   A lightweight systemd timer on the EC2 host checks every 5 minutes whether `llama-server` has active slots or active SSM/SSH sessions; after `idle_shutdown_minutes` (default `45`) of inactivity, it runs `shutdown -h now` (stopping billing while preserving EBS).

---

## 6. Deployment & First-Run Checklist

### Prerequisites
1. **AWS GPU Service Quota:** In AWS Console → **Service Quotas → Amazon EC2**, verify you have at least **8 vCPUs** for *Running On-Demand G and VT instances* (or *All G and VT Spot Instance Requests* if using Spot) in your target region.
2. **Local CLI tools:** `tofu`, `aws` CLI v2, and the [AWS Session Manager Plugin](https://docs.aws.amazon.com/systems-manager/latest/userguide/session-manager-working-with-install-plugin.html) (for `ssm` mode).
3. **Pi CLI locally** (or build `infra/docker/pi-client`):
   ```bash
   curl -fsSL https://pi.dev/install.sh | sh
   pi install npm:pi-llama-cpp
   ```

### Provision with OpenTofu
```bash
cd infra/tofu
cp terraform.tfvars.example terraform.tfvars
# Edit terraform.tfvars (region, instance_type, aws_profile, model quant, etc.)

tofu init
tofu plan
tofu apply
```

### Configure Pi to Default to Qwen4

If you have AWS credentials in `~/.aws`, `pi` will default to **AWS Bedrock** unless you configure a default provider, and `pi-llama-cpp` defaults to port `9931` instead of `6969`. Configure both `~/.pi/agent/models.json` and `~/.pi/agent/settings.json` once:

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

> **Note on thinking levels:** Qwen4's chat template only supports `low`, `high`, and `xhigh` for `reasoning_effort` (not `medium`, which is `pi`'s default). Setting `"defaultThinkingLevel": "high"` avoids HTTP 400 errors on startup; inside `pi`, use `Shift+Tab` to switch between `low`, `high`, `xhigh`, or `off`.

> **Tip:** If `~/.pi/agent/settings.json` already exists, merge `defaultProvider`, `defaultModel`, `defaultThinkingLevel`, and `llamaSettings` into it rather than overwriting your other settings. Inside `pi`, you can also switch models with `/model` (press `Ctrl+S` to save a new default) or use `/models` / `/models rush` via `pi-llama-cpp`.

### Connect & Code
```bash
# Start instance (if stopped), wait for llama-server health, open localhost:6969 tunnel
./infra/scripts/qwen-ctl.sh up

# In another terminal, verify model is live:
curl -s http://127.0.0.1:6969/health
curl -s http://127.0.0.1:6969/v1/models

# Run Pi in any local project (defaults to llama-cpp / qwen4-35b):
cd ~/src/your-repo
pi
# (Or explicitly: pi --provider llama-cpp --model qwen4-35b)

# When done for the day:
./infra/scripts/qwen-ctl.sh stop
```

> **First boot note:** On the very first boot, `llama-server` downloads ~32 GB (`unsloth/Qwen4-35B-A3B-GGUF:UD-IQ4_XS`) into `/data/models` (takes ~3–5 minutes on EC2 bandwidth). Every subsequent `start` loads directly from EBS `/data/models` in ~20–40 seconds.
