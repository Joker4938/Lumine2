# Lumine 2 Server（SASH 实时推理引擎）的容器镜像
#
# 与 server/install.sh 的 Linux / WSL2 路线逐步等价（同样的基础工具链、同样的依赖、同样从源码编译
# flash-attn 与 causal-conv1d）。只有两处因容器环境而调整：
#   1) 构建时没有 GPU：用环境变量显式指定 SM120（RTX 50 系）架构，不依赖运行时探测
#   2) 模型不打进镜像：运行时通过 MODEL_PATH 注入（挂载卷）
#
# 关于源码编译：项目锁定 torch==2.12.0 + flash-attn==2.8.3 + causal-conv1d==1.6.2.post1，而这两个包在
# GitHub Releases 上的预编译 wheel 最高只到 torch 2.10，所以官方 install.sh 在这台机器上同样会走源码编译。
# 首次构建约 40-70 分钟（主要是 flash-attn），编译结果固化在镜像层里，之后启动不再编译。
#
# 在仓库根目录构建（构建上下文必须是仓库根目录，因为要复制 server/）：
#   docker build -f docker/Dockerfile -t lumine2-server:local .
#
# 需要代理时使用 Docker 预定义的构建参数（只在该次构建中生效，不写入镜像历史）：
#   docker build -f docker/Dockerfile --build-arg HTTPS_PROXY=http://host.docker.internal:7897 .
#
# 常用构建参数：
#   --build-arg PIP_INDEX_URL=https://pypi.org/simple                     PyPI 源（默认清华镜像）
#   --build-arg TORCH_INDEX_URL=https://download.pytorch.org/whl/cu130    PyTorch wheel 源（默认南京大学镜像）
#   --build-arg APT_MIRROR=https://archive.ubuntu.com/ubuntu              Ubuntu apt 镜像（默认清华镜像）
#   --build-arg UV_PYTHON_INSTALL_MIRROR=https://github.com/astral-sh/python-build-standalone/releases/download
#                                                                        Python 3.13 解释器下载源（默认 npmmirror 镜像）
#   --build-arg MAX_JOBS=4 --build-arg NVCC_THREADS=2                     编译并行度（每个 nvcc 任务峰值约 4-5 GB 内存）
#
# 下载量：基础镜像 3.97 GB（压缩后）+ pip 包约 4-5 GB + 源码包几十 MB；
#         模型权重 18 GB 由 download-model.ps1 单独下载到数据卷。
# PyPI、PyTorch wheel 默认走国内镜像（清华 / 南大），apt 默认走清华；只有基础镜像必须来自 Docker Hub。

ARG BASE_IMAGE=nvidia/cuda:13.0.2-devel-ubuntu24.04
FROM ${BASE_IMAGE}

ARG APT_MIRROR=https://mirrors.tuna.tsinghua.edu.cn/ubuntu
ARG PIP_INDEX_URL=https://pypi.tuna.tsinghua.edu.cn/simple
ARG TORCH_INDEX_URL=https://mirrors.nju.edu.cn/pytorch/whl/cu130
ARG UV_PYTHON_INSTALL_MIRROR=https://registry.npmmirror.com/-/binary/python-build-standalone
ARG MAX_JOBS=4
ARG NVCC_THREADS=2
ARG HTTP_PROXY
ARG HTTPS_PROXY
ARG NO_PROXY
ENV DEBIAN_FRONTEND=noninteractive

# 1/4 · 编译工具（对应 install.sh 第 1 步；容器内以 root 运行，无需 sudo）
RUN if [ -n "${APT_MIRROR}" ]; then \
        sed -i "s|http://archive.ubuntu.com/ubuntu|${APT_MIRROR}|g; s|http://security.ubuntu.com/ubuntu|${APT_MIRROR}|g" /etc/apt/sources.list.d/ubuntu.sources; \
    fi \
    && apt-get update \
    && apt-get install -y --no-install-recommends \
        build-essential curl ca-certificates git pkg-config ninja-build python3-pip \
    && rm -rf /var/lib/apt/lists/*

# 2/4 · Python 3.13 虚拟环境（对应 install.sh 第 3 步，同样用 uv 准备解释器）
#        虚拟环境放在 server/.venv，这样 start.sh 会自动找到它。
RUN pip install --break-system-packages --no-cache-dir --index-url "${PIP_INDEX_URL}" uv
ENV UV_PYTHON_INSTALL_DIR=/opt/uv/python
COPY server /app/server
WORKDIR /app/server
RUN --mount=type=cache,target=/opt/uv/cache \
    export UV_CACHE_DIR=/opt/uv/cache \
    && if [ -n "${UV_PYTHON_INSTALL_MIRROR}" ]; then export UV_PYTHON_INSTALL_MIRROR; fi \
    && uv venv --python 3.13 --seed .venv
ENV PATH=/app/server/.venv/bin:${PATH}

# 3/4 · PyTorch（CUDA 13.0 wheel）与服务端依赖，含 flash-attn / causal-conv1d 的源码编译
#        （对应 install.sh 第 3 步的两条 pip 命令）
#        构建时没有 GPU：
#        - flash-attn 只编译 FLASH_ATTN_CUDA_ARCHS 指定的架构（默认会编 80/90/100/120 四套）
#        - causal-conv1d 的 setup.py 固定编译全部架构，不受该变量影响
#        - 两者默认会先尝试从 GitHub Releases 取预编译 wheel；torch 2.12 没有对应的 wheel（返回 404）。
#          这里直接强制源码编译，避免构建过程依赖 GitHub 的可达性
ENV TORCH_CUDA_ARCH_LIST=12.0 \
    FLASH_ATTN_CUDA_ARCHS=120 \
    FLASH_ATTENTION_FORCE_BUILD=TRUE \
    CAUSAL_CONV1D_FORCE_BUILD=TRUE \
    MAX_JOBS=${MAX_JOBS} \
    NVCC_THREADS=${NVCC_THREADS}
RUN --mount=type=cache,target=/root/.cache/pip \
    python -m pip install --upgrade pip setuptools wheel packaging ninja psutil \
    && python -m pip install torch==2.12.0 torchvision==0.27.0 --index-url "${TORCH_INDEX_URL}" \
    && python -m pip install --no-build-isolation -e .

# 4/4 · 运行时设置：缓存目录指向 /cache，挂载卷后已编译的 Triton / CuTeDSL 内核可跨容器重建保留
ENV TRITON_CACHE_DIR=/cache/triton \
    TORCH_EXTENSIONS_DIR=/cache/torch \
    CUDA_CACHE_PATH=/cache/cuda \
    XDG_CACHE_HOME=/cache/xdg \
    HF_HOME=/cache/hf \
    TMPDIR=/cache/tmp
RUN mkdir -p /cache/triton /cache/torch /cache/cuda /cache/xdg /cache/hf /cache/tmp

EXPOSE 8000
# 首次启动需要加载 18 GB 模型、量化并预热内核，start-period 放宽到 30 分钟
HEALTHCHECK --interval=30s --timeout=10s --start-period=30m --retries=3 \
    CMD curl --fail --silent http://127.0.0.1:8000/health || exit 1

# start.sh 会读取 MODEL_PATH / MAX_LEN 等环境变量，并在启动前做一次依赖检查
ENTRYPOINT ["bash", "start.sh"]
CMD ["--idle-reset-secs", "3600"]
