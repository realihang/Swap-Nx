<div align="center">

# Swap-Nx

**SSH Proxy, Gateway & Port Mapping Toolkit for Multi-Server Linux Clusters**

[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)
[![Shell](https://img.shields.io/badge/Shell-Bash-green.svg)](https://www.gnu.org/software/bash/)
[![Platform](https://img.shields.io/badge/Platform-Linux-blue.svg)](https://github.com/realihang/Swap-Nx)

</div>

---

<p align="center">
  <a href="#english">English</a> &nbsp;|&nbsp;
  <a href="#中文">中文</a> &nbsp;|&nbsp;
  <a href="#changelog">Changelog</a>
</p>

---

<a id="english"></a>

## English

### What is Swap-Nx?

**Swap-Nx** is a Bash toolkit for researchers and developers working across **multiple remote Linux servers via SSH**. It provides:

- **Proxy tunnels** — SSH reverse proxy via your local PC (for GFW bypass)
- **Gateway mode** — designate one server as a jump host that provides internet access to other servers in the same LAN (no PC relay needed)
- **Port mapping** — on-demand SSH `-L` forwarding for TensorBoard / WebUI / Jupyter
- **Structured dashboard** — color-coded system overview with GPU, network traffic, and proxy status

One command per task. Zero external dependencies beyond SSH + Python 3.

### Topology

```
┌─────────────────────────────────────────────────────┐
│  nxpon (reverse proxy via PC)                       │
│                                                     │
│  Internet ←── PC (Clash/V2Ray) ←── SSH -R ──→ Server│
│                          :7890           :1080      │
│                                                     │
├─────────────────────────────────────────────────────┤
│  nxgon (gateway via jump host)                      │
│                                                     │
│  Internet ←── Gateway ←── SSH -L ──→ Client         │
│              :9999 SOCKS5    :9998                  │
│              :8998 HTTP                             │
│                                                     │
├─────────────────────────────────────────────────────┤
│  nxmon (port mapping)                               │
│                                                     │
│  Local PC (Browser) ←── SSH -L ──→ Remote Server    │
│  localhost:8888                    :8888 (Jupyter)  │
│  localhost:6006                    :6006 (TensorBd) │
│  localhost:7860                    :7860 (WebUI)    │
└─────────────────────────────────────────────────────┘
```

### Quick Start

#### 1. Install

```bash
git clone https://github.com/realihang/Swap-Nx.git
mkdir -p ~/.script
cp Swap-Nx/nxpromap.sh Swap-Nx/nxinit.sh ~/.script/
bash ~/.script/nxinit.sh       # interactive setup wizard
echo 'source ~/.script/nxpromap.sh' >> ~/.bashrc
source ~/.bashrc
```

The wizard (`nxinit.sh`) guides you through SSH username, proxy address/port, candidate tunnel ports, TTL duration, gateway ports, and server list with roles (0=gateway, 1=client).

#### 2. Start a Proxy Tunnel (via your PC)

```bash
nxpon         # SSH -R tunnel from PC → server, multi-port auto-scan, 60 s auto-wait
nxpoff        # stop proxy tunnel, restore env
```

#### 3. Start a Gateway (jump host)

**On the gateway machine** (has internet access):

```bash
nxgon         # starts SOCKS5 (:9999) + HTTP (:8998) proxy; embedded HTTP→SOCKS5 converter
```

**On client machines** (no internet, same LAN):

```bash
nxgon http     # HTTP proxy (npm/npx compatible)
nxgon socks5h  # SOCKS5 (curl/pip/conda)
nxgoff         # stop gateway tunnel
```

#### 4. Map a Port

```bash
nxmon 8888           # map remote :8888 → local :8888, prints ssh -L command
nxmon 8888 9999 4h   # map to local :9999, auto-stop after 4 h
nxmoff               # clear mapping record
```

Run the printed `ssh -N -L ...` command on your **local PC**, then open `http://localhost:8888` in your browser. The command is auto-pushed to your clipboard via **OSC 52** (iTerm2, WezTerm, tmux ≥ 3.2).

### Command Reference

| Command | Description |
|---------|-------------|
| `nxpon [ttl]` | Start reverse proxy tunnel (SSH -R from PC → server) |
| `nxpoff` | Stop proxy tunnel, restore original env |
| `nxgon [mode] [ttl]` | Start gateway on jump host, or connect as client |
| `nxgoff` | Stop gateway tunnel, kill converter, clean env |
| `nxmon <rport> [lport] [ttl]` | Register port mapping, print `ssh -L` command (OSC 52 clipboard) |
| `nxmoff` | Clear mapping record and kill tunnel |
| `nxstatus [-w]` | Full dashboard: System, GPU, Proxy/Map/Gateway, Tools, Network; `-w` for live refresh |
| `nxedit` | Interactive `nx_info.json` editor with type validation |
| `nxhelp` | Print command reference table |
| `nxrun [mode] <cmd>` | Run a single command under proxy, auto-restore after |

**Protocol modes:** `socks5h` (remote DNS) and `http` — switchable per command.  
**TTL auto-stop:** all tunnels auto-terminate after configurable hours (default 12 h). Override per command: `nxpon 30m`, `nxgon 4`, `nxmon a` (unlimited).  
**HTTP compatibility:** an embedded Python HTTP→SOCKS5 converter runs on the gateway (stdlib only, zero deps) so tools like `npm`/`npx` work out of the box.

### Configuration (`nx_info.json`)

Edit interactively with `nxedit`, or hand-edit the JSON directly.

| Field | Type | Description |
|-------|------|-------------|
| `NX_SSH_USER` | string | SSH username |
| `NX_LOCAL_PROXY_HOST` | string | PC proxy address (for nxpon) |
| `NX_LOCAL_PROXY_PORT` | number | PC proxy port |
| `NX_PROXY_PORTS` | [int] | Candidate reverse-tunnel ports |
| `NX_TEST_URL` | string | Connectivity check URL |
| `NX_DEFAULT_TTL_HOURS` | number | Default tunnel auto-stop (hours) |
| `NX_GATEWAY_SOCKS_PORT` | number | Gateway SOCKS5 listen port |
| `NX_GATEWAY_HTTP_PORT` | number | HTTP→SOCKS5 converter port |
| `NX_GATEWAY_CLIENT_PORTS` | [int] | Client-side forwarding ports |
| `NX_GATEWAY_TEST_URL` | string | Connectivity check URL (nxgon) |
| `NX_SERVER_SSH_PORTS` | object | `{hostname: ["IP:port", role]}` — role: 0=gateway, 1=client |

### Dashboard Preview (`nxstatus`)

```
  System Information              Compute Environment
---------------------------------------------------------
  ❯ user@gpu-server              ◆ Python: 3.11.15
    OS:    Ubuntu 20.04.6 LTS    ◆ Conda:  mlevolve
    IP:    192.168.252.112       ◆ CUDA:   12.4
    RAM:   366044/2128398 MB
    Disk:  238T/307T (Home)

  GPU Status
---------------------------------------------------------
  ❯ [0] NVIDIA H200
    Mem:  1/ 143771 MB      | Util:  0%   | Temp:  30°C

  Network & Proxy
---------------------------------------------------------
  ✔ Proxy:     ACTIVE (http://127.0.0.1:1081)
  - Port Map:  OFF    (Not set)
  ✔ Gateway:   VIA jump-host (:9998 → Internet)

  Available Tools
---------------------------------------------------------
  ✔ ss      ✔ curl    ✔ ssh     ✔ git     ✗ docker  ✔ htop    ✔ vim     ✔ tmux

  Network Traffic  (eth0)
---------------------------------------------------------
  ↑ Upload:    [██████████------------------------------]  27.4 KB/s
  ↓ Download:  [█████████-------------------------------]  23.6 KB/s
```

### Requirements

- Bash ≥ 4.0
- `python3`
- `curl`, `ss` (from `iproute2`)
- `ssh` (OpenSSH)
- *(Optional)* `nvidia-smi` for GPU info

---

<a id="中文"></a>

## 中文

### 这是什么？

**Swap-Nx** 是一个面向**跨多台远程 Linux 服务器**工作的研究员和开发者的 Bash 工具包，提供：

- **代理隧道** — 通过本地 PC 建立 SSH 反向代理（用于翻墙）
- **跳板网关** — 指定一台能上网的机器作为跳板，同局域网内其他机器通过它访问外网（无需 PC 中转）
- **端口映射** — 一键生成 SSH `-L` 命令（TensorBoard / WebUI / Jupyter）
- **结构化面板** — 彩色表格展示系统、GPU、网络流量、代理状态

一个命令一个任务。除 SSH + Python 3 外零外部依赖。

### 网络拓扑

```
┌─────────────────────────────────────────────────────┐
│  nxpon（PC 反向代理）                                │
│                                                     │
│  互联网 ←── PC (Clash/V2Ray) ←── SSH -R ──→ 服务器   │
│                   :7890                 :1080       │
│                                                     │
├─────────────────────────────────────────────────────┤
│  nxgon（跳板网关）                                   │
│                                                     │
│  互联网 ←── 跳板机 ←── SSH -L ──→ 客户端              │
│            :9999 SOCKS5   :9998                     │
│            :8998 HTTP                               │
│                                                     │
├─────────────────────────────────────────────────────┤
│  nxmon（端口映射）                                   │
│                                                     │
│  本地 PC (浏览器) ←── SSH -L ──→ 远程服务器           │
│  localhost:8888                   :8888 (Jupyter)   │
│  localhost:6006                   :6006 (TensorBd)  │
│  localhost:7860                   :7860 (WebUI)     │
└─────────────────────────────────────────────────────┘
```

### 快速上手

#### 1. 安装

```bash
git clone https://github.com/realihang/Swap-Nx.git
mkdir -p ~/.script
cp Swap-Nx/nxpromap.sh Swap-Nx/nxinit.sh ~/.script/
bash ~/.script/nxinit.sh       # 交互式配置向导
echo 'source ~/.script/nxpromap.sh' >> ~/.bashrc
source ~/.bashrc
```

向导 (`nxinit.sh`) 会引导你填写 SSH 用户名、代理地址/端口、候选隧道端口、TTL 默认时长、网关端口以及服务器列表（含角色：0=跳板机，1=客户端）。

#### 2. 启动代理隧道（通过 PC）

```bash
nxpon         # SSH -R 隧道从 PC → 服务器，多端口自动扫描，60 s 自动等待
nxpoff        # 关闭代理隧道，恢复环境变量
```

#### 3. 启动跳板网关

**在跳板机上**（能上外网）：

```bash
nxgon         # 启动 SOCKS5 (:9999) + HTTP (:8998) 代理，内置 HTTP→SOCKS5 转换器
```

**在客户端机器上**（不能上外网，同局域网）：

```bash
nxgon http     # HTTP 代理（兼容 npm/npx）
nxgon socks5h  # SOCKS5（兼容 curl/pip/conda）
nxgoff         # 关闭网关隧道
```

#### 4. 映射端口

```bash
nxmon 8888           # 将远程 :8888 映射到本地 :8888，输出 ssh -L 命令
nxmon 8888 9999 4h   # 映射到本地 :9999，4 小时后自动关闭
nxmoff               # 清除映射记录
```

将输出的 `ssh -N -L ...` 命令复制到**本地 PC** 执行，然后在浏览器打开 `http://localhost:8888` 即可。命令会通过 **OSC 52** 自动推送到剪贴板（兼容 iTerm2、WezTerm、tmux ≥ 3.2）。

### 命令参考

| 命令 | 说明 |
|------|------|
| `nxpon [ttl]` | 启动反向代理隧道（SSH -R 从 PC → 服务器） |
| `nxpoff` | 关闭代理隧道，恢复环境变量 |
| `nxgon [mode] [ttl]` | 在跳板机启动网关，或在客户端接入 |
| `nxgoff` | 关闭网关隧道，终止转换器，清理环境 |
| `nxmon <远程端口> [本地端口] [ttl]` | 注册端口映射，输出 `ssh -L` 命令（OSC 52 剪贴板） |
| `nxmoff` | 清除映射记录并终止隧道 |
| `nxstatus [-w]` | 完整面板：系统、GPU、代理/映射/网关、工具、网络流量；`-w` 实时刷新 |
| `nxedit` | 交互式 `nx_info.json` 编辑器，带类型校验 |
| `nxhelp` | 打印命令参考表 |
| `nxrun [mode] <命令>` | 在代理下执行单条命令，完成后自动恢复 |

**协议模式：** `socks5h`（远端 DNS）和 `http`，每个命令可独立切换。  
**TTL 自动关闭：** 所有隧道到达设定时长后自动终止（默认 12 h）。手动覆盖：`nxpon 30m`、`nxgon 4`、`nxmon a`（不限时）。  
**HTTP 兼容：** 网关内嵌 Python HTTP→SOCKS5 转换器（仅用标准库，零依赖），让 `npm`/`npx` 等工具开箱即用。

### 配置文件（`nx_info.json`）

使用 `nxedit` 交互式编辑，也可以直接修改 JSON。

| 字段 | 类型 | 说明 |
|------|------|------|
| `NX_SSH_USER` | 字符串 | SSH 用户名 |
| `NX_LOCAL_PROXY_HOST` | 字符串 | PC 代理地址（nxpon 用） |
| `NX_LOCAL_PROXY_PORT` | 数字 | PC 代理端口 |
| `NX_PROXY_PORTS` | 数组 | 候选反向隧道端口列表 |
| `NX_TEST_URL` | 字符串 | 连通性检测 URL |
| `NX_DEFAULT_TTL_HOURS` | 数字 | 默认隧道自动关闭时间（小时） |
| `NX_GATEWAY_SOCKS_PORT` | 数字 | 网关 SOCKS5 监听端口 |
| `NX_GATEWAY_HTTP_PORT` | 数字 | HTTP→SOCKS5 转换器端口 |
| `NX_GATEWAY_CLIENT_PORTS` | 数组 | 客户端转发候选端口列表 |
| `NX_GATEWAY_TEST_URL` | 字符串 | 连通性检测 URL（nxgon 用） |
| `NX_SERVER_SSH_PORTS` | 对象 | `{主机名: ["IP:端口", 角色]}` — 0=跳板机，1=客户端 |

### 面板预览（`nxstatus`）

```
  System Information              Compute Environment
---------------------------------------------------------
  ❯ user@gpu-server              ◆ Python: 3.11.15
    OS:    Ubuntu 20.04.6 LTS    ◆ Conda:  mlevolve
    IP:    192.168.252.112       ◆ CUDA:   12.4
    RAM:   366044/2128398 MB
    Disk:  238T/307T (Home)

  GPU Status
---------------------------------------------------------
  ❯ [0] NVIDIA H200
    Mem:  1/ 143771 MB      | Util:  0%   | Temp:  30°C

  Network & Proxy
---------------------------------------------------------
  ✔ Proxy:     ACTIVE (http://127.0.0.1:1081)
  - Port Map:  OFF    (Not set)
  ✔ Gateway:   VIA jump-host (:9998 → Internet)

  Available Tools
---------------------------------------------------------
  ✔ ss      ✔ curl    ✔ ssh     ✔ git     ✗ docker  ✔ htop    ✔ vim     ✔ tmux

  Network Traffic  (eth0)
---------------------------------------------------------
  ↑ Upload:    [██████████------------------------------]  27.4 KB/s
  ↓ Download:  [█████████-------------------------------]  23.6 KB/s
```

### 环境要求

- Bash ≥ 4.0
- `python3`
- `curl`、`ss`（来自 `iproute2`）
- `ssh`（OpenSSH）
- *（可选）* `nvidia-smi`，用于 GPU 信息展示

---

<a id="changelog"></a>

## Changelog

### v2.0.0 — 2026-07-30 : Project Rename & Gateway Architecture

- **Project renamed**: NXProMap → **Swap-Nx**
- **Gateway/jump-host mode** (`nxgon` / `nxgoff`): designate one server as internet gateway for others in the same LAN
  - Gateway: starts SOCKS5 (`ssh -D`) + embedded Python HTTP→SOCKS5 converter (zero-dependency, stdlib only)
  - Client: auto-discovers gateway, establishes SSH `-L` forwarding with correct target port
  - Supports `http` (default, npm/npx compatible) and `socks5h` (curl/pip/conda) modes
- **TTL auto-stop**: all tunnels (nxpon, nxgon, nxmon) auto-terminate after configurable duration
  - Default 12 h, stored in `NX_DEFAULT_TTL_HOURS`
  - Manual override: `nxpon 30m`, `nxgon 4`, `nxmon a` (unlimited)
- **Server roles**: `NX_SERVER_SSH_PORTS` now uses `["IP:port", role]` array format — role 0=gateway, 1=client
- **nxedit fully rewritten**: interactive menu-driven editor for ALL `nx_info.json` fields
  - Simple fields (string/number/port/url) with type validation
  - Array editors (add/delete/set-all ports)
  - SSH server editor (add/delete/edit with role selection)
- **nxinfo → nxstatus**: renamed for clarity
- **nxpon/nxgon coexistence**: fixed mutual blocking — both can be active simultaneously
- **Job control noise suppression**: eliminated `[1] PID` spam from background spawns
- **nxinit.sh updated**: now covers gateway ports, TTL, and server roles during first-run wizard
- **nx_info.json**: added `NX_DEFAULT_TTL_HOURS`, `NX_GATEWAY_SOCKS_PORT`, `NX_GATEWAY_HTTP_PORT`, `NX_GATEWAY_CLIENT_PORTS`, `NX_GATEWAY_TEST_URL`

### v1.2.0 — 2026-04-12

- `nxinfo -w / --watch`: live auto-refresh mode (every 2 s, Ctrl+C to exit, alternate screen)
- New real-time network traffic section — upload/download speed bars via `/proc/net/dev`
- Script UI fully switched to English (removed bilingual Chinese runtime messages)
- Removed top-level bilingual comment header; script is now minimal and comment-free

### v1.1.0 — 2026-04-08

- Added `nxinit.sh` — interactive first-run wizard that generates `nx_info.json` (replaces manual config editing)
- Added `nxedit` command — add / remove `NX_SERVER_SSH_PORTS` entries without touching JSON
- `nxpon` now auto-waits up to 60 s for a tunnel to come online when none is found
- `nx_info.json` added to `.gitignore` to prevent accidental credential leaks

### v1.0.0 — 2026-03-27

- Initial public release (successor to `lh-proxy-helper / nx_proxy.sh`)
- Multi-port proxy scanning via `NX_PROXY_PORTS` array
- SSH tunnel process lifecycle management (`_find_ssh_tunnels`, `_kill_ssh_tunnel`)
- OSC 52 clipboard integration in `_nx_hint_cmd`
- Structured 5-block table dashboard in `nxinfo` (System / Compute / GPU / Proxy / Tools)
- Port validation in `nxmon` (range check 1–65535)
- Improved `nxrun` with `INT`/`TERM` signal trap handling
- Comprehensive bilingual comment header (EN + 中文)
