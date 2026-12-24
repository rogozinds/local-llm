# Optional containerized local Pi coding agent (https://pi.dev) + pi-llama-cpp.
# Keeps your laptop clean while still editing local repos via bind mount.
#
# Build:
#   docker build -t qwen4-pi-client infra/docker/pi-client
#
# Run (with SSH/SSM tunnel active on host 127.0.0.1:6969):
#   docker run --rm -it --network host \
#     -v "$(pwd):/workspace" \
#     -v "$HOME/.pi:/root/.pi" \
#     -e LLAMA_SERVER_URL=http://127.0.0.1:6969 \
#     qwen4-pi-client

FROM node:22-slim

RUN apt-get update && apt-get install -y --no-install-recommends \
    bash \
    ca-certificates \
    curl \
    git \
    ripgrep \
    && rm -rf /var/lib/apt/lists/*

# Install Pi coding agent and the llama.cpp auto-discovery extension
RUN curl -fsSL https://pi.dev/install.sh | sh \
    && ln -sf /root/.local/bin/pi /usr/local/bin/pi 2>/dev/null || true

ENV PATH="/root/.local/bin:${PATH}" \
    LLAMA_SERVER_URL="http://127.0.0.1:6969"

RUN pi install npm:pi-llama-cpp || true

WORKDIR /workspace
ENTRYPOINT ["pi"]
