# Optional custom CUDA build of ggml-org/llama.cpp (llama-server).
# Use this if you need a bleeding-edge Qwen4 / Engram / MTP commit before
# ghcr.io/ggml-org/llama.cpp:server-cuda publishes it.
#
# Build:
#   docker build -t qwen4-llama-server:cuda infra/docker/llama-server

ARG CUDA_VERSION=12.6.0
FROM nvidia/cuda:${CUDA_VERSION}-devel-ubuntu22.04 AS builder

ARG LLAMA_CPP_REF=master
# 86 = A10G (g5), 89 = L4 / L40S (g6 / g6e), 90 = H100 (p5)
ARG CUDA_ARCHITECTURES="86;89;90"

RUN apt-get update && apt-get install -y --no-install-recommends \
    build-essential \
    ca-certificates \
    cmake \
    git \
    libcurl4-openssl-dev \
    ninja-build \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /src
RUN git clone --depth 1 --branch "${LLAMA_CPP_REF}" https://github.com/ggml-org/llama.cpp.git .

RUN cmake -B build -G Ninja \
    -DGGML_CUDA=ON \
    -DLLAMA_CURL=ON \
    -DBUILD_SHARED_LIBS=OFF \
    -DCMAKE_CUDA_ARCHITECTURES="${CUDA_ARCHITECTURES}" \
    -DCMAKE_BUILD_TYPE=Release \
    && cmake --build build --target llama-server -j"$(nproc)"

FROM nvidia/cuda:${CUDA_VERSION}-runtime-ubuntu22.04

RUN apt-get update && apt-get install -y --no-install-recommends \
    ca-certificates \
    curl \
    libcurl4 \
    libgomp1 \
    && rm -rf /var/lib/apt/lists/*

COPY --from=builder /src/build/bin/llama-server /usr/local/bin/llama-server

ENV HF_HOME=/cache/hf \
    LLAMA_CACHE=/cache/llama

EXPOSE 8080
ENTRYPOINT ["/usr/local/bin/llama-server"]
