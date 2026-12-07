# 用 Docker 部署 Lumine 2 服务端

本目录提供 Lumine 2 Server（SASH 实时推理引擎）的容器化方案，并与官方 `server/install.sh` 的 Linux / WSL2 路线保持一致。客户端（截屏 + 键鼠注入）依赖 Windows 图形接口，不能容器化，仍按 [客户端安装指南](../client/docs/INSTALL.zh-CN.md) 运行在 Windows 上，通过 `http://127.0.0.1:8000` 连接容器内的服务端。

## 文件说明

| 文件 | 作用 |
|---|---|
| [Dockerfile](Dockerfile) | 服务端镜像。与 `install.sh` 逐步等价：CUDA 13.0 devel 基础镜像 → 编译工具 → uv 创建 Python 3.13 环境 → PyTorch cu130 → 源码编译 flash-attn / causal-conv1d 并安装服务端 |
| [Dockerfile.dockerignore](Dockerfile.dockerignore) | 构建上下文过滤（只把 `server/` 送入构建），Docker 专用的"与 Dockerfile 同名"ignore 文件 |
| [compose.yaml](compose.yaml) | Docker Compose 配置：GPU、端口、`MAX_LEN`、模型卷与缓存卷 |
| [download-model.ps1](download-model.ps1) | 把模型权重（18 GB）下载到 Docker 命名卷 `lumine2-models`，下载后自动做完整性校验；`-VerifyOnly` 只校验 |
| [verify_model.py](verify_model.py) | 模型完整性校验：逐文件与 Hugging Face 官方清单比对大小与哈希，并扫描高风险文件类型 |
| [test-deploy.ps1](test-deploy.ps1) | 端到端测试：构建镜像 → 校验基础镜像摘要 → 下载并校验模型 → GPU 冒烟测试 → 启动容器 → 健康检查 → 从 Windows 发推理请求 → 收集日志并停止容器 |
| [bench-steps.ps1](bench-steps.ps1) | 单步延迟测试：用 1280×720 画面连续请求，汇总服务端记录的 prefill / decode 耗时与 GPU 状态 |
| `logs/` | 测试脚本各步骤的完整日志（已加入 `.gitignore`） |

## 设计要点

**为什么是源码编译。** 项目锁定了 `torch==2.12.0`、`flash-attn==2.8.3`、`causal-conv1d==1.6.2.post1`。这两个需要编译的包在 GitHub Releases 上的预编译 wheel 最高只到 torch 2.10，没有 torch 2.12 的版本，所以 pip 一定会回退到源码编译——官方 `install.sh` 在这台机器上也是如此。镜像把编译结果固化在镜像层里，首次构建之后启动不再编译。

**与 `install.sh` 的两处差异。**

1. 构建时没有 GPU。`install.sh` 会用 `torch.cuda.get_device_capability()` 探测架构，而 flash-attn 的 `setup.py` 只读取环境变量 `FLASH_ATTN_CUDA_ARCHS`（默认 `80;90;100;120`）。镜像里把它设为 `120`，只为 RTX 50 系（SM120）编译，时间约为默认的四分之一；causal-conv1d 的 `setup.py` 固定编译全部架构，不受影响。
2. 模型不打进镜像。`install.sh` 要求安装时模型目录已有 `config.json`；镜像改为在运行时通过 `MODEL_PATH` 注入，`start.sh` 优先使用这个环境变量。

**缓存持久化。** `start.sh` 默认把 Triton / CuTeDSL 内核缓存写到 `server/.install-cache/`，容器删除后会丢失。镜像把这些目录指向 `/cache`，由命名卷 `lumine2-cache` 持久化，重建容器无需重新编译内核。

**网络与安全。** 端口只发布到 `127.0.0.1:8000`。服务端没有鉴权，不要改成 `0.0.0.0:8000:8000` 或对外暴露。

## 下载量与下载源

| 项目 | 大小 | 默认来源 |
|---|---:|---|
| 基础镜像 `nvidia/cuda:13.0.2-devel-ubuntu24.04` | 3.97 GB（压缩后） | Docker Hub，经 Docker Desktop 配置的国内镜像站；解压后约 7-8 GB |
| apt 包（编译工具、git、python3-pip） | 约 0.3 GB | 清华 Ubuntu 镜像 |
| uv + Python 3.13 解释器 | 约 60 MB | 清华 PyPI 镜像 + npmmirror |
| PyTorch 2.12.0 cu130 及其 CUDA 运行库 | 约 4-5 GB | 南京大学 PyTorch 镜像 |
| flash-attn、causal-conv1d 源码包 | 几十 MB | 清华 PyPI 镜像 |
| **镜像合计** | **约 8-9 GB 下载，12-14 GB 磁盘** | |
| 模型 `LumineResearch/Lumine2` | **18.00 GB** | 魔搭（ModelScope）社区镜像，下载后与 Hugging Face 官方清单比对哈希 |

模型由 4 个 safetensors 分片（4.2-4.8 GB 每个）、`tokenizer.json`（19 MB）、`config.json` 等 18 个文件组成。模型和镜像都存放在 Docker Desktop 的数据盘中（本机为 `D:\Develop\Docker\DockerDesktopWSL`）。

### 代理软件注意事项

如果 Docker 拉取镜像只有零点几 MB/s，或者镜像站返回 "only support mainland China"，通常是 Clash 等代理软件的 TUN 模式把 Docker 虚拟机的流量分流到了境外节点。实测同一网络下：经代理节点拉取约 0.3 MB/s，关闭代理后约 6 MB/s；魔搭、高校镜像站等国内源经代理节点时只有几十 KB/s，直连则有 10 MB/s 以上。下载期间临时关闭代理或把这些域名设为直连即可。Dockerfile 默认使用国内源，构建过程不访问 GitHub。

## 模型完整性校验

模型权重会直接影响智能体的行为，因此本目录的下载流程不信任任何镜像站，而是以 **Hugging Face 官方仓库的文件清单**为准：

- 官方的 `LumineResearch/Lumine2` 在国内直连很慢，默认从魔搭上的社区镜像 `LumineResearch/Lumine2` 下载（2026-12-03 上传，非官方账号）。
- 下载完成后，[verify_model.py](verify_model.py) 从 Hugging Face API（直连不通时经 hf-mirror）读取官方清单，对数据卷中的**每一个文件**比对大小和哈希：大文件比对 SHA-256，小文件比对 git blob 哈希。多出文件、缺少文件、哈希不一致都会使校验失败并阻止后续流程。
- 校验同时扫描模型目录中的高风险文件类型（`*.py`、`*.bin`、`*.pt`、`*.pkl` 等可执行或可反序列化的文件），并检查 `config.json` 中是否存在 `auto_map` 远程代码引用。
- 服务端本身不会执行模型目录中的代码：`AutoProcessor` / `AutoTokenizer` 均未启用 `trust_remote_code`，权重以 safetensors 格式加载，`np.load` 禁用了 pickle。

基础镜像 `nvidia/cuda:13.0.2-devel-ubuntu24.04` 经国内镜像站拉取，测试脚本会把它的摘要与 Docker Hub 官方公布的值比对。

单独校验已有数据卷：

```powershell
powershell -ExecutionPolicy Bypass -File docker\download-model.ps1 -VerifyOnly
```

## 使用方法

以下命令在**仓库根目录**（`Lumine2/`）的 PowerShell 中执行。

### 1. 构建镜像

```powershell
docker build -f docker/Dockerfile -t lumine2-server:local .
```

首次构建需要源码编译 flash-attn，约 40-70 分钟，取决于 CPU。需要代理时追加 Docker 预定义的构建参数（只对该次构建生效，不写入镜像历史）：

```powershell
docker build -f docker/Dockerfile -t lumine2-server:local `
  --build-arg HTTPS_PROXY=http://host.docker.internal:7897 `
  --build-arg HTTP_PROXY=http://host.docker.internal:7897 .
```

> 代理客户端需要开启"允许来自局域网的连接"，否则 Docker 虚拟机无法通过 `host.docker.internal` 使用它。

可选构建参数：`PIP_INDEX_URL`（默认清华镜像）、`TORCH_INDEX_URL`（默认 PyTorch 官方 cu130 源）、`APT_MIRROR`（默认清华镜像）、`MAX_JOBS` / `NVCC_THREADS`（编译并行度，默认 4 / 2，每个任务峰值约 4-5 GB 内存）。

### 2. 下载模型到数据卷（只需一次）

```powershell
powershell -ExecutionPolicy Bypass -File docker\download-model.ps1
```

默认从魔搭下载 `LumineResearch/Lumine2` 到卷 `lumine2-models`，下载完成后自动与 Hugging Face 官方清单比对哈希。改用 Hugging Face（经 hf-mirror）加 `-Source huggingface`，换模型加 `-Model LumineResearch/Lumine2-EN`（需要已存在于所选源）。

### 3. 启动服务

在 `docker/` 目录执行：

```powershell
docker compose up -d
docker compose logs -f server      # 等待出现 "Uvicorn running on 0.0.0.0:8000"
```

不用 Compose 时的等价命令：

```powershell
docker run -d --name lumine2-server --gpus all --shm-size=4g `
  -p 127.0.0.1:8000:8000 `
  -e MAX_LEN=32768 -e MODEL_PATH=/models `
  -v lumine2-cache:/cache -v lumine2-models:/models:ro `
  lumine2-server:local
```

首次启动需要加载 18 GB 模型、量化并预热内核，耗时数分钟。

### 4. 验证

```powershell
Invoke-RestMethod http://127.0.0.1:8000/health
# 期望包含 "status": "ok"、"engine": "sash"、"reasoning": true、"max_len": 32768
nvidia-smi --query-gpu=memory.used,memory.total --format=csv
```

### 5. 连接客户端

客户端的启动方式与 WSL2 方案完全相同，连接地址不变：

```powershell
cd client
$env:MODEL_API_URL = "http://127.0.0.1:8000/v1/chat/completions"
.\.venv\Scripts\python.exe run.py --process-name "YuanShen.exe" --game "genshin_impact_cn"
```

### 6. 停止与清理

```powershell
docker compose down            # 停止并删除容器；镜像和卷保留
docker compose down -v         # 同时删除模型卷与缓存卷（释放约 18 GB）
docker rmi lumine2-server:local   # 删除镜像
```

## 关于 `MAX_LEN`

默认值 `131072`（128K 上下文）时服务端峰值显存约 13.1-13.6 GB，再叠加游戏会超过 16 GB。Compose 文件已设为 `32768`，这是官方对"16 GB 显卡与游戏同卡共跑"给出的建议值。24 GB 及以上显存的显卡可改为 `131072`。

## 端到端测试

```powershell
Set-ExecutionPolicy -Scope Process -ExecutionPolicy Bypass -Force
docker\test-deploy.ps1
```

脚本依次完成：Docker 环境检查 → 后台下载模型 → 构建镜像 → 容器内 GPU 冒烟测试（`sash.check_install --smoke`）→ 启动服务容器 → 轮询 `/health` → 从 Windows 主机发送 3 次 `/v1/chat/completions` 请求并记录耗时 → 收集服务端日志与显存占用 → 停止并删除测试容器（卷保留）。加 `-KeepRunning` 可让容器在测试结束后继续运行。

已有镜像和模型时可跳过对应步骤：

```powershell
docker\test-deploy.ps1 -SkipBuild -SkipModelDownload
```

### 测试结果（2026-12-07，RTX 5070 Ti 16 GB / Docker Desktop 4.101 / 镜像 `lumine2-server:local`）

| 项目 | 结果 |
|---|---|
| 镜像构建 | 42 分钟，镜像 13.7 GB；基础镜像摘要与 Docker Hub 公布值一致 |
| 模型校验 | 18 个文件与 Hugging Face 官方仓库逐一比对，全部一致 |
| GPU 冒烟测试 | `sm120_fmha_smoke: passed`、`gpu_smoke: passed`；注意力后端 `fa2`，`causal_conv1d` 为编译版，依赖版本与 `pyproject.toml` 锁定值一致 |
| 启动 | 66–91 秒就绪，其中预热约 45 秒（编译 257 个内核）；预热之后没有新的即时编译 |
| 显存 | 服务端空闲时约 11.0–11.2 GB（`MAX_LEN=32768`） |
| 单步延迟 | 1280×720 画面连续 20 次：服务端单步**中位数 386 ms**（最小 308 ms，最大 519 ms），其中 prefill 中位数 345 ms、decode 中位数 49 ms；Windows 端到端往返中位数 399 ms |
| GPU 状态 | 推理期间利用率 96%，SM 频率约 2.86 GHz（上限 3.09 GHz），功耗峰值 169 W，即延迟来自算力本身而非降频或争抢 |
| 端到端请求 | 从 Windows 经发布端口发送的请求均返回格式合法的动作 |

**解读：** 容器化部署在功能上与官方 Linux 路线等价，但 RTX 5070 Ti 的单步耗时约为实时目标（200 ms）的两倍，也约为 RTX 5090 D v2（136 ms）的 2.8 倍，与两者流处理器数量的比例（70 对 170）相符。游戏可以运行，但反应速度会明显慢于官方演示。另外，运行游戏前需要关闭占用显存的程序：测试时桌面程序已占用 3.8–4.8 GB，而服务端需要约 11 GB。

可以尝试的提速手段（均未在游戏实测）：

- 客户端使用 `--frame-size 960x540` 降低输入分辨率，减少每帧的视觉 token，从而缩短 prefill。
- 服务端调小 `--action-window-frames` 与 `--force-thinking-steps`，缩短上下文。
- 设置 `PINNED_EMBED_OFFLOAD=1` 节省约 2 GB 显存，把省下的显存用于游戏或更大的 `MAX_LEN`。

`MAX_LEN` 决定 KV 缓存容量，容量越小，能保留的近期画面越少。运行中可通过 `/health` 的 `action_frames` 与 `capacity_left` 字段查看实际保留的帧数。

### 测量单步延迟

```powershell
Set-ExecutionPolicy -Scope Process -ExecutionPolicy Bypass -Force
docker\bench-steps.ps1                # 默认 20 次请求；-Requests 50 可增加样本
```

## 故障排查

| 现象 | 处理 |
|---|---|
| 拉取基础镜像只有零点几 MB/s，或镜像站返回 "only support mainland China" | 代理软件的 TUN 模式把 Docker 流量分流到了境外节点；下载期间关闭代理，或把镜像站域名设为直连（见上文"代理软件注意事项"） |
| `docker build` 拉取基础镜像超时 | 在 Docker Desktop 的 Settings → Docker Engine 中配置 `registry-mirrors`，或使用代理构建参数 |
| 编译阶段被 `Killed` | Docker 虚拟机内存不足；降低并行度：`--build-arg MAX_JOBS=3` |
| 模型校验失败（哈希不一致 / 多出文件） | 不要使用该数据卷；执行 `docker volume rm lumine2-models` 后重新下载，或改用 `-Source huggingface` |
| `--gpus all` 报错或容器内看不到 GPU | 确认 Docker Desktop 使用 WSL2 后端（Settings → General），且 Windows 侧 NVIDIA 驱动正常；WSL 内不要安装 Linux 显卡驱动 |
| Windows 访问 `127.0.0.1:8000` 失败 | 确认容器在运行且日志已出现 `Uvicorn running`；`docker compose ps` 查看健康状态 |
| 启动时显存不足 | 关闭其他占显存的程序；`docker compose down` 后确认 `nvidia-smi` 显存已释放再启动 |
| 模型加载很慢 | 正常情况模型位于命名卷内（ext4）；如果改用了 Windows 路径的绑定挂载，请改回命名卷 |
