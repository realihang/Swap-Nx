#!/usr/bin/env bash

_NX_INFO_FILE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/nx_info.json"
declare -A NX_SERVER_SSH_PORTS NX_SERVER_SSH_ADDR NX_SERVER_ROLE

_nx_load_config() {
    local rows name address role
    # Validate the entire file before assigning any shell variables.
    rows=$(python3 - "$_NX_INFO_FILE" <<'PYEOF'
import json
import re
import sys
from urllib.parse import urlsplit


def host(value: object) -> str:
    if not isinstance(value, str) or not re.fullmatch(
        r"[a-zA-Z0-9_][a-zA-Z0-9_.-]*", value
    ):
        raise ValueError("Invalid username, hostname or address")
    return value


def port(value: object) -> str:
    raw = str(value)
    if not re.fullmatch(r"[0-9]{1,5}", raw) or not 1 <= int(raw) <= 65535:
        raise ValueError("Expected a port in 1..65535")
    return str(int(raw))


def ports(values: object) -> str:
    if not isinstance(values, list) or not values:
        raise ValueError("Expected a non-empty list of ports")
    return " ".join(port(value) for value in values)


def url(value: str) -> str:
    parsed = urlsplit(value)
    if (
        not value.isprintable() or parsed.scheme not in ("http", "https")
        or not parsed.hostname or value.startswith("-")
    ):
        raise ValueError("Expected an HTTP(S) URL")
    return value


try:
    with open(sys.argv[1], encoding="utf-8") as stream:
        config = json.load(stream)
    hours = str(config.get("NX_DEFAULT_TTL_HOURS", 12))
    if not re.fullmatch(r"[0-9]{1,9}", hours):
        raise ValueError("TTL must be a non-negative integer in hours")

    print(host(config["NX_SSH_USER"]))
    print(host(config.get("NX_LOCAL_PROXY_HOST", "127.0.0.1")))
    print(port(config.get("NX_LOCAL_PROXY_PORT", 7890)))
    print(ports(config.get("NX_PROXY_PORTS", [1080, 1081, 1082, 1083])))
    print(url(config.get("NX_TEST_URL", "https://www.google.com")))
    print(port(config.get("NX_GATEWAY_SOCKS_PORT", 9999)))
    print(port(config.get("NX_GATEWAY_HTTP_PORT", 8998)))
    defaults = [9998, 9997, 9996, 9995]
    print(ports(config.get("NX_GATEWAY_CLIENT_PORTS", defaults)))
    print(url(config.get("NX_GATEWAY_TEST_URL", "https://www.baidu.com")))
    print(int(hours))
    for name, entry in config.get("NX_SERVER_SSH_PORTS", {}).items():
        # v1 stored only the address. Older lists may omit the role.
        fields = entry if isinstance(entry, list) else [entry]
        if len(fields) not in (1, 2):
            raise ValueError("Invalid server entry")
        address, ssh_port = fields[0].rsplit(":", 1)
        role = str(fields[1]) if len(fields) == 2 else "1"
        if role not in ("0", "1"):
            raise ValueError("Invalid server role")
        print(host(name), f"{host(address)}:{port(ssh_port)}", role)
except (OSError, ValueError, KeyError, TypeError, AttributeError) as exc:
    sys.exit(f"Configuration error: {exc}")
PYEOF
    ) || return 1
    NX_SERVER_SSH_PORTS=()
    NX_SERVER_SSH_ADDR=()
    NX_SERVER_ROLE=()
    {
        IFS= read -r NX_SSH_USER
        IFS= read -r NX_LOCAL_PROXY_HOST
        IFS= read -r NX_LOCAL_PROXY_PORT
        IFS=' ' read -r -a NX_PROXY_PORTS
        IFS= read -r NX_TEST_URL
        IFS= read -r NX_GATEWAY_SOCKS_PORT
        IFS= read -r NX_GATEWAY_HTTP_PORT
        IFS=' ' read -r -a NX_GATEWAY_CLIENT_PORTS
        IFS= read -r NX_GATEWAY_TEST_URL
        IFS= read -r NX_DEFAULT_TTL_HOURS
        while IFS=' ' read -r name address role; do
            NX_SERVER_SSH_ADDR["$name"]="$address"
            NX_SERVER_ROLE["$name"]="$role"
            # Retain the public address map for callers using the v1 API.
            # shellcheck disable=SC2034
            NX_SERVER_SSH_PORTS["$name"]="$address"
        done
    } <<< "$rows"
}

if ! _nx_load_config; then
    printf 'Check %s or run nxinit.sh first.\n' "$_NX_INFO_FILE" >&2
    if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then exit 1; fi
    return 1
fi

# Re-sourcing after editing the config should keep the shell's active jobs.
if [[ -z "${_NX_INITIALIZED:-}" ]]; then
    _NX_INITIALIZED=1
    export NX_ACTIVE_PROXY_PORT=""
    export NX_CUR_MAP_PORT=""
    export NX_CUR_MAP_TARGET=""
    export NXG_ACTIVE=""
    export NXG_MODE=""
    export NXG_PORT=""
    export NXG_GATEWAY=""
    export NXG_PROXY_MODE=""
    _NXG_SSH_PID=""
    _NXG_CONV_PID=""
    _NXP_URL=""
    _NXG_URL=""
    _NX_PREV_RX=0
    _NX_PREV_TX=0
    _NX_PREV_TS=0
fi

# Snapshot the environment once, even when both proxy modes are in use.
_nx_set_proxy() {
    local mode="$1" url="$2"
    if [[ -z "$_NXP_URL$_NXG_URL" ]]; then
        _NX_OLD_HTTP="${http_proxy-}"
        _NX_OLD_HTTPS="${https_proxy-}"
        _NX_OLD_ALL="${ALL_PROXY-}"
    fi
    if [[ "$mode" == pc ]]; then
        _NXP_URL="$url"
    else
        _NXG_URL="$url"
    fi
    url="${url:-${_NXP_URL:-$_NXG_URL}}"
    if [[ -n "$url" ]]; then
        export http_proxy="$url" https_proxy="$url" ALL_PROXY="$url"
    else
        if [[ -n "$_NX_OLD_HTTP" ]]; then export http_proxy="$_NX_OLD_HTTP"; else unset http_proxy; fi
        if [[ -n "$_NX_OLD_HTTPS" ]]; then export https_proxy="$_NX_OLD_HTTPS"; else unset https_proxy; fi
        if [[ -n "$_NX_OLD_ALL" ]]; then export ALL_PROXY="$_NX_OLD_ALL"; else unset ALL_PROXY; fi
        unset _NX_OLD_HTTP _NX_OLD_HTTPS _NX_OLD_ALL
    fi
}

_check_port() { ss -lnt | grep -q ":$1 "; }
_check_net()  { curl -Is --connect-timeout 2 --max-time 3 "$NX_TEST_URL" >/dev/null 2>&1; }

_nx_parse_ttl() {
    local raw="${1:-${NX_DEFAULT_TTL_HOURS:-12}}" seconds
    if [[ "$raw" == a ]]; then
        echo 0
    elif [[ "$raw" =~ ^([0-9]{1,9})([hms]?)$ ]]; then
        seconds=$((10#${BASH_REMATCH[1]}))
        case "${BASH_REMATCH[2]}" in
            s) echo "$seconds" ;;
            m) echo $((seconds * 60)) ;;
            *) echo $((seconds * 3600)) ;;
        esac
    else
        echo -1
    fi
}

_nx_valid_port() {
    [[ "$1" =~ ^[1-9][0-9]{0,4}$ ]] && (( $1 <= 65535 ))
}

# PC forwards belong to the user's local terminal. A remote sleep bounds
# timed sessions without looking for unrelated processes on the server.
_nx_forward_hint() {
    local direction="$1" spec="$2" seconds="$3" ip ssh_port command
    read -r ip ssh_port < <(_nx_self_addr) || return 1
    command="ssh -o ExitOnForwardFailure=yes -p $ssh_port -$direction $spec"
    if (( seconds > 0 )); then
        command+=" -T $NX_SSH_USER@$ip sleep $seconds"
    else
        command+=" -N $NX_SSH_USER@$ip"
    fi
    _nx_hint_cmd "$command"
}

_nx_hint_cmd() {
    local cmd="$1"
    printf '  \033[1;33m%s\033[0m\n' "$cmd"
    local b64
    if [[ -t 1 ]] && b64=$(printf '%s' "$cmd" | base64 -w 0 2>/dev/null); then
        printf '\033]52;c;%s\a' "$b64"
    fi
}

_nx_self_addr() {
    local address="${NX_SERVER_SSH_ADDR[$(hostname)]:-}" ip
    if [[ -n "$address" ]]; then
        printf '%s %s\n' "${address%:*}" "${address##*:}"
    else
        read -r ip _ < <(hostname -I) || return 1
        printf '%s 22\n' "$ip"
    fi
}

_nxg_check_remote() {
    ssh -o BatchMode=yes -o ConnectTimeout=5 -o StrictHostKeyChecking=yes \
        -p "$2" "${NX_SSH_USER}@$1" true
}

# Limit the lifetime of gateway processes, including the converter. Only
# terminate running jobs started by this shell, never processes found by port.
_nxg_start() {
    local pid_var="$1" ttl="$2"
    shift 2
    if (( ttl > 0 )); then
        timeout "$ttl" "$@" </dev/null &
    else
        "$@" </dev/null &
    fi
    printf -v "$pid_var" '%s' "$!"
}

_nxg_stop() {
    local pid="$1"
    if [[ -n "$pid" ]] && jobs -p | grep -Fxq "$pid"; then
        kill "$pid" 2>/dev/null || true
    fi
}

_nxg_install_cleanup() {
    if [[ -z "$(trap -p EXIT)" ]]; then
        trap 'nxgoff >/dev/null 2>&1' EXIT
        _NXG_EXIT_TRAP=$(trap -p EXIT)
    fi
}

_nxg_forward() {
    local ttl="$1" port="$2" attempt
    shift 2
    _nxg_start _NXG_SSH_PID "$ttl" ssh -N -o BatchMode=yes \
        -o ServerAliveInterval=60 -o StrictHostKeyChecking=yes \
        -o ExitOnForwardFailure=yes "$@"
    for (( attempt = 0; attempt < 5; attempt++ )); do
        sleep 1
        kill -0 "$_NXG_SSH_PID" 2>/dev/null || break
        _check_port "$port" && return 0
    done
    _nxg_stop "$_NXG_SSH_PID"
    _NXG_SSH_PID=""
    return 1
}

nxpon() {
    local _arg port
    local WAIT_MODE=1
    local MODE="${_NXP_URL%%:*}"
    MODE="${MODE:-http}"
    local _ttl_raw=""

    for _arg in "$@"; do
        case "$_arg" in
            socks5h|socks5|http) MODE="$_arg" ;;
            a)   _ttl_raw="a" ;;
            [0-9]*h|[0-9]*m|[0-9]*s|[0-9]*) _ttl_raw="$_arg" ;;
            *) echo -e "\033[1;33m▸ Unknown argument: $_arg (valid: socks5h socks5 http <ttl>)\033[0m"; return 1 ;;
        esac
    done

    local _ttl_sec
    _ttl_sec=$(_nx_parse_ttl "$_ttl_raw")
    if [ "$_ttl_sec" = "-1" ]; then
        echo -e "\033[1;33m▸ Invalid TTL: ${_ttl_raw} (e.g. 4, 4h, 30m, 600s, a)\033[0m"; return 1
    fi

    if [ -n "$NX_ACTIVE_PROXY_PORT" ]; then
        if _check_port "$NX_ACTIVE_PROXY_PORT"; then
            _nx_set_proxy pc "${MODE}://127.0.0.1:$NX_ACTIVE_PROXY_PORT"
            echo -e "\033[1;33m▸ Proxy already active: $_NXP_URL\033[0m"
            return 0
        fi
        nxpoff
    fi

    echo -e "\033[1mScanning proxy ports...\033[0m"
    local found_port="" suggest_port=""
    for port in "${NX_PROXY_PORTS[@]}"; do
        if _check_port "$port"; then
            if curl -Is --connect-timeout 2 --max-time 3 \
                    --proxy "${MODE}://127.0.0.1:$port" \
                    "$NX_TEST_URL" >/dev/null 2>&1; then
                found_port="$port"
                printf "  :%-5s \033[1;32m✔ Available\033[0m\n" "$port"
                break
            else
                printf "  :%-5s \033[1;33m▸ In use (proxy unreachable)\033[0m\n" "$port"
            fi
        else
            printf "  :%-5s \033[30m○ Free\033[0m\n" "$port"
            [ -z "$suggest_port" ] && suggest_port="$port"
        fi
    done

    if [ -z "$found_port" ]; then
        echo ""
        if [ -n "$suggest_port" ]; then
            echo -e "\033[1;37;41m Warning: No active tunnel found! \033[0m"
            echo -e "Suggest using free port \033[1;33m:${suggest_port}\033[0m on your local PC:"
            _nx_forward_hint R "127.0.0.1:$suggest_port:$NX_LOCAL_PROXY_HOST:$NX_LOCAL_PROXY_PORT" "$_ttl_sec" || return 1
        else
            echo -e "\033[1;37;41m Warning: All proxy ports are occupied! \033[0m"
            echo -e "Add more ports to NX_PROXY_PORTS"
        fi

        if [ $WAIT_MODE -eq 1 ] && [ -n "$suggest_port" ]; then
            local _timeout=60 _elapsed=0 _ss_out
            echo -e "\033[1;36m▸ Waiting for tunnel (up to ${_timeout}s)...\033[0m"
            while [ $_elapsed -lt $_timeout ]; do
                sleep 1
                _elapsed=$(( _elapsed + 1 ))
                printf "\r  \033[30mWaiting... %ds/%ds\033[0m" "$_elapsed" "$_timeout"
                _ss_out=$(ss -lnt)
                for port in "${NX_PROXY_PORTS[@]}"; do
                    if echo "$_ss_out" | grep -q ":$port "; then
                        if curl -Is --connect-timeout 2 --max-time 3 \
                                --proxy "${MODE}://127.0.0.1:$port" \
                                "$NX_TEST_URL" >/dev/null 2>&1; then
                            found_port="$port"
                            printf "\r  :%-5s \033[1;32m✔ Tunnel ready\033[0m\n" "$port"
                            break 2
                        fi
                    fi
                done
            done
            if [ -z "$found_port" ]; then
                echo -e "\n\033[0;31m✘ Timeout: tunnel not ready\033[0m"
                return 1
            fi
        else
            return 1
        fi
    fi

    local P_URL="${MODE}://127.0.0.1:$found_port"

    export NX_ACTIVE_PROXY_PORT="$found_port"
    _nx_set_proxy pc "$P_URL"

    echo ""
    [ "$found_port" != "${NX_PROXY_PORTS[0]}" ] && \
        echo -e "\033[1;33m▸ Port ${NX_PROXY_PORTS[0]} occupied, switched to :${found_port}\033[0m"
    echo -e "\033[1;32m✔ Proxy active\033[0m  \033[30m$P_URL  Connection OK\033[0m"
}

nxpoff() {
    if [ -n "$NX_ACTIVE_PROXY_PORT" ]; then
        _nx_set_proxy pc ""
        NX_ACTIVE_PROXY_PORT=""
        echo -e "\033[1;35m✔ Proxy cleared\033[0m"
    else
        echo -e "\033[30m▸ No active proxy\033[0m"
    fi
}

nxmon() {
    local _rmt_port="" _lcl_port="" _ttl_raw="" _arg _ttl_sec
    for _arg in "$@"; do
        if _nx_valid_port "$_arg" && [[ -z "$_lcl_port" ]]; then
            if [[ -z "$_rmt_port" ]]; then
                _rmt_port="$_arg"
            else
                _lcl_port="$_arg"
            fi
        elif [[ "$_arg" =~ ^([0-9]{1,9}[hms]|a)$ && -z "$_ttl_raw" ]]; then
            _ttl_raw="$_arg"
        else
            printf 'Invalid argument: %s\n' "$_arg" >&2
            return 1
        fi
    done
    _ttl_sec=$(_nx_parse_ttl "$_ttl_raw")
    [[ "$_ttl_sec" != -1 ]] || return 1

    if [ -z "$_rmt_port" ]; then
        echo -e "\033[1;37mUsage: nxmon <remote-port> [local-port] [ttl]\033[0m"
        return 1
    fi

    export NX_CUR_MAP_PORT="$_rmt_port"
    export NX_CUR_MAP_TARGET="${_lcl_port:-$_rmt_port}"

    local app_stat
    _check_port "$NX_CUR_MAP_PORT" \
        && app_stat="\033[1;32mListening\033[0m" \
        || app_stat="\033[30mNot detected\033[0m"

    echo -e "\n\033[1;37;45m Info: Port mapping set \033[0m"
    echo -e "Map: Remote:\033[1;32m${NX_CUR_MAP_PORT}\033[0m -> Local:\033[1;32m${NX_CUR_MAP_TARGET}\033[0m  Service: ${app_stat}"
    echo -e "Run this command on your local terminal:"
    _nx_forward_hint L "127.0.0.1:$NX_CUR_MAP_TARGET:127.0.0.1:$NX_CUR_MAP_PORT" "$_ttl_sec"
}

nxmoff() {
    if [ -n "$NX_CUR_MAP_PORT" ]; then
        NX_CUR_MAP_PORT=""
        NX_CUR_MAP_TARGET=""
        echo -e "\033[1;35m✔ Mapping cleared. Stop SSH with Ctrl+C on your PC.\033[0m"
    else
        echo -e "\033[30m▸ No active port mapping\033[0m"
    fi
}

nxrun() {
    if [ -z "$1" ]; then
        echo -e "\033[1;37mUsage: nxrun [socks5h|socks5|http] <command>\033[0m"
        return 1
    fi

    local mode=""
    case "$1" in socks5h|socks5|http) mode="$1"; shift ;; esac

    if (( $# == 0 )); then
        echo 'Missing command' >&2
        return 1
    fi
    (
        nxpon ${mode:+"$mode"} >/dev/null || {
            echo 'Proxy not ready, command not executed' >&2
            exit 1
        }
        "$@"
    )
}

_nx_fmt_speed() {
    awk -v b="$1" 'BEGIN{
        if(b>=1048576) printf "%.1f MB/s", b/1048576
        else if(b>=1024) printf "%.1f KB/s", b/1024
        else printf "%d B/s", b
    }'
}

_nx_mk_bar() {
    local val="$1" scale="$2" width="$3"
    local filled=$(( scale > 0 ? val * width / scale : 0 ))
    (( filled > width )) && filled=$width
    local empty=$(( width - filled ))
    local bar="" i
    for (( i=0; i<filled; i++ )); do bar+="█"; done
    for (( i=0; i<empty; i++ )); do bar+="-"; done
    printf '%s' "$bar"
}

_nx_traffic_section() {
    local C_R="\033[0m" C_CYN="\033[36m" C_GRY="\033[90m" C_YLW="\033[33m"
    local C_B="\033[1m"
    local DIV="${C_GRY}---------------------------------------------------------${C_R}"
    local _eol="\033[K"

    local _iface
    _iface=$(ip route show default 2>/dev/null | awk 'NR==1{print $5}')
    [ -z "$_iface" ] && _iface=$(awk 'NR>2 && !/lo:/{gsub(/:$/,"",$1); print $1; exit}' /proc/net/dev)

    local _cur_rx=0 _cur_tx=0 _cur_ts
    _cur_ts=$(date +%s)
    [ -n "$_iface" ] && read -r _cur_rx _cur_tx < <(
        awk -v dev="${_iface}:" '$1==dev{print $2,$10}' /proc/net/dev
    )
    _cur_rx=${_cur_rx:-0}; _cur_tx=${_cur_tx:-0}

    if [ "$_NX_PREV_TS" -eq 0 ]; then
        _NX_PREV_RX="$_cur_rx"
        _NX_PREV_TX="$_cur_tx"
        _NX_PREV_TS="$_cur_ts"
        sleep 1
        _cur_ts=$(date +%s)
        [ -n "$_iface" ] && read -r _cur_rx _cur_tx < <(
            awk -v dev="${_iface}:" '$1==dev{print $2,$10}' /proc/net/dev
        )
        _cur_rx=${_cur_rx:-0}; _cur_tx=${_cur_tx:-0}
    fi

    local _up=0 _down=0
    local _dt=$(( _cur_ts - _NX_PREV_TS ))
    if [ "$_dt" -gt 0 ]; then
        _down=$(( (_cur_rx - _NX_PREV_RX) / _dt ))
        _up=$(( (_cur_tx - _NX_PREV_TX) / _dt ))
        (( _down < 0 )) && _down=0
        (( _up   < 0 )) && _up=0
    fi

    _NX_PREV_RX="$_cur_rx"
    _NX_PREV_TX="$_cur_tx"
    _NX_PREV_TS="$_cur_ts"

    local _max=$(( _up > _down ? _up : _down ))
    local _scale
    if   (( _max >= 10485760 )); then _scale=104857600
    elif (( _max >=  1048576 )); then _scale=10485760
    elif (( _max >=   102400 )); then _scale=1048576
    else                              _scale=102400
    fi

    local _bar_w=40
    local _up_bar _down_bar _up_str _down_str
    _up_bar=$(_nx_mk_bar "$_up"   "$_scale" "$_bar_w")
    _down_bar=$(_nx_mk_bar "$_down" "$_scale" "$_bar_w")
    _up_str=$(_nx_fmt_speed "$_up")
    _down_str=$(_nx_fmt_speed "$_down")

    printf "\n"
    printf '  %b(%s)%b\n' "${C_B}Network Traffic${C_R}  ${C_GRY}" "${_iface:-?}" "${C_R}${_eol}"
    printf "%b${_eol}\n" "$DIV"
    printf "  ${C_YLW}↑${C_R} %-10s [%s]  %s${_eol}\n" "Upload:"   "$_up_bar"   "$_up_str"
    printf "  ${C_CYN}↓${C_R} %-10s [%s]  %s${_eol}\n" "Download:" "$_down_bar" "$_down_str"
}

_nxstatus_body() {
    local _os_name _kernel _ip
    _os_name=$(grep -E '^PRETTY_NAME=' /etc/os-release 2>/dev/null | cut -d'"' -f2 | cut -c 1-22)
    _kernel=$(uname -r)
    _ip=$(hostname -I 2>/dev/null | awk '{print $1}')

    local _mem_used _mem_total
    _mem_total=$(awk '/MemTotal/{printf "%.0f", $2/1024}' /proc/meminfo 2>/dev/null)
    _mem_used=$(awk '/MemAvailable/{avail=$2} /MemTotal/{total=$2} END{printf "%.0f", (total-avail)/1024}' /proc/meminfo 2>/dev/null)

    local _disk_info
    _disk_info=$(df -h "$HOME" 2>/dev/null | awk 'NR==2{print $3 "/" $2}')

    local _py_ver="None"
    if command -v python3 >/dev/null 2>&1; then
        _py_ver=$(python3 -V 2>&1 | awk '{print $2}')
    fi
    local _conda_env="${CONDA_DEFAULT_ENV:-None}"

    local _cuda_ver="N/A"
    if command -v nvidia-smi >/dev/null 2>&1; then
        _cuda_ver=$(nvidia-smi 2>/dev/null | awk '/CUDA Version/{print $9}')
    fi

    local C_R="\033[0m"
    local C_B="\033[1m"
    local C_GRY="\033[90m"
    local C_CYN="\033[36m"
    local C_MAG="\033[35m"
    local C_GRN="\033[32m"
    local C_RED="\033[31m"
    local C_YLW="\033[33m"
    local DIV="${C_GRY}---------------------------------------------------------${C_R}"

    echo ""
    printf "  ${C_B}%-31s %s${C_R}\n" "System Information" "Compute Environment"
    echo -e "$DIV"
    printf "  ${C_CYN}❯${C_R} %-28s ${C_MAG}◆${C_R} %-7s %s\n" "$(whoami)@$(hostname)" "Python:" "$_py_ver"
    printf "    %-6s %-21s ${C_MAG}◆${C_R} %-7s %s\n" "OS:" "${_os_name:-Unknown}" "Conda:" "$_conda_env"
    printf "    %-6s %-21s ${C_MAG}◆${C_R} %-7s %s\n" "IP:" "${_ip:-Unknown}" "CUDA:" "$_cuda_ver"
    printf "    %-6s %-21s\n" "RAM:" "${_mem_used:-?}/${_mem_total:-?} MB"
    printf "    %-6s %-21s\n" "Disk:" "$_disk_info (Home)"

    echo ""
    printf '%b\n' "  ${C_B}GPU Status${C_R}"
    echo -e "$DIV"

    if command -v nvidia-smi >/dev/null 2>&1 && nvidia-smi >/dev/null 2>&1; then
        local gpu_count=0
        while IFS=',' read -r g_idx g_name g_mem_used g_mem_tot g_util g_temp; do
            g_name=$(echo "$g_name" | xargs | cut -c 1-28)
            local mem_str="${g_mem_used}/${g_mem_tot} MB"

            local t_color="$C_R"
            if [ -n "$g_temp" ] && [ "$g_temp" -ge 80 ] 2>/dev/null; then
                t_color="$C_RED"
            fi

            printf "  ${C_CYN}❯${C_R} [%s] %s\033[K\n" "$g_idx" "$g_name"
            printf "    Mem: %-18s | Util: %-5s | Temp: ${t_color}%s°C${C_R}\033[K\n" "$mem_str" "${g_util}%" "$g_temp"
            gpu_count=$((gpu_count + 1))
        done < <(nvidia-smi --query-gpu=index,name,memory.used,memory.total,utilization.gpu,temperature.gpu --format=csv,noheader,nounits 2>/dev/null)

        [ "$gpu_count" -eq 0 ] && printf '%b\n' "  ${C_GRY}- No GPU Detected -${C_R}"
    else
        printf '%b\n' "  ${C_RED}✗ NVML Error / Crash${C_R}"
    fi

    echo ""
    printf '%b\n' "  ${C_B}Network & Proxy${C_R}"
    echo -e "$DIV"

    if [ -n "$http_proxy" ]; then
        if _check_net; then
            printf "  ${C_GRN}✔${C_R} %-10s ${C_GRN}ACTIVE${C_R} (%s)\033[K\n" "Proxy:" "$http_proxy"
        else
            printf "  ${C_RED}✗${C_R} %-10s ${C_RED}FAILED${C_R} (Timeout, tunnel broken)\033[K\n" "Proxy:"
        fi
    else
        local _has_tunnel=0 _ports_info=""
        for p in "${NX_PROXY_PORTS[@]}"; do
            _check_port "$p" && { _ports_info="${_ports_info} :${p}"; _has_tunnel=1; }
        done
        if [ $_has_tunnel -eq 1 ]; then
             printf "  ${C_YLW}●${C_R} %-10s ${C_YLW}IDLE${C_R}   (Available%s)\033[K\n" "Proxy:" "$_ports_info"
        else
             printf "  ${C_GRY}- %-10s OFF    (No tunnels)${C_R}\033[K\n" "Proxy:"
        fi
    fi

    if [ -n "$NX_CUR_MAP_PORT" ]; then
        if _check_port "$NX_CUR_MAP_PORT"; then
             printf "  ${C_GRN}✔${C_R} %-10s ${C_GRN}ACTIVE${C_R} (Remote: %s -> Local: %s)\033[K\n" "Port Map:" "$NX_CUR_MAP_PORT" "$NX_CUR_MAP_TARGET"
        else
             printf "  ${C_RED}✗${C_R} %-10s ${C_RED}FAILED${C_R} (Port %s not listening)\033[K\n" "Port Map:" "$NX_CUR_MAP_PORT"
        fi
    else
         printf "  ${C_GRY}- %-10s OFF    (Not set)${C_R}\033[K\n" "Port Map:"
    fi

    local _role="${NX_SERVER_ROLE[$(hostname)]}"
    if [ "$_role" = "0" ]; then
        local _gs_port="${NX_GATEWAY_SOCKS_PORT:-9999}"
        if _check_port "$_gs_port"; then
            printf "  ${C_GRN}✔${C_R} %-10s ${C_GRN}GATEWAY${C_R} (socks5h://127.0.0.1:%s)\033[K\n" "Gateway:" "$_gs_port"
        elif [ -n "$NXG_ACTIVE" ] && [ "$NXG_MODE" = "gateway" ]; then
            printf "  ${C_RED}✗${C_R} %-10s ${C_RED}DIED${C_R}   (port %s not listening)\033[K\n" "Gateway:" "$_gs_port"
        else
            printf "  ${C_GRY}- %-10s OFF    (Run 'nxgon' to start)\033[K\n" "Gateway:"
        fi
    elif [ "$_role" = "1" ]; then
        if [ -n "$NXG_ACTIVE" ] && [ "$NXG_MODE" = "client" ]; then
            if _check_port "${NXG_PORT:-0}"; then
                if curl -Is --connect-timeout 3 --max-time 5 \
                        --proxy "${NXG_PROXY_MODE:-socks5h}://127.0.0.1:${NXG_PORT}" \
                        "${NX_GATEWAY_TEST_URL}" >/dev/null 2>&1; then
                    printf "  ${C_GRN}✔${C_R} %-10s ${C_GRN}VIA %s${C_R} (:%s → Internet)\033[K\n" \
                        "Gateway:" "${NXG_GATEWAY:-?}" "${NXG_PORT:-?}"
                else
                    printf "  ${C_RED}✗${C_R} %-10s ${C_RED}BROKEN${C_R} (proxy unreachable via %s)\033[K\n" \
                        "Gateway:" "${NXG_GATEWAY:-?}"
                fi
            else
                printf "  ${C_RED}✗${C_R} %-10s ${C_RED}DIED${C_R}   (port :%s gone)\033[K\n" \
                    "Gateway:" "${NXG_PORT:-?}"
            fi
        else
            printf "  ${C_GRY}- %-10s OFF    (Run 'nxgon' to connect)\033[K\n" "Gateway:"
        fi
    fi

    echo ""
    printf '%b\n' "  ${C_B}Available Tools${C_R}"
    echo -e "$DIV"
    local tools_line="  "
    for tool in ss curl ssh git docker htop vim tmux; do
        if command -v "$tool" >/dev/null 2>&1; then
            tools_line+="${C_GRN}✔${C_R} $(printf "%-8s" "$tool")"
        else
            tools_line+="${C_RED}✗${C_R} $(printf "%-8s" "$tool")"
        fi
    done
    echo -e "${tools_line}\033[K"
}

nxstatus() {
    _NX_PREV_RX=0; _NX_PREV_TX=0; _NX_PREV_TS=0
    local _watch=0
    for _arg in "$@"; do
        case "$_arg" in
            -w|--watch) _watch=1 ;;
        esac
    done

    if [ "$_watch" -eq 1 ]; then
        trap 'tput cnorm 2>/dev/null; tput rmcup 2>/dev/null; return 0' INT TERM
        tput smcup 2>/dev/null
        tput civis 2>/dev/null
        printf '\033[2J'
        while true; do
            printf '\033[H'
            _nxstatus_body
            _nx_traffic_section
            printf "  \033[90mAuto-refresh every 2s — Ctrl+C to exit\033[0m\033[K\n"
            printf '\033[J'
            sleep 2
        done
        tput cnorm 2>/dev/null
        tput rmcup 2>/dev/null
        trap - INT TERM
    else
        _nxstatus_body
        echo ""
    fi
}

# ═══════════════════════════════════════════════════════════════════════
# nxedit — interactive nx_info.json configuration editor
# ═══════════════════════════════════════════════════════════════════════

_nxedit_json() {
    # Generic JSON read/write helper for nx_info.json
    # $1: op (get | set | del)
    # $2: key (e.g. "NX_SSH_USER")
    # $3: value (for set only; arrays/objects passed as JSON string)
    python3 -c '
import json, sys
op, key, f = sys.argv[1], sys.argv[2], sys.argv[3]

with open(f) as fh:
    d = json.load(fh)

if op == "get":
    val = d.get(key, "")
    if isinstance(val, (dict, list)):
        print(json.dumps(val, ensure_ascii=False))
    elif val is None:
        print("")
    else:
        print(str(val))

elif op == "set":
    raw = sys.argv[4] if len(sys.argv) > 4 else ""
    if key in ("NX_SSH_USER", "NX_LOCAL_PROXY_HOST", "NX_TEST_URL",
               "NX_GATEWAY_TEST_URL"):
        d[key] = raw
    else:
        d[key] = json.loads(raw)
    with open(f, "w") as fh:
        json.dump(d, fh, indent=4, ensure_ascii=False)
        fh.write("\n")

elif op == "del":
    d.pop(key, None)
    with open(f, "w") as fh:
        json.dump(d, fh, indent=4, ensure_ascii=False)
        fh.write("\n")
' "$1" "$2" "$_NX_INFO_FILE" "$3"
}

_nxedit_menu_header() {
    echo ""
    echo -e "\033[1;37;44m  nx_info.json Configuration Editor  \033[0m"
    echo -e "\033[30m──────────────────── Simple Fields ────────────────────\033[0m"
}

_nxedit_menu_footer() {
    echo -e "\033[30m──────────────────────────────────────────────────────\033[0m"
    echo -e "  \033[1;33m1-8\033[0m edit field  \033[1;33m9-10\033[0m edit arrays  \033[1;33m11\033[0m SSH servers"
    echo -e "  \033[1;33mr\033[0m reload  \033[1;33mh\033[0m help  \033[1;33mq\033[0m quit"
}

_nxedit_read_all() {
    # Reads all fields from JSON and sets global vars for menu display
    NXED_SSH_USER=$(_nxedit_json get "NX_SSH_USER")
    NXED_PROXY_HOST=$(_nxedit_json get "NX_LOCAL_PROXY_HOST")
    NXED_PROXY_PORT=$(_nxedit_json get "NX_LOCAL_PROXY_PORT")
    NXED_TEST_URL=$(_nxedit_json get "NX_TEST_URL")
    NXED_TTL=$(_nxedit_json get "NX_DEFAULT_TTL_HOURS")
    NXED_GW_SOCKS=$(_nxedit_json get "NX_GATEWAY_SOCKS_PORT")
    NXED_GW_HTTP=$(_nxedit_json get "NX_GATEWAY_HTTP_PORT")
    NXED_GW_TEST_URL=$(_nxedit_json get "NX_GATEWAY_TEST_URL")
    NXED_PROXY_PORTS=$(_nxedit_json get "NX_PROXY_PORTS")
    NXED_GW_CLIENT_PORTS=$(_nxedit_json get "NX_GATEWAY_CLIENT_PORTS")
    NXED_SSH_PORTS=$(_nxedit_json get "NX_SERVER_SSH_PORTS")
}

_nxedit_show_menu() {
    _nxedit_read_all
    _nxedit_menu_header

    # Display simple fields 1-8
    local _disp
    _disp="${NXED_SSH_USER:-?}";          printf "  \033[1;33m1)\033[0m %-26s \033[1;36m%s\033[0m\n" "NX_SSH_USER" "$_disp"
    _disp="${NXED_PROXY_HOST:-?}";        printf "  \033[1;33m2)\033[0m %-26s \033[1;36m%s\033[0m\n" "NX_LOCAL_PROXY_HOST" "$_disp"
    _disp="${NXED_PROXY_PORT:-?}";        printf "  \033[1;33m3)\033[0m %-26s \033[1;36m%s\033[0m\n" "NX_LOCAL_PROXY_PORT" "$_disp"
    _disp="${NXED_TEST_URL:-?}";          printf "  \033[1;33m4)\033[0m %-26s \033[1;36m%s\033[0m\n" "NX_TEST_URL" "$_disp"
    _disp="${NXED_TTL:-?}";               printf "  \033[1;33m5)\033[0m %-26s \033[1;36m%s\033[0m\n" "NX_DEFAULT_TTL_HOURS" "$_disp"
    _disp="${NXED_GW_SOCKS:-?}";          printf "  \033[1;33m6)\033[0m %-26s \033[1;36m%s\033[0m\n" "NX_GATEWAY_SOCKS_PORT" "$_disp"
    _disp="${NXED_GW_HTTP:-?}";           printf "  \033[1;33m7)\033[0m %-26s \033[1;36m%s\033[0m\n" "NX_GATEWAY_HTTP_PORT" "$_disp"
    _disp="${NXED_GW_TEST_URL:-?}";       printf "  \033[1;33m8)\033[0m %-26s \033[1;36m%s\033[0m\n" "NX_GATEWAY_TEST_URL" "$_disp"

    echo -e "\033[30m──────────────────── Array Fields ─────────────────────\033[0m"

    # Display proxy ports array (compact)
    local _pp_count
    _pp_count=$(python3 -c "import json,sys; print(len(json.loads(sys.argv[1])))" "${NXED_PROXY_PORTS:-[]}" 2>/dev/null || echo "0")
    printf "  \033[1;33m9)\033[0m %-26s \033[1;36m%s\033[0m (\033[30m%d ports\033[0m)\n" \
        "NX_PROXY_PORTS" "${NXED_PROXY_PORTS:-[]}" "$_pp_count"

    local _gc_count
    _gc_count=$(python3 -c "import json,sys; print(len(json.loads(sys.argv[1])))" "${NXED_GW_CLIENT_PORTS:-[]}" 2>/dev/null || echo "0")
    printf "  \033[1;33m10)\033[0m %-25s \033[1;36m%s\033[0m (\033[30m%d ports\033[0m)\n" \
        "NX_GATEWAY_CLIENT_PORTS" "${NXED_GW_CLIENT_PORTS:-[]}" "$_gc_count"

    echo -e "\033[30m─────────────────── Complex Fields ────────────────────\033[0m"

    local _ssh_count
    _ssh_count=$(python3 -c "import json,sys; d=json.loads(sys.argv[1]); print(len(d))" "$NXED_SSH_PORTS" 2>/dev/null || echo "0")
    printf "  \033[1;33m11)\033[0m %-25s \033[1;36m%d servers\033[0m\n" "NX_SERVER_SSH_PORTS" "$_ssh_count"

    _nxedit_menu_footer
}

# ─── Simple field editor (string/number) ────────────────────────────────

_nxedit_edit_simple() {
    local _key="$1" _label="$2" _type="$3" _current _new _valid
    _current=$(_nxedit_json get "$_key")

    echo ""
    echo -e "\033[1;37mEditing: \033[1;36m${_label}\033[0m"
    echo -e "  Current: \033[1;33m${_current}\033[0m"
    echo -e "  Type:    \033[30m${_type}\033[0m"
    echo -e "  (\033[30mEnter to keep current, Ctrl-C to cancel\033[0m)"
    echo ""
    read -rp "  New value: " _new

    [ -z "$_new" ] && { echo -e "  \033[30m▸ Unchanged\033[0m"; return 0; }

    # Validate based on type
    _valid=1
    case "$_type" in
        port)
            _nx_valid_port "$_new" || _valid=0 ;;
        number)
            [[ "$_new" =~ ^(0|[1-9][0-9]{0,8})$ ]] || _valid=0 ;;
        ip)
            [[ "$_new" =~ ^[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}$ ]] || _valid=0 ;;
        url)
            python3 - "$_new" <<'PYEOF' || _valid=0
import sys
from urllib.parse import urlsplit

address = sys.argv[1]
try:
    parsed = urlsplit(address)
    if (
        not address.isprintable()
        or parsed.scheme not in ("http", "https")
        or not parsed.hostname
    ):
        sys.exit(1)
except ValueError:
    sys.exit(1)
PYEOF
            ;;
        string)
            [[ "$_new" =~ ^[a-zA-Z0-9_][a-zA-Z0-9_.-]*$ ]] || _valid=0 ;;
    esac

    if [ "$_valid" -eq 0 ]; then
        echo -e "  \033[0;31m✘ Invalid value for type '${_type}'\033[0m"
        return 1
    fi

    _nxedit_json set "$_key" "$_new"
    echo -e "  \033[1;32m✔ Updated: ${_label} = ${_new}\033[0m"
}

# ─── Array field editor (ports list) ────────────────────────────────────

_nxedit_edit_array() {
    local _key="$1" _label="$2" _json

    while true; do
        _json=$(_nxedit_json get "$_key")
        local _count
        _count=$(python3 -c "import json,sys; print(len(json.loads(sys.argv[1])))" "$_json" 2>/dev/null || echo "0")

        echo ""
        echo -e "\033[1;37;45m  ${_label} (${_count} ports)  \033[0m"
        echo -e "  Current: \033[1;36m${_json}\033[0m"
        echo ""
        echo -e "  \033[1;33ma)\033[0m Add a port"
        echo -e "  \033[1;33md)\033[0m Delete a port"
        echo -e "  \033[1;33ms)\033[0m Set all (replace entire list)"
        echo -e "  \033[1;33mq)\033[0m Back to main menu"
        echo ""
        read -rp "  Select: " _act

        case "$_act" in
            a)
                read -rp "    Port number (1-65535): " _port
                if _nx_valid_port "$_port"; then
                    python3 -c "
import json, sys
f=sys.argv[1]; k=sys.argv[2]; p=int(sys.argv[3])
with open(f) as fh: d=json.load(fh)
arr=list(d.get(k,[]))
if p not in arr: arr.append(p)
d[k]=arr
with open(f,'w') as fh:
    json.dump(d,fh,indent=4,ensure_ascii=False)
    fh.write('\n')
print('OK')
" "$_NX_INFO_FILE" "$_key" "$_port" && echo -e "    \033[1;32m✔ Added port ${_port}\033[0m"
                else
                    echo -e "    \033[0;31m✘ Invalid port number\033[0m"
                fi
                ;;
            d)
                python3 -c "
import json, sys
f=sys.argv[1]; k=sys.argv[2]
with open(f) as fh: d=json.load(fh)
arr=list(d.get(k,[]))
for i,p in enumerate(arr): print(f'{i+1}) {p}')
" "$_NX_INFO_FILE" "$_key"
                if [ "$_count" -gt 1 ]; then
                    read -rp "    Delete which number? (1-${_count}): " _idx
                    if [[ "$_idx" =~ ^[0-9]+$ ]] && (( _idx >= 1 && _idx <= _count )); then
                        python3 -c "
import json, sys
f=sys.argv[1]; k=sys.argv[2]; idx=int(sys.argv[3])-1
with open(f) as fh: d=json.load(fh)
arr=list(d.get(k,[]))
removed=arr.pop(idx)
d[k]=arr
with open(f,'w') as fh:
    json.dump(d,fh,indent=4,ensure_ascii=False)
    fh.write('\n')
print(removed)
" "$_NX_INFO_FILE" "$_key" "$_idx" 2>/dev/null && echo -e "    \033[1;32m✔ Deleted\033[0m"
                    else
                        echo -e "    \033[0;31m✘ Invalid selection\033[0m"
                    fi
                else
                    echo "Keep at least one port, or use Set all to replace it."
                fi
                ;;
            s)
                read -rp "    Comma-separated port list (e.g. 1080,1081,1082): " _raw
                if [ -n "$_raw" ]; then
                    local _json_arr
                    if _json_arr=$(python3 -c '
import json
import re
import sys

items = [p.strip() for p in sys.argv[1].split(",")]
if not all(re.fullmatch(r"[1-9][0-9]{0,4}", p) and int(p) <= 65535
           for p in items):
    sys.exit(1)
print(json.dumps([int(p) for p in items]))
' "$_raw"); then
                        _nxedit_json set "$_key" "$_json_arr" && echo -e "    \033[1;32m✔ Updated\033[0m"
                    else
                        echo -e "    \033[0;31m✘ Invalid format\033[0m"
                    fi
                fi
                ;;
            q|Q) return 0 ;;
            *) echo -e "    \033[0;31m✘ Unknown option\033[0m" ;;
        esac
    done
}

# ─── SSH server config editor ───────────────────────────────────────────

_nxedit_edit_ssh() {
    local _key="NX_SERVER_SSH_PORTS"

    while true; do
        echo ""
        echo -e "\033[1;37;45m  SSH Server Configuration  \033[0m"
        echo ""

        # List current servers
        python3 -c "
import json, sys
f=sys.argv[1]; k=sys.argv[2]
with open(f) as fh: d=json.load(fh)
servers=d.get(k,{})
if not servers:
    print('  \033[30m(no servers configured)\033[0m')
else:
    for i,(name,val) in enumerate(servers.items(),1):
        addr=val[0] if isinstance(val,list) else str(val)
        role=val[1] if isinstance(val,list) and len(val)>1 else 1
        role_str='\033[1;35mGATEWAY\033[0m' if role==0 else '\033[1;36mCLIENT\033[0m'
        print(f'  \033[1;33m{i})\033[0m  \033[1;37m{name:<20s}\033[0m {addr:<22s} [{role_str}]')
" "$_NX_INFO_FILE" "$_key"

        echo ""
        echo -e "  \033[1;33ma)\033[0m Add server"
        echo -e "  \033[1;33md)\033[0m Delete server"
        echo -e "  \033[1;33me)\033[0m Edit server (change hostname/IP/port/role)"
        echo -e "  \033[1;33mq)\033[0m Back to main menu"
        echo ""
        read -rp "  Select: " _act

        case "$_act" in
            a)
                echo ""
                local _hname _ip _port _role
                read -rp "  Hostname (e.g. pr4090-2213): " _hname
                [[ "$_hname" =~ ^[a-zA-Z0-9_][a-zA-Z0-9_.-]*$ ]] || { echo "Invalid hostname"; continue; }
                read -rp "  IP address: " _ip
                [[ "$_ip" =~ ^[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}$ ]] || { echo -e "  \033[0;31m✘ Invalid IP\033[0m"; continue; }
                read -rp "  SSH port (1-65535): " _port
                _nx_valid_port "$_port" || { echo -e "  \033[0;31m✘ Invalid port\033[0m"; continue; }
                echo ""
                echo -e "  Role:"
                echo -e "    \033[1;33m0)\033[0m Gateway  — provides internet access to clients"
                echo -e "    \033[1;33m1)\033[0m Client   — connects through gateway (default)"
                read -rp "  Role (0/1, default=1): " _role
                _role="${_role:-1}"
                [[ "$_role" =~ ^[01]$ ]] || { echo -e "  \033[0;31m✘ Invalid role (use 0 or 1)\033[0m"; continue; }

                # Check if exists
                local _exists
                _exists=$(python3 -c "
import json, sys
f=sys.argv[1]; name=sys.argv[2]
with open(f) as fh: d=json.load(fh)
print('yes' if name in d.get('NX_SERVER_SSH_PORTS',{}) else 'no')
" "$_NX_INFO_FILE" "$_hname")

                if [ "$_exists" = "yes" ]; then
                    echo -e "  \033[1;33m▸ ${_hname} already exists, overwriting\033[0m"
                fi

                python3 -c "
import json, sys
f=sys.argv[1]; name=sys.argv[2]; addr=sys.argv[3]; role=int(sys.argv[4])
with open(f) as fh: d=json.load(fh)
d.setdefault('NX_SERVER_SSH_PORTS',{})[name]=[addr,role]
with open(f,'w') as fh:
    json.dump(d,fh,indent=4,ensure_ascii=False)
    fh.write('\n')
" "$_NX_INFO_FILE" "$_hname" "${_ip}:${_port}" "$_role" \
                    && echo -e "  \033[1;32m✔ Added: ${_hname} → ${_ip}:${_port} (role=${_role})\033[0m"
                ;;
            d)
                local _count
                _count=$(python3 -c "
import json, sys
with open(sys.argv[1]) as fh: d=json.load(fh)
print(len(d.get('NX_SERVER_SSH_PORTS',{})))
" "$_NX_INFO_FILE")
                if [ "$_count" -eq 0 ]; then
                    echo -e "  \033[30m▸ No servers to delete\033[0m"
                    continue
                fi
                read -rp "  Delete which number? (1-${_count}): " _idx
                if [[ "$_idx" =~ ^[0-9]+$ ]] && (( _idx >= 1 && _idx <= _count )); then
                    python3 -c "
import json, sys
f=sys.argv[1]; idx=int(sys.argv[2])-1
with open(f) as fh: d=json.load(fh)
servers=d.get('NX_SERVER_SSH_PORTS',{})
name=list(servers.keys())[idx]
del servers[name]
d['NX_SERVER_SSH_PORTS']=servers
with open(f,'w') as fh:
    json.dump(d,fh,indent=4,ensure_ascii=False)
    fh.write('\n')
print(name)
" "$_NX_INFO_FILE" "$_idx" 2>/dev/null && echo -e "  \033[1;32m✔ Deleted\033[0m"
                else
                    echo -e "  \033[0;31m✘ Invalid selection\033[0m"
                fi
                ;;
            e)
                local _count
                _count=$(python3 -c "
import json, sys
with open(sys.argv[1]) as fh: d=json.load(fh)
print(len(d.get('NX_SERVER_SSH_PORTS',{})))
" "$_NX_INFO_FILE")
                if [ "$_count" -eq 0 ]; then
                    echo -e "  \033[30m▸ No servers to edit\033[0m"
                    continue
                fi
                read -rp "  Edit which number? (1-${_count}): " _idx
                if [[ "$_idx" =~ ^[0-9]+$ ]] && (( _idx >= 1 && _idx <= _count )); then
                    # Get current values
                    local _cur_info
                    _cur_info=$(python3 -c "
import json, sys
f=sys.argv[1]; idx=int(sys.argv[2])-1
with open(f) as fh:
    servers=list(json.load(fh).get('NX_SERVER_SSH_PORTS',{}).items())
name,val=servers[idx]
addr=val[0] if isinstance(val,list) else str(val)
role=val[1] if isinstance(val,list) and len(val)>1 else 1
ip=addr.rsplit(':',1)[0] if ':' in addr else addr
port=addr.rsplit(':',1)[1] if ':' in addr else '22'
print(f'{name}|{ip}|{port}|{role}')
" "$_NX_INFO_FILE" "$_idx")
                    local _cur_name="${_cur_info%%|*}"; _cur_info="${_cur_info#*|}"
                    local _cur_ip="${_cur_info%%|*}";   _cur_info="${_cur_info#*|}"
                    local _cur_port="${_cur_info%%|*}"; local _cur_role="${_cur_info##*|}"

                    echo ""
                    echo -e "  \033[30mEditing: ${_cur_name}\033[0m"
                    echo -e "  \033[30m(Enter to keep current value)\033[0m"
                    echo ""

                    local _n_name _n_ip _n_port _n_role
                    read -rp "  Hostname [${_cur_name}]: " _n_name
                    _n_name="${_n_name:-$_cur_name}"

                    [[ "$_n_name" =~ ^[a-zA-Z0-9_][a-zA-Z0-9_.-]*$ ]] || { echo "Invalid hostname"; continue; }
                    read -rp "  IP [${_cur_ip}]: " _n_ip
                    _n_ip="${_n_ip:-$_cur_ip}"
                    [[ "$_n_ip" =~ ^[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}$ ]] || { echo -e "  \033[0;31m✘ Invalid IP\033[0m"; continue; }

                    read -rp "  SSH port [${_cur_port}]: " _n_port
                    _n_port="${_n_port:-$_cur_port}"
                    _nx_valid_port "$_n_port" || { echo -e "  \033[0;31m✘ Invalid port\033[0m"; continue; }

                    read -rp "  Role (0=gateway 1=client) [${_cur_role}]: " _n_role
                    _n_role="${_n_role:-$_cur_role}"
                    [[ "$_n_role" =~ ^[01]$ ]] || { echo -e "  \033[0;31m✘ Invalid role\033[0m"; continue; }

                    # Delete old, add new (in case name changed)
                    python3 -c "
import json, sys
f=sys.argv[1]; old=sys.argv[2]; name=sys.argv[3]; addr=sys.argv[4]; role=int(sys.argv[5])
with open(f) as fh: d=json.load(fh)
servers=d.setdefault('NX_SERVER_SSH_PORTS',{})
if old in servers: del servers[old]
servers[name]=[addr,role]
with open(f,'w') as fh:
    json.dump(d,fh,indent=4,ensure_ascii=False)
    fh.write('\n')
" "$_NX_INFO_FILE" "$_cur_name" "$_n_name" "${_n_ip}:${_n_port}" "$_n_role" \
                        && echo -e "  \033[1;32m✔ Updated: ${_n_name} → ${_n_ip}:${_n_port} (role=${_n_role})\033[0m"
                else
                    echo -e "  \033[0;31m✘ Invalid selection\033[0m"
                fi
                ;;
            q|Q) return 0 ;;
            *) echo -e "  \033[0;31m✘ Unknown option\033[0m" ;;
        esac
    done
}

# ─── Main nxedit entry point ────────────────────────────────────────────

nxedit() {
    # Quick shortcuts (backward compatible)
    if [ "$1" = "-a" ] || [ "$1" = "--add" ]; then
        _nxedit_edit_ssh
        return $?
    elif [ "$1" = "-d" ] || [ "$1" = "--del" ]; then
        _nxedit_edit_ssh
        return $?
    elif [ -n "$1" ] && [ "$1" != "-h" ] && [ "$1" != "--help" ]; then
        echo -e "\033[1;33m▸ Unknown option: $1\033[0m"
        echo -e "  Usage: nxedit           → interactive editor"
        echo -e "         nxedit -a | -d   → quick SSH server add/delete"
        return 1
    fi

    if [ ! -f "$_NX_INFO_FILE" ]; then
        echo -e "\033[0;31m✘ Config file not found: ${_NX_INFO_FILE}\033[0m"
        echo -e "  Run nxinit.sh first or create it manually."
        return 1
    fi

    if [ ! -w "$_NX_INFO_FILE" ]; then
        echo -e "\033[1;33m⚠ Config file is read-only. Changes will fail.\033[0m"
    fi

    local _choice
    while true; do
        _nxedit_show_menu
        echo ""
        read -rp "  Select [1-11/r/h/q]: " _choice

        case "$_choice" in
            1)  _nxedit_edit_simple "NX_SSH_USER"           "NX_SSH_USER"           "string" ;;
            2)  _nxedit_edit_simple "NX_LOCAL_PROXY_HOST"   "NX_LOCAL_PROXY_HOST"   "ip" ;;
            3)  _nxedit_edit_simple "NX_LOCAL_PROXY_PORT"   "NX_LOCAL_PROXY_PORT"   "port" ;;
            4)  _nxedit_edit_simple "NX_TEST_URL"           "NX_TEST_URL"           "url" ;;
            5)  _nxedit_edit_simple "NX_DEFAULT_TTL_HOURS"  "NX_DEFAULT_TTL_HOURS"  "number" ;;
            6)  _nxedit_edit_simple "NX_GATEWAY_SOCKS_PORT" "NX_GATEWAY_SOCKS_PORT" "port" ;;
            7)  _nxedit_edit_simple "NX_GATEWAY_HTTP_PORT"  "NX_GATEWAY_HTTP_PORT"  "port" ;;
            8)  _nxedit_edit_simple "NX_GATEWAY_TEST_URL"   "NX_GATEWAY_TEST_URL"   "url" ;;
            9)  _nxedit_edit_array  "NX_PROXY_PORTS"        "NX_PROXY_PORTS" ;;
            10) _nxedit_edit_array  "NX_GATEWAY_CLIENT_PORTS" "NX_GATEWAY_CLIENT_PORTS" ;;
            11) _nxedit_edit_ssh ;;
            r|R)
                _nx_load_config || continue
                echo -e "  \033[30m▸ Reloaded from ${_NX_INFO_FILE}\033[0m"

                ;;
            h|H)
                echo ""
                echo -e "  \033[1;37mHelp — nx_info.json Configuration Editor\033[0m"
                echo ""
                echo -e "  \033[1;33mFields 1-8\033[0m   Simple values — edit directly by number"
                echo -e "            Validate: string/ip/port/url/number"
                echo ""
                echo -e "  \033[1;33mFields 9-10\033[0m  Port arrays — sub-menu to add/remove/set-all"
                echo -e "            Used by nxpon (proxy ports) and nxgon (client ports)"
                echo ""
                echo -e "  \033[1;33mField 11\033[0m    SSH server table — add/delete/edit servers"
                echo -e "            Each entry: hostname, IP:port, role (0=gateway, 1=client)"
                echo -e "            \033[1;35mGateway\033[0m: provides internet to other servers (e.g. pr4090-2213)"
                echo -e "            \033[1;36mClient\033[0m:  connects through gateway (e.g. h200-1, h100-1)"
                echo ""
                echo -e "  \033[1;33mChanges\033[0m are written to ${_NX_INFO_FILE} immediately."
                echo -e "  Re-source (\033[30msource ~/.script/swapnx.sh\033[0m) to apply in current shell."
                echo ""
                read -rp "  Press Enter to continue..." _dummy
                ;;
            q|Q)
                echo -e "  \033[30m▸ Exited. Re-source to apply changes:\033[0m"
                echo -e "    \033[1;33msource ~/.script/swapnx.sh\033[0m"
                return 0
                ;;
            *)
                echo -e "  \033[0;31m✘ Invalid choice: ${_choice}\033[0m"
                sleep 1
                ;;
        esac
    done
}

_nxgon_gateway() {
    local _ttl_sec="$1"
    local _port="${NX_GATEWAY_SOCKS_PORT:-9999}"

    if [ -n "$NXG_ACTIVE" ] && [ "$NXG_MODE" = "gateway" ]; then
        if _check_port "$_port"; then
            echo -e "\033[1;33m▸ Gateway already active on port ${_port}\033[0m"
            return 0
        else
            echo -e "\033[1;33m▸ Gateway port ${_port} died, restarting...\033[0m"
            nxgoff
        fi
    fi

    if _check_port "$_port"; then
        printf 'Port %s is already in use. Choose another port in nxedit.\n' "$_port" >&2
        return 1
    fi
    echo -e "\033[1mStarting gateway SOCKS5 proxy...\033[0m"
    if _nxg_forward "$_ttl_sec" "$_port" -D "127.0.0.1:$_port" localhost; then
        printf "  :%-5s \033[1;32m✔ SOCKS5 ready\033[0m\n" "$_port"

        local _http_port="${NX_GATEWAY_HTTP_PORT:-8998}"
        if _check_port "$_http_port"; then
            printf "  :%-5s \033[1;33m▸ HTTP port occupied, skipping converter\033[0m\n" "$_http_port"
        else
            printf "  :%-5s \033[30m○ Starting HTTP→SOCKS5 converter...\033[0m\n" "$_http_port"
            _nxg_start _NXG_CONV_PID "$_ttl_sec" python3 -c '
import select
import socket
import struct
import sys
import threading

MAX_HEADER = 16384
SLOTS = threading.BoundedSemaphore(32)


def receive(stream: socket.socket, size: int) -> bytes:
    data = bytearray()
    while len(data) < size:
        chunk = stream.recv(size - len(data))
        if not chunk:
            raise ConnectionError("Incomplete SOCKS reply")
        data.extend(chunk)
    return bytes(data)


def connect(stream: socket.socket, host: str, port: int) -> None:
    stream.sendall(b"\x05\x01\x00")
    if receive(stream, 2) != b"\x05\x00":
        raise ConnectionError("SOCKS handshake failed")
    address = host.encode("idna")
    request = b"\x05\x01\x00\x03" + bytes([len(address)]) + address
    stream.sendall(request + struct.pack(">H", port))
    reply = receive(stream, 4)
    if reply[:3] != b"\x05\x00\x00":
        raise ConnectionError("SOCKS request failed")
    size = {1: 4, 4: 16}.get(reply[3])
    if reply[3] == 3:
        size = receive(stream, 1)[0]
    if not size:
        raise ConnectionError("Invalid SOCKS reply")
    receive(stream, size + 2)


def relay(client: socket.socket, remote: socket.socket) -> None:
    peers = {client: remote, remote: client}
    while True:
        ready, _, _ = select.select(list(peers), [], [], 30)
        if not ready:
            return
        for stream in ready:
            data = stream.recv(8192)
            if not data:
                return
            peers[stream].sendall(data)


def handle(client: socket.socket, proxy: tuple) -> None:
    try:
        with client:
            client.settimeout(10)
            data = bytearray()
            while b"\r\n\r\n" not in data:
                chunk = client.recv(4096)
                if not chunk:
                    return
                data.extend(chunk)
                if len(data) > MAX_HEADER:
                    client.sendall(b"HTTP/1.0 431\r\n\r\n")
                    return
            header, _, pending = data.partition(b"\r\n\r\n")
            line = header.split(b"\r\n", 1)[0].decode().split()
            if len(line) != 3 or line[0] != "CONNECT":
                client.sendall(b"HTTP/1.0 400\r\n\r\n")
                return
            host, _, port = line[1].rpartition(":")
            if not host or not port.isdecimal() or not 1 <= int(port) <= 65535:
                client.sendall(b"HTTP/1.0 400\r\n\r\n")
                return
            with socket.create_connection(proxy, timeout=10) as remote:
                connect(remote, host, int(port))
                client.sendall(b"HTTP/1.0 200 OK\r\n\r\n")
                if pending:
                    remote.sendall(pending)
                relay(client, remote)
    except (OSError, ValueError):
        # Individual disconnects must not take down the listener.
        return
    finally:
        SLOTS.release()


if __name__ == "__main__":
    socks_address = (sys.argv[1], int(sys.argv[2]))
    with socket.socket() as server:
        server.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        server.bind(("127.0.0.1", int(sys.argv[3])))
        server.listen(32)
        while True:
            connection, _ = server.accept()
            if SLOTS.acquire(blocking=False):
                threading.Thread(
                    target=handle, args=(connection, socks_address), daemon=True
                ).start()
            else:
                connection.close()
' 127.0.0.1 "$_port" "$_http_port"
            sleep 1
            if kill -0 "$_NXG_CONV_PID" 2>/dev/null && _check_port "$_http_port"; then
                printf "  :%-5s \033[1;32m✔ HTTP proxy ready\033[0m\n" "$_http_port"
            else
                printf "  :%-5s \033[1;33m▸ Converter failed, 'http' mode unavailable\033[0m\n" "$_http_port"
                _nxg_stop "$_NXG_CONV_PID"
                _NXG_CONV_PID=""
            fi
        fi

        export NXG_ACTIVE=1
        export NXG_MODE="gateway"
        export NXG_PORT="$_port"
        NXG_GATEWAY="$(hostname)"
        export NXG_GATEWAY

        _nxg_install_cleanup

        echo ""
        echo -e "\033[1;32m✔ Gateway active\033[0m"
        echo -e "  SOCKS5:   \033[1;36msocks5h://127.0.0.1:${_port}\033[0m    (curl/pip/conda)"
        [ -n "$_NXG_CONV_PID" ] && echo -e "  HTTP:     \033[1;36mhttp://127.0.0.1:${_http_port}\033[0m      (npm/npx)"
        echo -e "  Clients:  \033[30mRun 'nxgon [socks5h|http]' on a configured client\033[0m"
    else
        echo 'Gateway start failed. Check that ssh localhost works with a verified host key.' >&2
        return 1
    fi
}

_nxgon_client() {
    local _ttl_sec="$1" _mode="${2:-http}"
    if [ -n "$NXG_ACTIVE" ] && [ "$NXG_MODE" = "client" ]; then
        if _check_port "${NXG_PORT:-0}" && _check_net; then
            echo -e "\033[1;33m▸ Gateway client already active: ${http_proxy}\033[0m"
            return 0
        else
            echo -e "\033[1;33m▸ Stale client state, resetting...\033[0m"
            nxgoff
        fi
    fi

    local _k _gw_name _cp
    local _gateways=()
    for _k in "${!NX_SERVER_ROLE[@]}"; do
        [ "${NX_SERVER_ROLE[$_k]}" = "0" ] && _gateways+=("$_k")
    done

    if [ ${#_gateways[@]} -eq 0 ]; then
        echo -e "\033[0;31m✘ No gateway (role=0) found in NX_SERVER_SSH_PORTS\033[0m"
        return 1
    fi

    local _target_port
    if [ "$_mode" = "http" ]; then
        _target_port="${NX_GATEWAY_HTTP_PORT:-8998}"
    else
        _target_port="${NX_GATEWAY_SOCKS_PORT:-9999}"
    fi
    local _client_ports=("${NX_GATEWAY_CLIENT_PORTS[@]}")

    echo -e "\033[1mConnecting to gateway...\033[0m"

    for _gw_name in "${_gateways[@]}"; do
        local _gw_addr="${NX_SERVER_SSH_ADDR[$_gw_name]}"
        local _gw_ip="${_gw_addr%:*}"
        local _gw_ssh_port="${_gw_addr##*:}"

        printf "\n  \033[1;36m▸ Gateway: %-15s  (%s)\033[0m\n" "$_gw_name" "$_gw_addr"

        if ! _nxg_check_remote "$_gw_ip" "$_gw_ssh_port"; then
            echo 'Verify the gateway host key and configure SSH key login first.' >&2
            continue
        fi

        local _remote_ok=0
        if ssh -o BatchMode=yes -o ConnectTimeout=5 -o StrictHostKeyChecking=yes \
                -p "$_gw_ssh_port" "${NX_SSH_USER}@${_gw_ip}" \
                "ss -lnt 2>/dev/null | grep -q ':${_target_port} '" 2>/dev/null; then
            _remote_ok=1
        fi

        if [ "$_remote_ok" -eq 0 ]; then
            echo -e "  \033[1;33m▸ Gateway port :${_target_port} not running\033[0m"
            echo -e "    Run '\033[1;33mnxgon\033[0m' on \033[1;36m${_gw_name}\033[0m first"
            continue
        fi

        echo -e "  \033[1mScanning client ports...\033[0m"
        local found_port="" suggest_port=""
        for _cp in "${_client_ports[@]}"; do
            if _check_port "$_cp"; then
                printf "  :%-5s \033[1;33m▸ In use\033[0m\n" "$_cp"
            else
                printf "  :%-5s \033[30m○ Free\033[0m\n" "$_cp"
                [ -z "$suggest_port" ] && suggest_port="$_cp"
            fi
        done

        if [ -z "$suggest_port" ]; then
            echo -e "  \033[1;33m▸ All client ports occupied\033[0m"
            continue
        fi

        found_port="$suggest_port"
        printf "  :%-5s \033[30m○ Establishing SSH forward...\033[0m\n" "$found_port"

        if ! _nxg_forward "$_ttl_sec" "$found_port" \
            -L "127.0.0.1:${found_port}:127.0.0.1:${_target_port}" \
            -p "$_gw_ssh_port" "${NX_SSH_USER}@${_gw_ip}"; then
            printf "  :%-5s \033[0;31m✘ Tunnel failed\033[0m\n" "$found_port"
            continue
        fi

        local _pxy="${_mode}://127.0.0.1:${found_port}"

        local _test_ok=0 _retry=0
        while [ $_retry -lt 3 ]; do
            _retry=$(( _retry + 1 ))
            if curl -Is --connect-timeout 3 --max-time 5 \
                    --proxy "${_mode}://127.0.0.1:${found_port}" "${NX_GATEWAY_TEST_URL}" >/dev/null 2>&1; then
                _test_ok=1
                break
            fi
            [ $_retry -lt 3 ] && sleep 1
        done

        if [ "$_test_ok" -eq 1 ]; then
            printf "  :%-5s \033[1;32m✔ Tunnel ready\033[0m\n" "$found_port"

            _nx_set_proxy gateway "$_pxy"
            export NXG_ACTIVE=1
            export NXG_MODE="client"
            export NXG_PORT="$found_port"
            export NXG_GATEWAY="$_gw_name"
            export NXG_PROXY_MODE="$_mode"
            _nxg_install_cleanup

            echo ""
            echo -e "\033[1;32m✔ Gateway connected\033[0m"
            echo -e "  Gateway:   \033[1;36m${_gw_name} (${_gw_addr})\033[0m"
            echo -e "  Proxy:     \033[30m${_pxy}\033[0m"
            echo -e "  Topology:  \033[30m$(hostname) → ${_gw_name} → Internet\033[0m"
            return 0
        else
            printf "  :%-5s \033[1;33m▸ Tunnel up but proxy unreachable\033[0m\n" "$found_port"
            _nxg_stop "$_NXG_SSH_PID"
            _NXG_SSH_PID=""
        fi
    done

    echo -e "\n\033[0;31m✘ All gateways failed\033[0m"
    return 1
}

nxgon() {
    local _arg _hostname _role _ttl_raw="" _mode="http"

    for _arg in "$@"; do
        case "$_arg" in
            socks5h|socks5|http) _mode="$_arg" ;;
            a)   _ttl_raw="a" ;;
            [0-9]*h|[0-9]*m|[0-9]*s|[0-9]*) _ttl_raw="$_arg" ;;
            *)   echo -e "\033[1;33m▸ Unknown argument: $_arg\033[0m"; return 1 ;;
        esac
    done

    _hostname="$(hostname)"
    _role="${NX_SERVER_ROLE[$_hostname]:-}"

    if [ -z "$_role" ]; then
        echo -e "\033[0;31m✘ Host '${_hostname}' not in NX_SERVER_SSH_PORTS\033[0m"
        echo -e "  Use \033[1;33mnxedit -a\033[0m to add it."
        return 1
    fi

    local _ttl_sec
    _ttl_sec=$(_nx_parse_ttl "$_ttl_raw")
    if [ "$_ttl_sec" = "-1" ]; then
        echo -e "\033[1;33m▸ Invalid TTL: ${_ttl_raw} (e.g. 4, 4h, 30m, 600s, a)\033[0m"; return 1
    fi

    if [ "$_role" = "0" ]; then
        _nxgon_gateway "$_ttl_sec"
    else
        _nxgon_client "$_ttl_sec" "$_mode"
    fi
}

nxgoff() {
    local _mode="${NXG_MODE:-}"
    _nxg_stop "$_NXG_CONV_PID"
    _nxg_stop "$_NXG_SSH_PID"
    _NXG_CONV_PID=""
    _NXG_SSH_PID=""

    if [ -z "$NXG_ACTIVE" ]; then
        echo -e "\033[30m▸ No active gateway tunnel\033[0m"
        return 0
    fi

    if [ "$_mode" = "client" ]; then
        _nx_set_proxy gateway ""
    fi
    if [[ -n "${_NXG_EXIT_TRAP:-}" && $(trap -p EXIT) == "${_NXG_EXIT_TRAP:-}" ]]; then
        trap - EXIT
    fi
    _NXG_EXIT_TRAP=""

    NXG_ACTIVE="" NXG_MODE="" NXG_PORT="" NXG_GATEWAY="" NXG_PROXY_MODE=""

    echo -e "\033[1;35m✔ Gateway tunnel cleared (mode: ${_mode})\033[0m"
}

nxhelp() {
    local C_R="\033[0m"
    local C_B="\033[1m"
    local C_GRY="\033[90m"
    local C_CYN="\033[36m"
    local DIV="${C_GRY}---------------------------------------------------------${C_R}"

    echo ""
    printf "  ${C_B}%-11s %-18s %s${C_R}\n" "Command" "Arguments" "Description"
    echo -e "$DIV"
    printf "  ${C_CYN}❯${C_R} %-10s %-18s %s\n" "nxpon"   "[mode] [ttl]"     "Start proxy; ttl: 4/4h/30m/600s/a (default 12h)"
    printf "  ${C_CYN}❯${C_R} %-10s %-18s %s\n" "nxpoff"  "-"                "Restore proxy settings; stop local SSH on your PC"
    printf "  ${C_CYN}❯${C_R} %-10s %-18s %s\n" "nxgon"   "[mode] [ttl]"     "Start the gateway or connect as a client"
    printf "  ${C_CYN}❯${C_R} %-10s %-18s %s\n" "nxgoff"  "-"                "Stop gateway tunnel and clear proxy"
    printf "  ${C_CYN}❯${C_R} %-10s %-18s %s\n" "nxmon"   "<rport> [lport] [ttl]" "Set port mapping and print local SSH command"
    printf "  ${C_CYN}❯${C_R} %-10s %-18s %s\n" "nxmoff"  "-"                "Clear port mapping"
    printf "  ${C_CYN}❯${C_R} %-10s %-18s %s\n" "nxrun"   "[mode] <cmd>"     "Run command under proxy, auto-off after"
    printf "  ${C_CYN}❯${C_R} %-10s %-18s %s\n" "nxedit"  "[-a|-d]"          "Interactive nx_info.json config editor (all fields)"
    printf "  ${C_CYN}❯${C_R} %-10s %-18s %s\n" "nxstatus" "[-w]"            "Full status overview; -w for live refresh"
    printf "  ${C_CYN}❯${C_R} %-10s %-18s %s\n" "nxhelp"  "-"                "Show this help table"
    echo ""
}
