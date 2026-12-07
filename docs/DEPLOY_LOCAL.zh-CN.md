# Lumine 2 本机部署与使用指南

> **适用环境：** RTX 5070 Ti（16 GB）· Windows 11 24H2 · WSL2 Ubuntu 24.04 · 单机同卡部署
>
> 本文依据对本机的实际探测结果（2026-12-07）编写，表中所有路径、版本号、设置项均为本机真实值，命令可直接复制执行。通用原理与更多参数请配合仓库自带文档阅读：[项目总览](../README.zh-CN.md) · [服务端安装指南](../server/docs/INSTALL.zh-CN.md) · [服务端配置附录](../server/docs/CONFIGURATION.zh-CN.md) · [客户端安装指南](../client/docs/INSTALL.zh-CN.md) · [客户端配置附录](../client/docs/CONFIGURATION.zh-CN.md)。

## 目录

- [1. 本机环境盘点](#1-本机环境盘点)
- [2. 部署方案总览](#2-部署方案总览)
- [3. 一次性准备](#3-一次性准备)
- [4. 安装并启动服务端（WSL2）](#4-安装并启动服务端wsl2)
- [5. 安装客户端（Windows）](#5-安装客户端windows)
- [6. 开始游玩](#6-开始游玩)
- [7. 日常使用速查](#7-日常使用速查)
- [8. 进阶配置](#8-进阶配置)
- [9. 备选方案：在原生 Windows 上运行服务端](#9-备选方案在原生-windows-上运行服务端)
- [10. 故障排查](#10-故障排查)
- [11. 安全与合规](#11-安全与合规)
- [附录：参考文档](#附录参考文档)

---

## 1. 本机环境盘点

| 项目 | 本机实测值 | 官方要求 | 结论 |
|---|---|---|---|
| **显卡** | NVIDIA GeForce RTX 5070 Ti，16303 MiB 显存，计算能力 12.0（SM120 / Blackwell），驱动 621.01 | RTX 50 系（SM120）/ H100（SM90）/ RTX 40 系（SM89）；显存 ≥16 GB，推荐 24 GB | ✅ 架构受支持。⚠️ 显存处于下限，**服务端必须以 `MAX_LEN=32768` 启动**（见 [2.3 节](#23-显存预算16-gb-的核心约束)） |
| **操作系统** | Windows 11 Pro 24H2（内部版本 26100） | Windows 10 / 11 | ✅ |
| **CPU / 内存** | Intel Core i5-14600KF（20 逻辑处理器）/ 63.8 GB（当前可用 43.7 GB） | 无硬性要求 | ✅ 充裕 |
| **WSL2** | 已安装 **Ubuntu-24.04**（默认发行版，版本 2，已完成初始化），磁盘位于 `D:\Develop\wsl\Ubuntu-24.04`；另有一个 `docker-desktop` 发行版（Docker Desktop 使用） | Ubuntu 22.04 / 24.04 on WSL2 | ✅ 正是官方推荐发行版，**无需重装** |
| **Windows Python** | miniconda3 Python 3.13.5（`D:\Develop\miniconda3\python.exe`）；**没有 `py` 启动器** | 客户端 ≥3.10；原生 Windows 服务端 3.13 | ✅ 满足 |
| **工具链** | uv 0.9.26、git 2.50.0 | uv（客户端安装脚本使用） | ✅ |
| **磁盘剩余** | C: 121 GB · D: 58 GB · E: 113 GB | 模型约 20 GB + WSL 内 CUDA 工具链与依赖约 10–15 GB | ✅ 模型放到 E:，WSL 依赖落在 D:（WSL 虚拟盘） |
| **显示器** | 单显示器 **2560×1440**；**Windows 显示缩放当前为 150%** | 游戏分辨率 1080p，Windows 缩放 **100%** | ⚠️ 需调整（[3.1 节](#31-系统显示与鼠标设置必做)） |
| **鼠标** | **"提高指针精确度"当前为开启** | 必须关闭 | ⚠️ 需调整（[3.1 节](#31-系统显示与鼠标设置必做)） |
| **模型权重** | 尚未下载 | Lumine2 或 Lumine2-EN | ❌ 待下载（[3.2 节](#32-下载模型权重)） |
| **项目** | `D:\Develop\Lumine2`（已克隆；服务端、客户端均尚未安装） | — | 待安装（第 4、5 节） |

### 1.1 三条关键结论

1. **走官方主路线：Windows 跑游戏 + 客户端，WSL2 跑服务端。** 本机的 WSL2、Ubuntu 24.04、Python 3.13、uv 全部现成，只需下载模型并执行安装脚本。原生 Windows 运行服务端作为备选（第 9 节）。
2. **16 GB 显存是唯一的硬约束。** 服务端满 128K 上下文要占 13.1–13.6 GB，再叠加游戏必然超出 16 GB。解决办法是官方给出的 `MAX_LEN=32768`（把 KV 缓存容量缩到 1/4，牺牲部分长程记忆换取同卡共跑），并遵循"先启服务端、再开游戏"的顺序。
3. **开玩前必须改两处系统设置。** 当前显示缩放 150%、"提高指针精确度"开启，这两项与官方要求不符，会直接导致模型点不准界面按钮。

---

## 2. 部署方案总览

### 2.1 架构

```
 Windows 11（宿主）                                   WSL2 · Ubuntu-24.04
 ┌──────────────────────────────────────────┐        ┌───────────────────────────────────────┐
 │  游戏（1920×1080）                          │        │  Lumine2 Server（SASH 实时推理引擎）     │
 │  Lumine2 Client（client\.venv）             │  HTTP  │  监听 0.0.0.0:8000                     │
 │  截屏 ──▶ 画面 + 任务指令 ───────────────────┼───────▶│  MAX_LEN=32768 · FP8 推理              │
 │  动作 ◀── 键鼠动作 JSON ◀───────────────────┼────────│  模型目录 /mnt/e/models/Lumine2         │
 │  系统级键鼠注入                             │        │  源码   /mnt/d/Develop/Lumine2/server  │
 └──────────────────────────────────────────┘        └───────────────────────────────────────┘
          │                                                        │
          └───────────── 共用同一块 RTX 5070 Ti（16 GB 显存）──────────────┘

 Windows 侧通过 http://localhost:8000 访问 WSL2 内的服务（WSL2 自带 localhost 转发）。
```

**为什么选这条路线：** 这是官方验证最充分的部署方式；本机 WSL2 与 Ubuntu 24.04 已就绪，零额外准备工作；Blackwell（SM120）在 WSL2 下使用编译版 FlashAttention 与 CuTeDSL FP8 内核，性能接近完整水平。

### 2.2 路径对照表

| 用途 | Windows 路径 | WSL 路径 |
|---|---|---|
| 项目根目录 | `D:\Develop\Lumine2` | `/mnt/d/Develop/Lumine2` |
| 服务端目录 | `D:\Develop\Lumine2\server` | `/mnt/d/Develop/Lumine2/server` |
| 客户端目录 | `D:\Develop\Lumine2\client` | （仅 Windows 使用） |
| **模型目录（本文约定）** | `E:\models\Lumine2` | `/mnt/e/models/Lumine2` |
| WSL 发行版虚拟盘 | `D:\Develop\wsl\Ubuntu-24.04` | `/`（ext4，CUDA 工具链与 `.venv` 落在这里） |

> 在 WSL 中可用 `wslpath 'D:\Develop\Lumine2'` 把任意 Windows 路径转换为对应的 Linux 路径。

### 2.3 显存预算（16 GB 的核心约束）

| 占用方 | 显存 | 说明 |
|---|---|---|
| 服务端（`MAX_LEN=131072`，默认） | 13.1–13.6 GB | 官方数据，不含游戏与桌面 |
| 服务端（`MAX_LEN=32768`，**本机采用**） | 低于上表 | KV 缓存按 token 数分配，缩到 1/4 后服务端占用明显下降；以 `nvidia-smi` 实测为准 |
| 服务端（`KV_CACHE_DTYPE=bf16`） | 16.1 GB | ❌ **本机禁用**，单这一项就会占满显卡 |
| 游戏（1080p） | 约 3–6 GB | 视游戏与画质而定 |
| Windows 桌面与其他程序 | 0.5–2 GB | 浏览器、硬件加速等 |

本机的显存策略：

1. **启动服务端时务必带 `MAX_LEN=32768`。**
2. **先启动服务端，再开游戏。** 服务端启动阶段要把权重加载并量化为 FP8，需要一定显存余量；此时游戏尚未运行，显存最充裕。
3. **游戏画质调低一档**（阴影、抗锯齿、体积雾最吃显存），给服务端留余量。
4. **关闭其他占显存的程序。** 本机装有 LM Studio、ComfyUI、llama.cpp 等，运行前请确认它们没有加载模型。
5. 可选：`PINNED_EMBED_OFFLOAD=1` 把词嵌入放到内存中，官方说明可节省约 2 GB 显存（见 [4.3 节](#43-启动服务端)）。
6. 仍然不够时，可进一步降低 `--action-window-frames` / `--force-thinking-steps`（见 [8.1 节](#81-速度与能力的权衡)）。

---

## 3. 一次性准备

### 3.1 系统显示与鼠标设置（必做）

以下四项直接决定模型能否准确点击界面按钮，请在游玩前逐项确认。

| 设置项 | 当前值 | 目标值 | 操作 |
|---|---|---|---|
| Windows 显示缩放 | **150%** | **100%** | 设置 → 系统 → 屏幕 → 缩放，选 100%。或直接运行 `start ms-settings:display` |
| 游戏分辨率 | — | **1920×1080** | 在游戏内设置。全屏、无边框窗口或窗口化均可，但游戏画面区域必须是 1920×1080 |
| 提高指针精确度 | **开启** | **关闭** | 设置 → 蓝牙和其他设备 → 鼠标 → "提高指针精确度" 设为关。或直接运行 `start ms-settings:mouse` |
| 鼠标灵敏度 | — | 默认值 | Windows 与游戏内均使用默认灵敏度 |

验证是否生效（PowerShell）：

```powershell
# 以下两项都应输出 0（MouseSpeed 为 0 表示"提高指针精确度"已关闭）
reg query "HKCU\Control Panel\Mouse" /v MouseSpeed
reg query "HKCU\Control Panel\Mouse" /v MouseThreshold1
# 显示缩放：AppliedDPI 为 96（十六进制 0x60）表示 100%；本机当前为 0x90 = 144 = 150%
reg query "HKCU\Control Panel\Desktop\WindowMetrics" /v AppliedDPI
```

> 本机显示器是 2560×1440，改成 100% 缩放后桌面图标和文字会变小，这是正常现象。只在运行 Lumine 2 时需要 100%，平时可以改回 150%。
>
> **"提高指针精确度"最容易遗漏。** 它会根据鼠标移动速度改变指针位移，即使灵敏度为默认值，开启状态下模型也会在界面上"移动过头"而点不中按钮。

### 3.2 下载模型权重

两个可选模型，共用同一套服务端与客户端：

| 模型 | 说明 | 适合 |
|---|---|---|
| **Lumine2** | 技术报告使用的模型，评测最充分；通常用中文思考 | **推荐本机使用** |
| Lumine2-EN | 同一配方，英文数据比例更高；配合英文提示词与英文界面时用英文思考 | 英语用户 |

模型约 20 GB（以 Hugging Face 仓库页面显示为准），放到剩余空间最充裕的 E: 盘。在 **Windows PowerShell** 中执行（利用本机已有的 uv，无需额外安装）：

```powershell
New-Item -ItemType Directory -Force E:\models | Out-Null

# 国内网络建议使用镜像站加速；能直连 Hugging Face 的话可跳过这一行
$env:HF_ENDPOINT = "https://hf-mirror.com"

uvx --from "huggingface_hub[cli]" hf download LumineResearch/Lumine2 --local-dir E:\models\Lumine2
```

> 不想用 uv 的话，也可以用本机的 miniconda：`python -m pip install -U "huggingface_hub[cli]"`，然后执行 `hf download LumineResearch/Lumine2 --local-dir E:\models\Lumine2`。

**完成标志：**

```powershell
Test-Path E:\models\Lumine2\config.json      # 应为 True
Get-ChildItem E:\models\Lumine2\*.safetensors # 应列出若干权重文件
```

### 3.3 检查 WSL2 与 GPU 直通

在 **Windows PowerShell** 中执行：

```powershell
wsl --version                      # 查看 WSL 版本，建议不低于 2.x
wsl -l -v                          # Ubuntu-24.04 的 VERSION 应为 2，且名称旁有 *（默认发行版）
wsl -d Ubuntu-24.04 -- nvidia-smi  # 应显示 RTX 5070 Ti 的信息
```

**完成标志：** 第三条命令能在 WSL 内看到 `NVIDIA GeForce RTX 5070 Ti`。

> - 显卡驱动只装在 Windows 侧（本机 621.01 已满足），**切勿在 WSL 内安装 Linux 显卡驱动**。
> - 如果 `wsl -l -v` 显示 Ubuntu-24.04 的 VERSION 是 1，执行 `wsl --set-version Ubuntu-24.04 2` 转换。

---

## 4. 安装并启动服务端（WSL2）

### 4.1 安装

从开始菜单打开 **Ubuntu 24.04**，或在 PowerShell 中执行 `wsl -d Ubuntu-24.04` 进入，然后：

```bash
cd /mnt/d/Develop/Lumine2/server
bash install.sh --model-path /mnt/e/models/Lumine2
```

脚本会依次完成：检查 GPU → 安装编译工具与 CUDA Toolkit 13.0（需要输入 sudo 密码）→ 创建 Python 3.13 虚拟环境 `server/.venv` → 安装依赖并编译 FlashAttention / causal-conv1d → 检查 GPU 内核 → 保存模型路径。

> - **耗时：** 编译 FlashAttention 可能需要几十分钟，属正常现象，期间请保持终端开着。
> - **中断后重跑：** 脚本在任一步失败时立即停止，修复问题后重新执行同一条命令即可，不会删除已有环境。
> - **磁盘：** 这些依赖都落在 WSL 虚拟盘（D: 盘，剩余 58 GB），安装过程约占 10–15 GB。

**完成标志：** 终端显示 `Server installation complete`。

### 4.2 验证 GPU 内核（不需要启动服务）

```bash
cd /mnt/d/Develop/Lumine2/server
source .venv/bin/activate
python -m sash.check_install --smoke
```

**完成标志：** 命令正常退出，输出包含 `"gpu_smoke": "passed"`。

### 4.3 启动服务端

```bash
cd /mnt/d/Develop/Lumine2/server
MAX_LEN=32768 bash start.sh --idle-reset-secs 3600
```

参数说明：

| 参数 | 作用 | 本机取值 |
|---|---|---|
| `MAX_LEN` | KV 缓存容量（token 数），默认 131072 | **32768**（16 GB 显卡同卡共跑的官方建议） |
| `--idle-reset-secs` | 空闲多少秒后清空会话，默认仅 10 秒 | **3600**，避免中途切窗口导致上下文丢失 |
| `--reasoning`（默认） | Adaptive Thinking 模式，推荐用于游玩 | 保持默认，无需显式传入 |

显存仍然紧张时，可以追加官方提供的省显存开关：

```bash
MAX_LEN=32768 PINNED_EMBED_OFFLOAD=1 bash start.sh --idle-reset-secs 3600
```

**完成标志：** 终端出现 **`Uvicorn running on ...:8000`**。首次启动需要加载模型、量化并预热内核，耗时数分钟；请保持这个终端一直开着。

> - 看到中间的 `Model ready.` 还不算完成，要等到 `Uvicorn running` 的监听提示。
> - 服务端在 WSL 中监听 `0.0.0.0:8000` 是正常且必要的：WSL2 默认网络模式下，Windows 侧通过 localhost 转发访问服务，需要服务监听所有地址。**不要改成 127.0.0.1**，否则 Windows 侧可能连不上。

### 4.4 验证连接并记录显存基线

**在 WSL 终端**（新开一个 Ubuntu 窗口）：

```bash
curl --fail --silent --show-error http://127.0.0.1:8000/health
```

**在 Windows PowerShell：**

```powershell
Invoke-RestMethod http://localhost:8000/health
nvidia-smi --query-gpu=memory.used,memory.total --format=csv
```

**完成标志：** 两条健康检查都返回 JSON，包含 `"status": "ok"`、`"engine": "sash"`、`"reasoning": true`、`"max_len": 32768`。记下此时 `nvidia-smi` 显示的已用显存，这就是服务端单独运行的基线，游戏可用显存 = 16 GB − 该值。

---

## 5. 安装客户端（Windows）

在 **Windows PowerShell** 中执行：

```powershell
cd D:\Develop\Lumine2\client
powershell -ExecutionPolicy Bypass -File .\install.ps1
```

脚本使用本机已有的 uv 自动准备 Python 3.13，在 `client\.venv` 创建 Windows 虚拟环境并安装客户端。下载缓存保存在 `client\.install-cache`。**完成标志：** 显示帮助信息并最终出现 `Client installation complete`。

可选：把服务地址写入 `client\.env`，以后启动客户端就不必每次设置环境变量：

```powershell
Set-Content -Path .\.env -Value 'MODEL_API_URL=http://127.0.0.1:8000/v1/chat/completions'
```

验证客户端能连上服务端：

```powershell
Invoke-RestMethod http://localhost:8000/health
```

**完成标志：** 返回包含 `reasoning`、`action_window_frames` 等字段的服务配置。

---

## 6. 开始游玩

### 6.1 内置游戏与进程名

`--game` 对应 `client\prompts\games\` 下的提示词文件名（不含 `.txt`）。进程名用于自动聚焦游戏窗口，已内置在 `client\config.json` 中。

| 游戏 | 提示词名（`--game`） | 进程名 | 默认任务 |
|---|---|---|---|
| 原神（国服） | `genshin_impact_cn` | `YuanShen.exe` | 推进游戏主线剧情，逐步探索和解锁地图 |
| 原神（国际服） | `genshin_impact_en` | `GenshinImpact.exe` | Progress through the main storyline, exploring and unlocking the map |
| 赛博朋克 2077 | `cyberpunk_2077_cn` / `cyberpunk_2077_en` | `Cyberpunk2077.exe` | 推进游戏主线剧情 |
| 漫威蜘蛛侠 2 | `spider_man_2_cn` / `spider_man_2_en` | `Spider-Man2.exe` | 推进游戏主线剧情 |

进程名以任务管理器"详细信息"页里显示的 exe 名为准；如与实际不符，在 `client\config.json` 的对应 `games.<游戏>` 条目中修改 `process_name`。其他游戏的接入方式见 [8.3 节](#83-接入新游戏)。

### 6.2 每次游玩的标准顺序

1. **启动服务端**（游戏保持关闭）：在 Ubuntu 终端执行 [4.3 节](#43-启动服务端) 的命令，等待 `Uvicorn running on ...:8000`。
2. **打开游戏**，进入可操作场景（分辨率 1920×1080，缩放 100%，指针精确度已关闭）。
3. **启动客户端**（命令见 [6.3 节](#63-启动客户端)），在 5 秒倒计时内切回游戏窗口（配置了进程名时客户端会自动聚焦）。
4. **停止：** 随时按 **Ctrl+F12**（全局热键）或在客户端终端按 **Ctrl+C**。
5. **结束：** 在服务端终端按 **Ctrl+C** 释放显存。如果只是换一局，服务端可以一直开着。

### 6.3 启动客户端

以 **原神（国服）** 为例，在 **Windows PowerShell** 中执行：

```powershell
cd D:\Develop\Lumine2\client
$env:MODEL_API_URL = "http://127.0.0.1:8000/v1/chat/completions"

.\.venv\Scripts\python.exe run.py `
  --process-name "YuanShen.exe" `
  --game "genshin_impact_cn" `
  --instruction "推进游戏主线剧情" `
  --start-delay 5 `
  --max-steps 0 `
  --execution-data-path "execution_data/genshin_run1.jsonl"
```

**赛博朋克 2077** 只需替换三个参数：

```powershell
.\.venv\Scripts\python.exe run.py `
  --process-name "Cyberpunk2077.exe" `
  --game "cyberpunk_2077_cn" `
  --instruction "推进游戏主线剧情" `
  --start-delay 5 `
  --max-steps 0 `
  --execution-data-path "execution_data/cyberpunk2077_run1.jsonl"
```

| 参数 | 说明 |
|---|---|
| `--process-name` | 游戏进程名，用于自动聚焦窗口。游戏必须已经打开，否则启动时报找不到窗口 |
| `--game` | 选择 `client\prompts\games\` 中的提示词。省略则会列出所有游戏供交互选择 |
| `--instruction` | 任务指令。省略时使用 `config.json` 中的默认指令 |
| `--start-delay` | 启动后等待几秒再开始控制，默认 5 |
| `--max-steps` | 最多推理步数；`0` 表示一直运行到手动停止 |
| `--execution-data-path` | 本次运行日志文件。**每局换一个新文件名**，同名文件会追加写入 |
| `--user-mouse-pause-ms` | 可选，推荐 `750`：检测到你本人移动或点击鼠标时暂停代理 750 ms，方便随时人工接管 |

**完成标志：** 终端打印出实际使用的任务指令、提示词文件和日志路径，随后游戏开始执行动作并逐步输出日志。

### 6.4 运行中的行为

- 失去窗口焦点时，客户端会松开所有按键并暂停输入；**10 秒内切回游戏即继续**，超时则退出。
- 遇到网络抖动、服务端繁忙或动作格式错误时会自动退避重试；连续 5 次无效动作后自动重置服务端上下文并恢复。
- 格式不合法的动作不会被执行，不会出现"执行一半"的情况。
- 客户端会根据服务端的 `/health` 自动匹配 Adaptive Thinking 或 Instant 模式，无需手动指定。

### 6.5 建议先做一次短测

正式长时间运行前，建议先跑 50 步验证整条链路（截屏 → 推理 → 键鼠注入）正常：

```powershell
.\.venv\Scripts\python.exe run.py `
  --process-name "YuanShen.exe" --game "genshin_impact_cn" `
  --max-steps 50 --execution-data-path "execution_data/genshin_smoke.jsonl"
```

短测期间观察两点：客户端终端里每步的耗时是否稳定在 200 ms 左右；`nvidia-smi` 显示的显存是否仍有余量。

### 6.6 日志

| 文件 | 位置 | 内容 |
|---|---|---|
| 运行日志 | `client\execution_data\<名称>.jsonl` | 每一步的输入画面、模型思考、执行的键鼠动作与耗时 |
| 服务配置记录 | `client\execution_data\<名称>.server.jsonl` | 本次运行对应的服务端参数 |
| 服务端日志 | `server\server.jsonl` | 服务端结构化日志（追加写入） |

日志目录由客户端自动创建。长时间运行会累积较大的日志文件，不需要时可直接删除。

---

## 7. 日常使用速查

```powershell
# ───── ① 启动服务端（Ubuntu 24.04 终端，游戏关闭状态下）─────
cd /mnt/d/Develop/Lumine2/server
MAX_LEN=32768 bash start.sh --idle-reset-secs 3600
#   等待：Uvicorn running on ...:8000

# ───── ② 打开游戏，进入可操作场景（1080p / 缩放 100%）─────

# ───── ③ 启动客户端（Windows PowerShell，client 目录）─────
cd D:\Develop\Lumine2\client
$env:MODEL_API_URL = "http://127.0.0.1:8000/v1/chat/completions"
.\.venv\Scripts\python.exe run.py --process-name "YuanShen.exe" --game "genshin_impact_cn" --execution-data-path "execution_data/genshin_run2.jsonl"
#   5 秒内切回游戏窗口

# ───── ④ 停止 ─────
#   停止客户端：Ctrl+F12（任意位置）或客户端终端 Ctrl+C
#   关闭服务端：服务端终端 Ctrl+C（释放显存）
```

---

## 8. 进阶配置

### 8.1 速度与能力的权衡

Adaptive Thinking 模式默认保留 15 轮思考历史与 120 帧近期画面（约 24 秒）。如果本机推理速度不理想或显存仍吃紧，可以缩短上下文，代价是长程记忆和游戏能力下降：

```bash
MAX_LEN=32768 bash start.sh --idle-reset-secs 3600 --action-window-frames 90 --force-thinking-steps 90
```

| 参数 | 默认 | 效果 |
|---|---|---|
| `--action-window-frames N` | 120 | 上下文中保留的近期帧数（含当前帧） |
| `--force-thinking-steps N` | 120 | 连续 N−1 步未思考时强制思考一次；两者相等时窗口按锯齿式重置 |
| `--reasoning-history-rounds N` | 15 | 保留的思考轮数 |

### 8.2 采样参数

思考与动作的温度、top-p 均可通过启动参数调节，默认值为：

```bash
MAX_LEN=32768 bash start.sh --idle-reset-secs 3600 \
  --reasoning-temperature 1.0 --reasoning-top-p 0.95 \
  --action-temperature 1.0 --action-top-p 0.99
```

### 8.3 接入新游戏

1. 复制 `client\prompts\games\` 中任意一个文件，命名为 `<游戏名>_cn.txt`（或 `_en.txt`）。
2. 修改其中的按键说明与玩法介绍，按键名须使用[动作词表](../README.zh-CN.md#action-space)中的名称（如 `W`、`Shift`、`LB`、`Space`）。
3. 在 `client\config.json` 的 `games` 中新增同名条目，填写 `process_name` 和 `instruction`。
4. 启动时用 `--game <游戏名>` 选择。

提示词语言应与游戏界面语言一致。也可以随时修改内置游戏的提示词，补充游戏知识或策略来引导模型行为。

### 8.4 其他常用客户端参数

| 参数 | 说明 |
|---|---|
| `--monitor-index N` | 游戏所在显示器编号，从 1 开始。本机为单显示器，无需设置 |
| `--frame-size WxH` | 模型输入的最大分辨率，默认 `1280x720`，一般无需修改 |
| `--no-crop-window` | 截取整个显示器而不是游戏窗口区域，一般无需开启 |
| `--config PATH` | 指定其他配置文件 |

### 8.5 WSL2 资源

本机没有 `.wslconfig`，WSL2 默认最多使用 50% 内存（约 32 GB），对服务端足够，无需调整。如需限制，可创建 `%USERPROFILE%\.wslconfig`，在 `[wsl2]` 下写入 `memory=24GB`，然后执行 `wsl --shutdown` 重启生效。

---

## 9. 备选方案：在原生 Windows 上运行服务端

RTX 50 系也可以不依赖 WSL2，直接在 Windows 上运行服务端（免编译，速度与 WSL2 方案相当）。官方说明该方案尚未在各型号机器上充分测试，**建议在 WSL2 方案遇到无法解决的问题时再切换**。本机已有 uv 与 Python 3.13.5，满足条件。

在 **Windows PowerShell** 中执行：

```powershell
cd D:\Develop\Lumine2\server

# 首次安装：创建 .venv-windows，安装依赖并检查 GPU 内核，保存模型路径
powershell -ExecutionPolicy Bypass -File .\install.ps1 -ModelPath "E:\models\Lumine2"

# 启动服务端（仅监听本机；16 GB 显卡必须设置 MAX_LEN）
$env:MAX_LEN = "32768"
powershell -ExecutionPolicy Bypass -File .\start.ps1 -ServerHost 127.0.0.1 --idle-reset-secs 3600
```

**完成标志：** 首次启动会编译并缓存内核（约 1 分钟），之后出现 `Uvicorn running on ...:8000`。验证：

```powershell
curl.exe --fail http://127.0.0.1:8000/health
```

后续启动只需执行 `$env:MAX_LEN = "32768"` 与 `start.ps1` 那一行。客户端的连接地址不变（`http://127.0.0.1:8000`），第 5、6 节的步骤完全相同。

> 本机没有 `py` 启动器，因此不要使用官方文档中 `py -3.13 -m venv ...` 的手动安装命令，改用上面的脚本即可。

---

## 10. 故障排查

| 现象 | 可能原因 | 处理 |
|---|---|---|
| 服务端启动时报 CUDA out of memory | 其他程序占用显存，或未设置 `MAX_LEN` | 关闭 LM Studio、ComfyUI 等占用显存的程序；确认命令以 `MAX_LEN=32768` 开头；可追加 `PINNED_EMBED_OFFLOAD=1`；仍不够则改用 `MAX_LEN=16384` |
| 游戏运行一段时间后服务端报显存不足 | 游戏与服务端共用 16 GB，余量不足 | 降低游戏画质与分辨率；缩短 `--action-window-frames`；确保游戏在服务端就绪后再启动 |
| Windows 侧访问 `http://localhost:8000/health` 失败，但 WSL 内正常 | WSL2 的 localhost 转发异常，或服务端被改成了 `--host 127.0.0.1` | 服务端保持默认 `0.0.0.0`；在 WSL 中执行 `wsl hostname -I` 获取 IP，改用 `http://<该IP>:8000/health` 测试；检查 `%USERPROFILE%\.wslconfig` 中的网络设置 |
| 服务端和客户端都连不上 | 服务端尚未就绪或已退出 | 确认服务端终端已出现 `Uvicorn running on ...:8000` 且仍在运行；首次启动需等待数分钟 |
| 客户端启动报找不到游戏窗口 | 游戏未打开，或进程名不对 | 先打开游戏再启动客户端；在任务管理器"详细信息"中核对 exe 名，修正 `--process-name` 或 `config.json` |
| 游戏没有被自动操作 | 窗口未获得焦点 | 在倒计时内手动切到游戏窗口；失去焦点后 10 秒内切回即可继续 |
| 模型在开放世界表现正常，但点不准菜单按钮 | 缩放不是 100%、分辨率不是 1080p、"提高指针精确度"未关闭 | 逐项核对 [3.1 节](#31-系统显示与鼠标设置必做)，特别是"提高指针精确度" |
| 中途切换窗口后模型"失忆" | 未设置 `--idle-reset-secs`，默认 10 秒空闲即重置 | 启动时带 `--idle-reset-secs 3600` |
| 第一局前几步明显偏慢 | 内核即时编译 | 等待预热完成；正常情况预热在启动阶段完成 |
| `install.sh` 在编译阶段失败 | 编译工具或 CUDA Toolkit 缺失、网络中断 | 确认 WSL 为 Ubuntu 24.04 且可联网，重新执行安装命令；或改用第 9 节的原生 Windows 方案 |
| 模型加载很慢 | 模型放在 `/mnt/e`（跨系统读取） | 属于启动阶段的一次性开销；若 D: 盘空间允许，可把模型移入 WSL 内（如 `~/models/Lumine2`）并相应修改 `--model-path` |
| 执行 `wsl --shutdown` 后 Docker Desktop 停止 | 两者共用 WSL2 虚拟机 | 正常现象，重新打开 Docker Desktop 即可 |
| D: 盘空间持续减少 | WSL 虚拟盘只增长不自动收缩 | 定期清理 `server/.install-cache`；需要回收空间时用 `wsl --manage Ubuntu-24.04 --set-sparse true` 或磁盘压缩 |

---

## 11. 安全与合规

- **人工值守。** Lumine 2 通过操作系统级键鼠事件操控，动作并不局限于游戏窗口，误操作可能影响桌面上的其他程序。请在运行期间全程值守，随时准备按 **Ctrl+F12** 中断；可加 `--user-mouse-pause-ms 750`，移动鼠标即可暂停代理。官方建议在隔离环境或专用测试机中使用。
- **网络暴露。** 服务端没有鉴权。WSL2 默认网络模式下，`0.0.0.0:8000` 只对本机开放；若 `.wslconfig` 启用了 `networkingMode=mirrored`，则端口会对局域网开放，需要用防火墙限制来源。
- **合规使用。** 仅用于研究、单机体验、自动化测试等场景；请勿用于在线多人游戏作弊或违反游戏服务条款的自动化行为。
- **账号安全。** 建议使用专门的游戏账号进行测试，不要在有重要存档的账号上首次尝试。

---

## 附录：参考文档

| 文档 | 内容 |
|---|---|
| [README.zh-CN.md](../README.zh-CN.md) | 项目总览、输出格式、动作空间、FAQ |
| [服务端安装指南](../server/docs/INSTALL.zh-CN.md) | 环境要求、显存说明、原生 Windows 安装、深度验证 |
| [服务端配置附录](../server/docs/CONFIGURATION.zh-CN.md) | 全部环境变量与命令行参数 |
| [服务端架构](../server/docs/ARCHITECTURE.zh-CN.md) | SASH 记忆机制与推理引擎实现 |
| [服务端 API](../server/docs/API.zh-CN.md) | 请求与响应格式，自定义客户端接入 |
| [客户端安装指南](../client/docs/INSTALL.zh-CN.md) | 连接、运行、停止与日志 |
| [客户端配置附录](../client/docs/CONFIGURATION.zh-CN.md) | 连接变量、`config.json` 字段、命令行参数、提示词 |
| [Hugging Face 模型页](https://huggingface.co/LumineResearch/Lumine2) | 模型权重下载 |
| [技术报告](https://arxiv.org/abs/2612.02332) | 论文 |
