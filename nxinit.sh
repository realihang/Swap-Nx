#!/usr/bin/env bash
# bash nxinit.sh
# Swap-Nx — 首次配置引导脚本
# 交互式填写信息并生成 nx_info.json

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
NX_INFO_FILE="$SCRIPT_DIR/nx_info.json"

if ! command -v python3 >/dev/null 2>&1; then
    echo -e "\033[0;31m✘ 需要 python3，但未找到，请先安装\033[0m" >&2
    exit 1
fi

if [ -f "$NX_INFO_FILE" ]; then
    echo -e "\033[1;33m▸ 配置文件已存在: $NX_INFO_FILE\033[0m"
    read -rp "  是否重新初始化? [y/N] " _ans
    [[ "$_ans" =~ ^[yY](es|ES)?$ ]] || { echo -e "\033[30m▸ 已取消\033[0m"; exit 0; }
    echo ""
fi

echo -e "\033[1;37;44m  Swap-Nx 初始化配置  \033[0m"
echo -e "\033[30m（直接回车使用 [ ] 内的默认值）\033[0m\n"

# ═══ 基础 SSH 配置 ═══
echo -e "\033[1;37m═══ 基础 SSH 配置 ═══\033[0m"
read -rp "SSH 用户名 [$(whoami)]: " _user
_user="${_user:-$(whoami)}"

# ═══ PC 代理配置 ═══
echo ""
echo -e "\033[1;37m═══ 本地 PC 代理设置（Clash / V2Ray 等）═══\033[0m"
read -rp "  代理地址 [127.0.0.1]: " _proxy_host
_proxy_host="${_proxy_host:-127.0.0.1}"
read -rp "  代理端口 [7890]: " _proxy_port
_proxy_port="${_proxy_port:-7890}"

read -rp "候选隧道端口，空格分隔 [1080 1081 1082 1083]: " _ports_raw
_ports_raw="${_ports_raw:-1080 1081 1082 1083}"

read -rp "连通性测试 URL [https://www.google.com]: " _test_url
_test_url="${_test_url:-https://www.google.com}"

# ═══ TTL 默认值 ═══
echo ""
echo -e "\033[1;37m═══ 隧道存活时间（TTL）═══\033[0m"
echo -e "\033[30m  所有 SSH 隧道的默认存活时间，届时自动关闭\033[0m"
echo -e "\033[30m  启动时可通过参数覆盖: nxpon 30m, nxgon 4, nxmon a（不限时）\033[0m"
read -rp "  默认 TTL 小时数 [12]: " _ttl_hours
_ttl_hours="${_ttl_hours:-12}"

# ═══ 跳板网关配置 ═══
echo ""
echo -e "\033[1;37m═══ 跳板网关配置（Swap-Nx Gateway）═══\033[0m"
echo -e "\033[30m  网关模式：在当前机器上启动 SOCKS5 + HTTP 代理，其他机器通过 SSH 转发接入\033[0m"
echo -e "\033[30m  客户端模式：通过跳板机连接外网（109/112 → 108 → Internet）\033[0m"

read -rp "  网关 SOCKS5 端口 [9999]: " _gw_socks
_gw_socks="${_gw_socks:-9999}"

read -rp "  网关 HTTP→SOCKS5 转换端口（npm/npx 兼容）[8998]: " _gw_http
_gw_http="${_gw_http:-8998}"

read -rp "  客户端转发候选端口，空格分隔 [9998 9997 9996 9995]: " _gw_client_raw
_gw_client_raw="${_gw_client_raw:-9998 9997 9996 9995}"

read -rp "  网关连通性测试 URL（用百度避免翻墙检测）[https://www.baidu.com]: " _gw_test_url
_gw_test_url="${_gw_test_url:-https://www.baidu.com}"

# ═══ 服务器配置 ═══
echo ""
echo -e "\033[1;37m═══ 服务器 SSH 配置 ═══\033[0m"
echo -e "\033[30m  主机名: 服务器上 hostname 命令的输出（如 pr4090-2213、h200-1）\033[0m"
echo -e "\033[30m  角色:  0 = 跳板机 (Gateway)，为其他机器提供外网接入\033[0m"
echo -e "\033[30m         1 = 客户端 (Client)，通过跳板机联网（默认）\033[0m"
echo -e "\033[30m  留空主机名结束输入\033[0m"
echo ""

declare -a _svr_names _svr_ips _svr_ports _svr_roles
while true; do
    read -rp "  主机名（留空结束）: " _name
    [ -z "$_name" ] && break

    read -rp "  ${_name} 的 IP: " _ip
    if [[ ! "$_ip" =~ ^[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}$ ]]; then
        echo -e "  \033[0;31m✘ IP 格式无效，请重新输入\033[0m"
        continue
    fi

    read -rp "  ${_name} 的 SSH 端口 [22]: " _port
    _port="${_port:-22}"
    if [[ ! "$_port" =~ ^[0-9]+$ ]] || (( _port < 1 || _port > 65535 )); then
        echo -e "  \033[0;31m✘ 端口无效，请重新输入\033[0m"
        continue
    fi

    echo -e "  角色: \033[1;35m0\033[0m=跳板机(Gateway)  \033[1;36m1\033[0m=客户端(Client)"
    read -rp "  ${_name} 的角色 [1]: " _role
    _role="${_role:-1}"
    [[ "$_role" =~ ^[01]$ ]] || { echo -e "  \033[0;31m✘ 角色无效（请输入 0 或 1）\033[0m"; continue; }

    _svr_names+=("$_name")
    _svr_ips+=("$_ip")
    _svr_ports+=("$_port")
    _svr_roles+=("$_role")

    local _role_str="Client"
    [ "$_role" = "0" ] && _role_str="Gateway"
    echo -e "  \033[1;32m✔ 已记录: ${_name} → ${_ip}:${_port} [${_role_str}]\033[0m"
done

# ═══ 生成 JSON ═══
echo ""
echo -e "\033[1m正在生成配置文件...\033[0m"

_py_servers=""
for (( _i=0; _i<${#_svr_names[@]}; _i++ )); do
    _py_servers="${_py_servers}servers[\"${_svr_names[$_i]}\"] = [\"${_svr_ips[$_i]}:${_svr_ports[$_i]}\", ${_svr_roles[$_i]}]"$'\n'
done

python3 << PYEOF
import json

servers = {}
${_py_servers}

d = {
    "NX_SSH_USER": "$_user",
    "NX_LOCAL_PROXY_HOST": "$_proxy_host",
    "NX_LOCAL_PROXY_PORT": "$_proxy_port",
    "NX_PROXY_PORTS": [int(p) for p in "$_ports_raw".split()],
    "NX_TEST_URL": "$_test_url",
    "NX_DEFAULT_TTL_HOURS": ${_ttl_hours},
    "NX_GATEWAY_SOCKS_PORT": ${_gw_socks},
    "NX_GATEWAY_HTTP_PORT": ${_gw_http},
    "NX_GATEWAY_CLIENT_PORTS": [int(p) for p in "$_gw_client_raw".split()],
    "NX_GATEWAY_TEST_URL": "$_gw_test_url",
    "NX_SERVER_SSH_PORTS": servers
}

with open("$NX_INFO_FILE", "w") as f:
    json.dump(d, f, indent=4, ensure_ascii=False)
    f.write("\n")
PYEOF

if [ $? -ne 0 ]; then
    echo -e "\033[0;31m✘ 配置文件生成失败\033[0m" >&2
    exit 1
fi

chmod 600 "$NX_INFO_FILE"
echo -e "\033[1;32m✔ 配置文件已生成: $NX_INFO_FILE\033[0m"
echo -e "\033[30m  权限: $(ls -la "$NX_INFO_FILE" | awk '{print $1, $3, $4}')\033[0m"
echo ""
echo -e "\033[1;37m下一步:\033[0m"
echo -e "  1. 将 nxpromap.sh 复制到 ~/.script/ 目录"
echo -e "  2. 在 ~/.bashrc 中添加: source ~/.script/nxpromap.sh"
echo -e "  3. 重新登录或执行: source ~/.bashrc"
echo -e "  4. 输入 nxstatus 查看系统状态"
echo -e "  5. 输入 nxhelp 查看所有命令"
