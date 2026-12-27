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

Use **Swap-Nx** on a Linux server to open a remote notebook in your browser, share a proxy over SSH or check GPU and network status with `nxstatus`. The examples below use a private lab network.

| I want to… | Run on the server | Next step |
|---|---|---|
| Open Jupyter on a laptop | `nxmon 8888 9999 4h` | Run the printed SSH command on the laptop |
| Use a proxy already running on the laptop | `nxpon http 30m` | Start the suggested reverse forward on the laptop |
| Use a gateway in the lab | `nxgon` on the gateway | Run `nxgon http` on the client |

### Where the traffic goes

```mermaid
flowchart LR
    browser["Laptop browser<br/>127.0.0.1:9999"] -->|"nxmon · SSH -L"| notebook["Server<br/>Jupyter :8888"]
    shell["Server shell<br/>127.0.0.1:1080"] -->|"nxpon · SSH -R"| proxy["Laptop proxy<br/>127.0.0.1:7890"]
    client["Lab client<br/>127.0.0.1:9998"] -->|"nxgon · SSH -L"| gateway["Lab gateway<br/>HTTP :8998 or SOCKS5 :9999"]
```

Each row is independent. Arrows show the request path. All three examples request loopback listeners.

### Quick start

#### 1. Install on the server

Use Bash 4+, Python 3.6+, OpenSSH, `curl`, `ss` (iproute2) and GNU coreutils, including `timeout`. GPU details require `nvidia-smi`.

```bash
git clone https://github.com/realihang/Swap-Nx.git
mkdir -p ~/.script
cp Swap-Nx/{swapnx.sh,nxinit.sh} ~/.script/
bash ~/.script/nxinit.sh
source ~/.script/swapnx.sh
nxhelp
```

Enter the name from `hostname`, the SSH address reachable from your laptop and the SSH port. Set role `1` for a client, `0` for a gateway. The wizard writes `~/.script/nx_info.json`. Keep this file private. Add `source ~/.script/swapnx.sh` once to `~/.bashrc` if you want automatic loading.

#### 2. Open Jupyter

On the server, with Jupyter already listening on port 8888, run `nxmon 8888 9999 4h`. Swap-Nx prints a command and requests clipboard access via OSC 52. Check the address before pasting it into your **laptop terminal**. For example, a user named `analyst` on `192.0.2.2:2200` would see the following.

```bash
ssh -o ExitOnForwardFailure=yes -p 2200 -L 127.0.0.1:9999:127.0.0.1:8888 -T analyst@192.0.2.2 sleep 14400
```

Open [http://127.0.0.1:9999](http://127.0.0.1:9999) and sign in to Jupyter. Press **Ctrl+C** on the laptop to close SSH early. Use `nxmoff` on the server to clear the dashboard entry.

#### 3. Connect a proxy

- **From a laptop** — start your local proxy, then run `nxpon http 30m` on the server. If prompted, run the printed SSH command on the laptop within 60 seconds. Use `nxpon socks5h` for a SOCKS5 proxy with remote DNS.
- **Through a gateway** — configure both machines in the wizard. Verify host keys and set up key login first. On the gateway, `ssh -o BatchMode=yes localhost true` must succeed. On the client, verify the same command with the gateway address and configured user and port. Run `nxgon` on the gateway, then `nxgon http` or `nxgon socks5h` on the client.

The gateway uses your existing SSH configuration and requires verified host keys. It leaves keys and `authorized_keys` untouched. The built-in HTTP converter handles HTTPS via CONNECT. Keep any shared server restricted to trusted users because local users can reach loopback services.

### Command Reference

| Command | Description |
|---------|-------------|
| `nxpon [mode] [ttl]` | Use a reverse forward started on your PC |
| `nxpoff` | Restore the previous proxy settings |
| `nxgon [mode] [ttl]` | Start gateway on jump host, or connect as client |
| `nxgoff` | Stop gateway tunnel, kill converter, clean env |
| `nxmon <rport> [lport] [ttl]` | Register port mapping, print `ssh -L` command (OSC 52 clipboard) |
| `nxmoff` | Clear the server-side mapping record |
| `nxstatus [-w]` | Full dashboard: System, GPU, Proxy/Map/Gateway, Tools, Network; `-w` for live refresh |
| `nxedit` | Interactive `nx_info.json` editor with type validation |
| `nxhelp` | Print command reference table |
| `nxrun [mode] <cmd>` | Run one command in a subshell, reusing the active proxy protocol by default |

**Lifetime (TTL)** defaults to 12 hours. Use `30m`, `4h`, `600s` or `a` for unlimited, e.g. `nxmon 8888 a`. Timed PC commands use `sleep` on the server. For forwarding-only accounts, use `a` and stop SSH manually. Reusing an existing forward with `nxpon` leaves its lifetime unchanged. Run `nxpoff`, `nxmoff` or `nxgoff` after expiry to clear shell state.

### Configuration (`nx_info.json`)

Use `nxedit` or edit the file directly. Press `r` in `nxedit` or source `swapnx.sh` again to apply changes.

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
    IP:    192.0.2.2             ◆ CUDA:   12.4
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

### Offline checks

From the repository root, run `bash tests/offline.sh`. The tests isolate the home directory, stub network access and exercise setup, reloads, mappings, proxy restoration, gateway jobs and the HTTP converter. Real SSH login and browser access still need to be checked in your own environment.

---

<a id="中文"></a>

## 中文

### 这是什么？

**Swap-Nx** 在 Linux 服务器上运行，可把远程 Jupyter 映射到电脑浏览器、通过 SSH 使用代理，还能用 `nxstatus` 查看 GPU 和网络状态。

| 想做什么 | 在服务器上运行 | 接下来做什么 |
|---|---|---|
| 用电脑浏览器打开 Jupyter | `nxmon 8888 9999 4h` | 在电脑终端执行打印出的 SSH 命令 |
| 使用电脑上已有的代理 | `nxpon http 30m` | 在电脑上按提示启动反向转发 |
| 使用实验室的跳板机 | 在跳板机运行 `nxgon` | 在客户端运行 `nxgon http` |

### 请求会经过哪些机器

```mermaid
flowchart LR
    browser["电脑浏览器<br/>127.0.0.1:9999"] -->|"nxmon · SSH -L"| notebook["远程服务器<br/>Jupyter :8888"]
    shell["远程服务器<br/>127.0.0.1:1080"] -->|"nxpon · SSH -R"| proxy["电脑上的代理<br/>127.0.0.1:7890"]
    client["实验室客户端<br/>127.0.0.1:9998"] -->|"nxgon · SSH -L"| gateway["实验室跳板机<br/>HTTP :8998 或 SOCKS5 :9999"]
```

每一行是独立的使用场景，箭头表示请求方向。三个示例都指定监听本机回环地址。

### 快速上手

#### 1. 在服务器上安装

需要 Bash 4 及以上、Python 3.6 及以上、OpenSSH、`curl`、`ss`（iproute2）和包含 `timeout` 的 GNU coreutils。展示 GPU 信息还需要 `nvidia-smi`。

```bash
git clone https://github.com/realihang/Swap-Nx.git
mkdir -p ~/.script
cp Swap-Nx/{swapnx.sh,nxinit.sh} ~/.script/
bash ~/.script/nxinit.sh
source ~/.script/swapnx.sh
nxhelp
```

向导中的主机名填 `hostname` 命令的输出，IP 和 SSH 端口填电脑能连接的地址。客户端角色填 `1`，跳板机填 `0`。向导会生成 `~/.script/nx_info.json`，请保管好这份配置。想要每次登录时自动加载，可以将 `source ~/.script/swapnx.sh` 添加到 `~/.bashrc`，添加一次即可。

#### 2. 在浏览器中打开 Jupyter

假设远程 Jupyter 已在 8888 端口运行，在服务器上输入 `nxmon 8888 9999 4h`。工具会显示 SSH 命令，并通过 OSC 52 尝试复制到剪贴板。请核对地址后，在**电脑终端**中执行。下面以账号 `analyst` 和示例地址 `192.0.2.2:2200` 演示命令格式。

```bash
ssh -o ExitOnForwardFailure=yes -p 2200 -L 127.0.0.1:9999:127.0.0.1:8888 -T analyst@192.0.2.2 sleep 14400
```

打开 [http://127.0.0.1:9999](http://127.0.0.1:9999) 并登录 Jupyter。想提前结束时，在电脑终端按 **Ctrl+C** 关闭 SSH，再到服务器上运行 `nxmoff` 清除面板记录。

#### 3. 使用代理

- **通过电脑**。先在电脑上启动代理，再到服务器运行 `nxpon http 30m`。如果出现提示，请在 60 秒内到电脑终端执行打印出的命令。使用 SOCKS5 代理并需要远端解析域名时，运行 `nxpon socks5h`。
- **通过跳板机**。先在配置向导里登记两台机器，核实 SSH 主机指纹并配置好密钥登录。跳板机上执行 `ssh -o BatchMode=yes localhost true` 应能成功。客户端也要用配置的用户名、地址和端口测试能否免交互登录跳板机。在跳板机运行 `nxgon`，然后在客户端运行 `nxgon http` 或 `nxgon socks5h`。

网关使用已经验证的 SSH 主机密钥，保留现有密钥和 `authorized_keys`。内置 HTTP 转换器支持通过 CONNECT 建立 HTTPS 连接。同一台机器的其他用户也可以访问回环地址上的服务，请在可信的共享环境中使用。

### 命令参考

| 命令 | 说明 |
|------|------|
| `nxpon [mode] [ttl]` | 使用从电脑发起的 SSH 反向转发 |
| `nxpoff` | 恢复之前的代理环境变量 |
| `nxgon [mode] [ttl]` | 在跳板机启动网关，或在客户端接入 |
| `nxgoff` | 关闭网关隧道，终止转换器，清理环境 |
| `nxmon <远程端口> [本地端口] [ttl]` | 注册端口映射，输出 `ssh -L` 命令（OSC 52 剪贴板） |
| `nxmoff` | 清除服务器上的映射记录 |
| `nxstatus [-w]` | 完整面板：系统、GPU、代理/映射/网关、工具、网络流量；`-w` 实时刷新 |
| `nxedit` | 交互式 `nx_info.json` 编辑器，带类型校验 |
| `nxhelp` | 打印命令参考表 |
| `nxrun [mode] <命令>` | 在子终端运行单条命令，默认沿用当前代理协议 |

**存活时间（TTL）** 默认 12 小时，可用 `30m`、`4h`、`600s` 或不限时的 `a`，例如 `nxmon 8888 a`。电脑上执行的限时命令会在服务器运行 `sleep`，仅允许端口转发的账号可选 `a` 并手动结束 SSH。`nxpon` 复用已有隧道时会保留原来的时限。到期后请运行相应的 `nxpoff`、`nxmoff` 或 `nxgoff` 清理当前终端的状态。

### 配置文件（`nx_info.json`）

用 `nxedit` 交互式编辑或直接修改 JSON。修改后在 `nxedit` 主菜单按 `r`，或重新加载 `swapnx.sh`。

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
    IP:    192.0.2.2             ◆ CUDA:   12.4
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

### 离线检查

在仓库根目录执行 `bash tests/offline.sh`。测试会创建临时主目录并模拟网络调用，覆盖配置生成、重载、端口映射、代理恢复、网关进程和 HTTP 转换器。真实 SSH 登录和浏览器连接需要在实际部署环境中确认。

---

<a id="changelog"></a>

## Changelog

### Unreleased

- Read JSON as data, validate ports and preserve prior settings on failed reloads.
- Request loopback forwarding and verify known SSH host keys. Configure key login before using `nxgon`.
- Leave shell history and unrelated SSH jobs alone. Stop PC forwards in the terminal that opened them.
- Add offline tests, bilingual diagrams and a worked Jupyter example.

### v2.0.0 — 2026-07-30 : Project Rename & Gateway Architecture

- **Project renamed**: NXProMap → **Swap-Nx**
- **Gateway/jump-host mode** (`nxgon` / `nxgoff`): designate one server as internet gateway for others in the same LAN
  - Gateway: starts SOCKS5 (`ssh -D`) + embedded Python HTTP→SOCKS5 converter (zero-dependency, stdlib only)
  - Client: auto-discovers gateway, establishes SSH `-L` forwarding with correct target port
  - Supports `http` (default, npm/npx compatible) and `socks5h` (curl/pip/conda) modes
- **TTL auto-stop**: all tunnels (nxpon, nxgon, nxmon) auto-terminate after configurable duration
  - Default 12 h, stored in `NX_DEFAULT_TTL_HOURS`
  - Manual override: `nxpon 30m`, `nxgon 4`, `nxmon 8888 a` (unlimited)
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
