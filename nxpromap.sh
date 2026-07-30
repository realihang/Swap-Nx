#!/usr/bin/env bash

_NX_INFO_FILE="$(dirname "${BASH_SOURCE[0]}")/nx_info.json"
declare -A NX_SERVER_SSH_PORTS NX_SERVER_SSH_ADDR NX_SERVER_ROLE

if [ -f "$_NX_INFO_FILE" ]; then
    eval "$(python3 -c '
import json, sys
d = json.load(open(sys.argv[1]))
u   = d.get("NX_SSH_USER", "")
h   = d.get("NX_LOCAL_PROXY_HOST", "127.0.0.1")
p   = str(d.get("NX_LOCAL_PROXY_PORT", "7890"))
pts = " ".join(str(x) for x in d.get("NX_PROXY_PORTS", [1080,1081,1082,1083]))
url = d.get("NX_TEST_URL", "https://www.google.com")
gs  = str(d.get("NX_GATEWAY_SOCKS_PORT", "9999"))
gh  = str(d.get("NX_GATEWAY_HTTP_PORT", "8998"))
gc  = " ".join(str(x) for x in d.get("NX_GATEWAY_CLIENT_PORTS", [9998,9997,9996,9995]))
gt  = d.get("NX_GATEWAY_TEST_URL", "https://www.baidu.com")
ttl = str(d.get("NX_DEFAULT_TTL_HOURS", "12"))
ssh = d.get("NX_SERVER_SSH_PORTS", {})
for k, v in ssh.items():
    if isinstance(v, list):
        addr = v[0]
        role = str(v[1]) if len(v) > 1 else "1"
    else:
        addr = str(v)
        role = "1"
    print("NX_SERVER_SSH_ADDR[\""+k+"\"]=\""+addr+"\"")
    print("NX_SERVER_ROLE[\""+k+"\"]=\""+role+"\"")
    print("NX_SERVER_SSH_PORTS[\""+k+"\"]=\""+addr+"\"")
print("NX_SSH_USER=\""         + u    + "\"")
print("NX_LOCAL_PROXY_HOST=\"" + h    + "\"")
print("NX_LOCAL_PROXY_PORT=\"" + p    + "\"")
print("NX_PROXY_PORTS=("       + pts  + ")")
print("NX_TEST_URL=\""         + url  + "\"")
print("NX_GATEWAY_SOCKS_PORT=" + gs)
print("NX_GATEWAY_HTTP_PORT=" + gh)
print("NX_GATEWAY_CLIENT_PORTS=(" + gc + ")")
print("NX_GATEWAY_TEST_URL=\"" + gt + "\"")
print("NX_DEFAULT_TTL_HOURS=" + ttl)
' "$_NX_INFO_FILE")" \
    || echo -e "\033[0;31m✘ Config parse failed: ${_NX_INFO_FILE}\033[0m" >&2
else
    echo -e "\033[0;31m✘ Config file not found: ${_NX_INFO_FILE}. Run nxinit.sh first.\033[0m" >&2
fi

export NX_ACTIVE_PROXY_PORT=""
export NX_CUR_MAP_PORT=""
export NX_CUR_MAP_TARGET=""
export NXG_ACTIVE=""
export NXG_MODE=""
export NXG_PORT=""
export NXG_GATEWAY=""
export NXG_PROXY_MODE=""
_NXG_TTL_PID=""
_NXP_TTL_PID=""
_NXM_TTL_PID=""
_NXG_CONV_PID=""
_NX_PREV_RX=0
_NX_PREV_TX=0
_NX_PREV_TS=0

_check_port() { ss -lnt | grep -q ":$1 "; }
_check_net()  { curl -Is --connect-timeout 2 --max-time 3 "$NX_TEST_URL" >/dev/null 2>&1; }

_nx_parse_ttl() {
    local _raw="$1"
    local _def_hrs="${NX_DEFAULT_TTL_HOURS:-12}"

    if [ "$_raw" = "a" ] || [ "$_raw" = "0" ]; then
        echo "0"; return
    fi
    if [ -z "$_raw" ]; then
        echo $(( _def_hrs * 3600 )); return
    fi
    if [[ "$_raw" =~ ^([0-9]+)h$ ]]; then
        echo $(( BASH_REMATCH[1] * 3600 ))
    elif [[ "$_raw" =~ ^([0-9]+)m$ ]]; then
        echo $(( BASH_REMATCH[1] * 60 ))
    elif [[ "$_raw" =~ ^([0-9]+)s$ ]]; then
        echo "${BASH_REMATCH[1]}"
    elif [[ "$_raw" =~ ^[0-9]+$ ]]; then
        echo $(( _raw * 3600 ))
    else
        echo "-1"
    fi
}

_nx_silent_bg() {
    local _cmd="$1" _var="$2" _pid
    exec 3>&2 2>/dev/null
    eval "$_cmd" &
    _pid="$!"
    exec 2>&3 3>&-
    disown "$_pid" 2>/dev/null
    printf -v "$_var" "%s" "$_pid"
}

_nx_spawn_ttl() {
    local _ttl="$1" _port="$2" _label="$3"
    [ "$_ttl" -le 0 ] 2>/dev/null && return 0
    local _h=$(( _ttl / 3600 )) _m=$(( (_ttl % 3600) / 60 ))
    echo -e "  \033[30m⏳ ${_label}: auto-stop in ${_h}h${_m}m\033[0m"
    local _wpid
    _nx_silent_bg '{ sleep "$_ttl" && _kill_ssh_tunnel "$_port" 2>/dev/null && echo -e "\n\033[1;33m⏰ ${_label} auto-stopped (TTL expired)\033[0m"; }' '_wpid'
    case "$_label" in
        nxpon)   _NXP_TTL_PID="$_wpid" ;;
        nxmon)   _NXM_TTL_PID="$_wpid" ;;
        Gateway) _NXG_TTL_PID="$_wpid" ;;
        Client)  _NXG_TTL_PID="$_wpid" ;;
    esac
}

_nx_kill_ttl() {
    local _label="$1" _pid=""
    case "$_label" in
        nxpon) _pid="$_NXP_TTL_PID"; _NXP_TTL_PID="" ;;
        nxmon) _pid="$_NXM_TTL_PID"; _NXM_TTL_PID="" ;;
        nxgon) _pid="$_NXG_TTL_PID"; _NXG_TTL_PID="" ;;
    esac
    [ -n "$_pid" ] && kill "$_pid" 2>/dev/null
}

_nx_clean_hist() {
    local f="$HOME/.bash_history"
    [ -f "$f" ] && sed -i '/^nx/d' "$f"
}

_nx_hint_cmd() {
    local cmd="$1"
    echo -e "  \033[1;33m${cmd}\033[0m"
    local b64
    b64=$(printf '%s' "$cmd" | base64 2>/dev/null) \
        && printf '\033]52;c;%s\a' "$b64" 2>/dev/null \
        && echo -e "  \033[30m(Copied to clipboard)\033[0m\n"
}

_nx_self_addr() {
    python3 -c '
import json, sys
d = json.load(open(sys.argv[1]))
entry = d.get("NX_SERVER_SSH_PORTS", {}).get(sys.argv[2], "")
if isinstance(entry, list):
    addr = entry[0] if entry else ""
else:
    addr = str(entry) if entry else ""
if addr and ":" in addr:
    ip, port = addr.rsplit(":", 1)
    print(ip + " " + port)
else:
    import subprocess
    ips = subprocess.check_output(["hostname", "-I"]).decode().split()
    print((ips[0] if ips else "127.0.0.1") + " 22")
' "$_NX_INFO_FILE" "$(hostname)"
}

_find_ssh_tunnels() {
    local port="$1"
    ps aux | grep -E "ssh.*-[DNRL].*[ :]${port}[ :]" | grep -v grep
}

_find_all_user_tunnels() {
    local user="${1:-$NX_SSH_USER}"
    ps aux | grep -E "ssh.*-[DNRL].*(${user}@|localhost)" | grep -v grep
}

_nx_kill_other_tunnels() {
    local _skip_port="$1" _other _pids _pid
    _other=$(_find_all_user_tunnels | grep -v ":${_skip_port}")
    [ -z "$_other" ] && return 0

    echo -e "\n\033[1;37;41m Warning: Other SSH tunnels detected! \033[0m"
    echo "$_other" | while read -r line; do echo -e "  \033[30m${line}\033[0m"; done
    echo ""
    read -p "Disconnect these tunnels? [y/N] " -n 1 -r
    echo
    if [[ $REPLY =~ ^[Yy]$ ]]; then
        _pids=$(echo "$_other" | awk '{print $2}')
        for _pid in $_pids; do
            kill "$_pid" 2>/dev/null && echo -e "\033[1;32m✔ Disconnected PID: ${_pid}\033[0m"
        done
    fi
}

_kill_ssh_tunnel() {
    local port="$1"
    local pids

    pids=$(_find_ssh_tunnels "$port" | awk '{print $2}')

    if [ -z "$pids" ]; then
        return 1
    fi

    echo -e "\033[1;33m▸ Found SSH tunnel on :${port}, PID: ${pids}\033[0m"

    for pid in $pids; do
        if kill "$pid" 2>/dev/null; then
            echo -e "\033[1;32m✔ SSH tunnel disconnected (PID: ${pid})\033[0m"
        else
            echo -e "\033[0;31m✘ Failed to kill process ${pid} (may need permission)\033[0m"
        fi
    done
}

_nxg_ensure_key() {
    local _key="$HOME/.ssh/id_rsa"
    local _pub="${_key}.pub"
    if [ -f "$_key" ] && [ -f "$_pub" ]; then
        chmod 600 "$_key" 2>/dev/null
        chmod 644 "$_pub" 2>/dev/null
        return 0
    fi
    echo -e "\033[1;33m▸ Generating SSH key pair...\033[0m"
    ssh-keygen -t rsa -N "" -f "$_key" -q && \
        { chmod 600 "$_key"; chmod 644 "$_pub"; \
          echo -e "\033[1;32m✔ SSH key generated\033[0m"; } || \
        { echo -e "\033[0;31m✘ SSH key generation failed\033[0m"; return 1; }
}

_nxg_ensure_local_auth() {
    _nxg_ensure_key || return 1
    if ssh -o BatchMode=yes -o ConnectTimeout=3 -o StrictHostKeyChecking=no localhost true 2>/dev/null; then
        return 0
    fi
    echo -e "\033[1;33m▸ Adding key to authorized_keys for localhost...\033[0m"
    [ -d "$HOME/.ssh" ] || mkdir -p "$HOME/.ssh"
    cat "$HOME/.ssh/id_rsa.pub" >> "$HOME/.ssh/authorized_keys" 2>/dev/null
    chmod 700 "$HOME/.ssh" 2>/dev/null
    chmod 600 "$HOME/.ssh/authorized_keys" 2>/dev/null
    if ssh -o BatchMode=yes -o ConnectTimeout=3 -o StrictHostKeyChecking=no localhost true 2>/dev/null; then
        echo -e "\033[1;32m✔ Local key auth ready\033[0m"
    else
        echo -e "\033[1;33m▸ Local key auth may still need password (sshd config?)\033[0m"
        return 1
    fi
}

_nxg_check_remote() {
    local _ip="$1" _port="$2"
    ssh -o BatchMode=yes -o ConnectTimeout=5 -o StrictHostKeyChecking=no \
        -p "$_port" "${NX_SSH_USER}@${_ip}" true 2>/dev/null
}

_nxg_try_copy_id() {
    local _ip="$1" _port="$2"
    echo -e "\033[1;33m▸ Attempting ssh-copy-id to ${_ip}:${_port}...\033[0m"
    if command -v ssh-copy-id >/dev/null 2>&1; then
        ssh-copy-id -o StrictHostKeyChecking=no -p "$_port" "${NX_SSH_USER}@${_ip}" 2>/dev/null && \
            { echo -e "\033[1;32m✔ Key copied\033[0m"; return 0; }
    fi
    return 1
}

nxpon() {
    set +m
    local WAIT_MODE=1
    local MODE="http"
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
        echo -e "\033[1;33m▸ Proxy already active: http://127.0.0.1:$NX_ACTIVE_PROXY_PORT\033[0m"
        return 0
    fi

    local _self_ip _self_ssh_port
    read -r _self_ip _self_ssh_port < <(_nx_self_addr)

    echo -e "\033[1mScanning proxy ports...\033[0m"
    local found_port="" suggest_port=""
    for port in "${NX_PROXY_PORTS[@]}"; do
        if _check_port "$port"; then
            if curl -Is --connect-timeout 2 --max-time 3 \
                    --proxy "socks5h://127.0.0.1:$port" \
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
            _nx_hint_cmd "ssh -N -R ${suggest_port}:${NX_LOCAL_PROXY_HOST}:${NX_LOCAL_PROXY_PORT} ${NX_SSH_USER}@${_self_ip} -p ${_self_ssh_port}"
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
                                --proxy "socks5h://127.0.0.1:$port" \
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

    export _OLD_HTTP_PROXY="$http_proxy"
    export _OLD_HTTPS_PROXY="$https_proxy"
    export _OLD_ALL_PROXY="$ALL_PROXY"
    export NX_ACTIVE_PROXY_PORT="$found_port"
    export http_proxy="$P_URL"
    export https_proxy="$P_URL"
    export ALL_PROXY="$P_URL"

    trap 'nxpoff >/dev/null 2>&1' EXIT

    _nx_spawn_ttl "$_ttl_sec" "$found_port" "nxpon"

    echo ""
    [ "$found_port" != "${NX_PROXY_PORTS[0]}" ] && \
        echo -e "\033[1;33m▸ Port ${NX_PROXY_PORTS[0]} occupied, switched to :${found_port}\033[0m"
    echo -e "\033[1;32m✔ Proxy active\033[0m  \033[30m$P_URL  Connection OK\033[0m"
}

nxpoff() {
    local was_active="no"
    local active_port="$NX_ACTIVE_PROXY_PORT"

    _nx_kill_ttl "nxpon"

    if [ -n "$http_proxy" ]; then
        was_active="yes"
        [ -n "$_OLD_HTTP_PROXY" ]  && export http_proxy="$_OLD_HTTP_PROXY"   || unset http_proxy
        [ -n "$_OLD_HTTPS_PROXY" ] && export https_proxy="$_OLD_HTTPS_PROXY" || unset https_proxy
        [ -n "$_OLD_ALL_PROXY" ]   && export ALL_PROXY="$_OLD_ALL_PROXY"     || unset ALL_PROXY
        unset _OLD_HTTP_PROXY _OLD_HTTPS_PROXY _OLD_ALL_PROXY NX_ACTIVE_PROXY_PORT
        trap - EXIT
    fi

    _nx_clean_hist

    if [ -n "$active_port" ]; then
        echo ""
        if _find_ssh_tunnels "$active_port" >/dev/null; then
            _kill_ssh_tunnel "$active_port"
        fi

        _nx_kill_other_tunnels "$active_port"
    fi

    if [ "$was_active" = "yes" ]; then
        echo -e "\033[1;35m✔ Proxy cleared\033[0m"
    else
        echo -e "\033[30m▸ No active proxy\033[0m"
    fi
}

nxmon() {
    set +m
    local _rmt_port="" _lcl_port="" _ttl_raw=""

    for _arg in "$@"; do
        case "$_arg" in
            a) _ttl_raw="a" ;;
            [0-9]*h|[0-9]*m|[0-9]*s) _ttl_raw="$_arg" ;;
            [1-9]|[1-9][0-9]|[1-9][0-9][0-9]|[1-9][0-9][0-9][0-9]|6553[0-5]|655[0-2][0-9])
                [ -z "$_rmt_port" ] && _rmt_port="$_arg" || _lcl_port="$_arg" ;;
            *) echo -e "\033[1;33m▸ Invalid argument: $_arg\033[0m"; return 1 ;;
        esac
    done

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
    local _self_ip _self_ssh_port
    read -r _self_ip _self_ssh_port < <(_nx_self_addr)
    _nx_hint_cmd "ssh -N -L ${NX_CUR_MAP_TARGET}:127.0.0.1:${NX_CUR_MAP_PORT} ${NX_SSH_USER}@${_self_ip} -p ${_self_ssh_port}"
}

nxmoff() {
    local was_active="no"
    local map_port="$NX_CUR_MAP_PORT"

    _nx_kill_ttl "nxmon"

    if [ -n "$NX_CUR_MAP_PORT" ]; then
        was_active="yes"
        unset NX_CUR_MAP_PORT NX_CUR_MAP_TARGET
    fi

    _nx_clean_hist

    if [ -n "$map_port" ]; then
        echo ""
        if _find_ssh_tunnels "$map_port" >/dev/null; then
            _kill_ssh_tunnel "$map_port"
        fi

        _nx_kill_other_tunnels "$map_port"
    fi

    if [ "$was_active" = "yes" ]; then
        echo -e "\033[1;35m✔ Port mapping cleared\033[0m"
    else
        echo -e "\033[30m▸ No active port mapping\033[0m"
    fi
}

nxrun() {
    if [ -z "$1" ]; then
        echo -e "\033[1;37mUsage: nxrun [socks5h|socks5|http] <command>\033[0m"
        return 1
    fi

    local mode="http"
    case "$1" in socks5h|socks5|http) mode="$1"; shift ;; esac

    nxpon "$mode" >/dev/null || { echo -e "\033[1;33m▸ Proxy not ready, command not executed\033[0m"; return 1; }

    echo -e "\033[1;36m▸ Running:\033[0m $*"

    trap 'nxpoff >/dev/null 2>&1; trap - INT TERM' INT TERM
    "$@"
    local ret=$?
    trap - INT TERM

    nxpoff >/dev/null
    [ $ret -ne 0 ] && echo -e "\033[1;33m▸ Exit code: $ret\033[0m"
    return $ret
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
    printf "  ${C_B}Network Traffic${C_R}  ${C_GRY}(${_iface:-?})${C_R}${_eol}\n"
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
    printf "  ${C_B}GPU Status${C_R}\n"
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

        [ "$gpu_count" -eq 0 ] && printf "  ${C_GRY}- No GPU Detected -${C_R}\n"
    else
        printf "  ${C_RED}✗ NVML Error / Crash${C_R}\n"
    fi

    echo ""
    printf "  ${C_B}Network & Proxy${C_R}\n"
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
            printf "  ${C_GRN}✔${C_R} %-10s ${C_GRN}GATEWAY${C_R} (socks5h://0.0.0.0:%s)\033[K\n" "Gateway:" "$_gs_port"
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
    printf "  ${C_B}Available Tools${C_R}\n"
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
    try:
        d[key] = json.loads(raw)
    except (json.JSONDecodeError, ValueError):
        d[key] = raw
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
    _ssh_count=$(python3 -c "import json,sys; d=json.loads(sys.argv[1]); print(len(d))" "${NXED_SSH_PORTS:-{}}" 2>/dev/null || echo "0")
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
            [[ "$_new" =~ ^[0-9]+$ ]] && (( _new >= 1 && _new <= 65535 )) || _valid=0 ;;
        number)
            [[ "$_new" =~ ^[0-9]+(\.[0-9]+)?$ ]] || _valid=0 ;;
        ip)
            [[ "$_new" =~ ^[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}$ ]] || _valid=0 ;;
        url)
            [[ "$_new" =~ ^https?:// ]] || _valid=0 ;;
        string)
            [ -n "$_new" ] || _valid=0 ;;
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
    local _key="$1" _label="$2" _current _json
    _current=$(_nxedit_json get "$_key")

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
                if [[ "$_port" =~ ^[0-9]+$ ]] && (( _port >= 1 && _port <= 65535 )); then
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
                if [ "$_count" -gt 0 ]; then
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
                fi
                ;;
            s)
                read -rp "    Comma-separated port list (e.g. 1080,1081,1082): " _raw
                if [ -n "$_raw" ]; then
                    local _json_arr="[$(echo "$_raw" | sed 's/, */,/g')]"
                    if python3 -c "import json; json.loads('${_json_arr}')" 2>/dev/null; then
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
                [ -z "$_hname" ] && { echo -e "  \033[0;31m✘ Cannot be empty\033[0m"; continue; }
                read -rp "  IP address: " _ip
                [[ "$_ip" =~ ^[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}$ ]] || { echo -e "  \033[0;31m✘ Invalid IP\033[0m"; continue; }
                read -rp "  SSH port (1-65535): " _port
                [[ "$_port" =~ ^[0-9]+$ ]] && (( _port >= 1 && _port <= 65535 )) || { echo -e "  \033[0;31m✘ Invalid port\033[0m"; continue; }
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

                    read -rp "  IP [${_cur_ip}]: " _n_ip
                    _n_ip="${_n_ip:-$_cur_ip}"
                    [[ "$_n_ip" =~ ^[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}$ ]] || { echo -e "  \033[0;31m✘ Invalid IP\033[0m"; continue; }

                    read -rp "  SSH port [${_cur_port}]: " _n_port
                    _n_port="${_n_port:-$_cur_port}"
                    [[ "$_n_port" =~ ^[0-9]+$ ]] && (( _n_port >= 1 && _n_port <= 65535 )) || { echo -e "  \033[0;31m✘ Invalid port\033[0m"; continue; }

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
                echo -e "  \033[30m▸ Reloaded from ${_NX_INFO_FILE}\033[0m"
                # Also re-source the entire script to refresh bash variables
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
                echo -e "  Re-source (\033[30msource ~/.script/nxpromap.sh\033[0m) to apply in current shell."
                echo ""
                read -rp "  Press Enter to continue..." _dummy
                ;;
            q|Q)
                echo -e "  \033[30m▸ Exited. Re-source to apply changes:\033[0m"
                echo -e "    \033[1;33msource ~/.script/nxpromap.sh\033[0m"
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
    set +m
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

    _nxg_ensure_local_auth || return 1

    echo -e "\033[1mStarting gateway SOCKS5 proxy...\033[0m"

    if _check_port "$_port"; then
        local _stale_pids
        _stale_pids=$(ps aux | grep -E "ssh.*-D.*:${_port}" | grep -v grep | awk '{print $2}')
        if [ -n "$_stale_pids" ]; then
            printf "  :%-5s \033[1;33m▸ Stale tunnel found, killing...\033[0m\n" "$_port"
            for _pid in $_stale_pids; do kill "$_pid" 2>/dev/null; done
            sleep 1
        fi
        if _check_port "$_port"; then
            printf "  :%-5s \033[1;33m▸ Port occupied by unknown process\033[0m\n" "$_port"
            return 1
        fi
    fi

    printf "  :%-5s \033[30m○ Starting SOCKS5 proxy...\033[0m\n" "$_port"

    exec 3>&2 2>/dev/null
    ssh -D "0.0.0.0:$_port" -N -f -o ServerAliveInterval=60 \
        -o StrictHostKeyChecking=no localhost 2>/dev/null
    exec 2>&3 3>&-

    local _waited=0
    while [ $_waited -lt 5 ]; do
        sleep 1; _waited=$(( _waited + 1 ))
        _check_port "$_port" && break
    done

    if _check_port "$_port"; then
        printf "  :%-5s \033[1;32m✔ SOCKS5 ready\033[0m\n" "$_port"

        local _http_port="${NX_GATEWAY_HTTP_PORT:-8998}"
        if _check_port "$_http_port"; then
            printf "  :%-5s \033[1;33m▸ HTTP port occupied, skipping converter\033[0m\n" "$_http_port"
        else
            printf "  :%-5s \033[30m○ Starting HTTP→SOCKS5 converter...\033[0m\n" "$_http_port"
            exec 3>&2 2>/dev/null
            python3 -c '
import socket, struct, select, threading, sys
SH, SP = sys.argv[1], int(sys.argv[2])
def socks5(h, p):
    s = socket.socket(); s.settimeout(10); s.connect((SH, SP))
    s.sendall(b"\x05\x01\x00"); s.recv(2)
    hb = h.encode()
    s.sendall(b"\x05\x01\x00\x03" + bytes([len(hb)]) + hb + struct.pack(">H", p))
    r = s.recv(10)
    if r[1] != 0: raise OSError("refused")
    s.settimeout(None); return s
def relay(a, b):
    try:
        while True:
            rr, _, _ = select.select([a, b], [], [], 30)
            if not rr: break
            for fd in rr:
                d = fd.recv(8192)
                if not d: return
                (b if fd is a else a).sendall(d)
    except: pass
def handle(c):
    try:
        c.settimeout(10); d = b""
        while b"\r\n\r\n" not in d:
            ch = c.recv(4096)
            if not ch: return
            d += ch
        ln = d.split(b"\r\n")[0].decode()
        if not ln.startswith("CONNECT "):
            c.sendall(b"HTTP/1.0 400\r\n\r\n"); return
        host, port = ln.split(" ")[1].rsplit(":", 1)
        r = socks5(host, int(port))
        c.sendall(b"HTTP/1.0 200 OK\r\n\r\n")
        relay(c, r)
    except: pass
    finally:
        try: c.close()
        except: pass
srv = socket.socket(); srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
srv.bind(("0.0.0.0", int(sys.argv[3]))); srv.listen(32)
while True:
    try:
        cl, _ = srv.accept()
        threading.Thread(target=handle, args=(cl,), daemon=True).start()
    except: break
' 127.0.0.1 "$_port" "$_http_port" &
            _NXG_CONV_PID="$!"; exec 2>&3 3>&-; disown "$_NXG_CONV_PID" 2>/dev/null
            sleep 1
            if _check_port "$_http_port"; then
                printf "  :%-5s \033[1;32m✔ HTTP proxy ready\033[0m\n" "$_http_port"
            else
                printf "  :%-5s \033[1;33m▸ Converter failed, 'http' mode unavailable\033[0m\n" "$_http_port"
                _NXG_CONV_PID=""
            fi
        fi

        export NXG_ACTIVE=1
        export NXG_MODE="gateway"
        export NXG_PORT="$_port"
        export NXG_GATEWAY="$(hostname)"

        trap 'nxgoff >/dev/null 2>&1' EXIT

        _nx_spawn_ttl "$_ttl_sec" "$_port" "Gateway"

        echo ""
        echo -e "\033[1;32m✔ Gateway active\033[0m"
        echo -e "  SOCKS5:   \033[1;36msocks5h://0.0.0.0:${_port}\033[0m    (curl/pip/conda)"
        [ -n "$_NXG_CONV_PID" ] && echo -e "  HTTP:     \033[1;36mhttp://0.0.0.0:${_http_port}\033[0m      (npm/npx)"
        echo -e "  Clients:  \033[30mRun 'nxgon [socks5h|http]' on h100-1 / h200-1\033[0m"
    else
        echo -e "\033[0;31m✘ Failed to start gateway SOCKS5 proxy\033[0m"
        return 1
    fi
}

_nxgon_client() {
    set +m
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

    local _gateways=()
    for _k in "${!NX_SERVER_ROLE[@]}"; do
        [ "${NX_SERVER_ROLE[$_k]}" = "0" ] && _gateways+=("$_k")
    done

    if [ ${#_gateways[@]} -eq 0 ]; then
        echo -e "\033[0;31m✘ No gateway (role=0) found in NX_SERVER_SSH_PORTS\033[0m"
        return 1
    fi

    _nxg_ensure_key || return 1

    local _target_port
    if [ "$_mode" = "http" ]; then
        _target_port="${NX_GATEWAY_HTTP_PORT:-8998}"
    else
        _target_port="${NX_GATEWAY_SOCKS_PORT:-9999}"
    fi
    local _client_ports=()
    [ -n "$NX_GATEWAY_CLIENT_PORTS" ] && _client_ports=("${NX_GATEWAY_CLIENT_PORTS[@]}") || \
        _client_ports=(9998 9997 9996 9995)

    echo -e "\033[1mConnecting to gateway...\033[0m"

    for _gw_name in "${_gateways[@]}"; do
        local _gw_addr="${NX_SERVER_SSH_ADDR[$_gw_name]}"
        local _gw_ip="${_gw_addr%:*}"
        local _gw_ssh_port="${_gw_addr##*:}"

        printf "\n  \033[1;36m▸ Gateway: %-15s  (%s)\033[0m\n" "$_gw_name" "$_gw_addr"

        if ! _nxg_check_remote "$_gw_ip" "$_gw_ssh_port"; then
            echo -e "  \033[1;33m▸ Key auth failed, trying ssh-copy-id...\033[0m"
            if ! _nxg_try_copy_id "$_gw_ip" "$_gw_ssh_port"; then
                _nx_hint_cmd "ssh-copy-id -p ${_gw_ssh_port} ${NX_SSH_USER}@${_gw_ip}"
                continue
            fi
            if ! _nxg_check_remote "$_gw_ip" "$_gw_ssh_port"; then
                echo -e "  \033[0;31m✘ Still cannot connect\033[0m"
                continue
            fi
        fi

        local _remote_ok=0
        if ssh -o BatchMode=yes -o ConnectTimeout=5 -o StrictHostKeyChecking=no \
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

        exec 3>&2 2>/dev/null
        ssh -N -f -L "${found_port}:127.0.0.1:${_target_port}" \
            -o ServerAliveInterval=60 -o StrictHostKeyChecking=no \
            -o ExitOnForwardFailure=yes \
            -p "$_gw_ssh_port" "${NX_SSH_USER}@${_gw_ip}" 2>/dev/null
        exec 2>&3 3>&-

        local _waited=0
        while [ $_waited -lt 5 ]; do
            sleep 1; _waited=$(( _waited + 1 ))
            _check_port "$found_port" && break
        done

        if ! _check_port "$found_port"; then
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

            export _OLD_HTTP_PROXY="$http_proxy"
            export _OLD_HTTPS_PROXY="$https_proxy"
            export _OLD_ALL_PROXY="$ALL_PROXY"
            export NXG_ACTIVE=1
            export NXG_MODE="client"
            export NXG_PORT="$found_port"
            export NXG_GATEWAY="$_gw_name"
            export NXG_PROXY_MODE="$_mode"
            export http_proxy="$_pxy"
            export https_proxy="$_pxy"
            export ALL_PROXY="$_pxy"

            trap 'nxgoff >/dev/null 2>&1' EXIT

            _nx_spawn_ttl "$_ttl_sec" "$found_port" "Client"

            echo ""
            echo -e "\033[1;32m✔ Gateway connected\033[0m"
            echo -e "  Gateway:   \033[1;36m${_gw_name} (${_gw_addr})\033[0m"
            echo -e "  Proxy:     \033[30m${_pxy}\033[0m"
            echo -e "  Topology:  \033[30m$(hostname) → ${_gw_name} → Internet\033[0m"
            return 0
        else
            printf "  :%-5s \033[1;33m▸ Tunnel up but proxy unreachable\033[0m\n" "$found_port"
            _kill_ssh_tunnel "$found_port"
        fi
    done

    echo -e "\n\033[0;31m✘ All gateways failed\033[0m"
    return 1
}

nxgon() {
    local _hostname _role _ttl_raw="" _mode="http"

    for _arg in "$@"; do
        case "$_arg" in
            socks5h|socks5|http) _mode="$_arg" ;;
            a)   _ttl_raw="a" ;;
            [0-9]*h|[0-9]*m|[0-9]*s|[0-9]*) _ttl_raw="$_arg" ;;
            *)   echo -e "\033[1;33m▸ Unknown argument: $_arg\033[0m"; return 1 ;;
        esac
    done

    _hostname="$(hostname)"
    _role="${NX_SERVER_ROLE[$_hostname]}"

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
    local _was_active="no"
    local _mode="${NXG_MODE}"
    local _port="${NXG_PORT}"

    _nx_kill_ttl "nxgon"
    [ -n "$_NXG_CONV_PID" ] && kill "$_NXG_CONV_PID" 2>/dev/null
    _NXG_CONV_PID=""

    if [ -z "$NXG_ACTIVE" ]; then
        echo -e "\033[30m▸ No active gateway tunnel\033[0m"
        return 0
    fi

    _was_active="yes"

    if [ "$_mode" = "client" ]; then
        if [ -n "$http_proxy" ]; then
            if [ -n "$_OLD_HTTP_PROXY" ]; then
                export http_proxy="$_OLD_HTTP_PROXY"
                export https_proxy="$_OLD_HTTPS_PROXY"
                export ALL_PROXY="$_OLD_ALL_PROXY"
            else
                unset http_proxy https_proxy ALL_PROXY
            fi
        fi
        unset _OLD_HTTP_PROXY _OLD_HTTPS_PROXY _OLD_ALL_PROXY
    fi

    if [ -n "$_port" ]; then
        _kill_ssh_tunnel "$_port"
    fi

    _nx_clean_hist
    trap - EXIT

    unset NXG_ACTIVE NXG_MODE NXG_PORT NXG_GATEWAY NXG_PROXY_MODE

    if [ "$_was_active" = "yes" ]; then
        echo -e "\033[1;35m✔ Gateway tunnel cleared (mode: ${_mode})\033[0m"
    fi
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
    printf "  ${C_CYN}❯${C_R} %-10s %-18s %s\n" "nxpoff"  "-"                "Stop proxy and clean history"
    printf "  ${C_CYN}❯${C_R} %-10s %-18s %s\n" "nxgon"   "[ttl]"            "Gateway SOCKS5 or connect to one; ttl same as above"
    printf "  ${C_CYN}❯${C_R} %-10s %-18s %s\n" "nxgoff"  "-"                "Stop gateway tunnel and clear proxy"
    printf "  ${C_CYN}❯${C_R} %-10s %-18s %s\n" "nxmon"   "<rport> [lport] [ttl]" "Set port mapping and print local SSH command"
    printf "  ${C_CYN}❯${C_R} %-10s %-18s %s\n" "nxmoff"  "-"                "Clear port mapping"
    printf "  ${C_CYN}❯${C_R} %-10s %-18s %s\n" "nxrun"   "[mode] <cmd>"     "Run command under proxy, auto-off after"
    printf "  ${C_CYN}❯${C_R} %-10s %-18s %s\n" "nxedit"  "[-a|-d]"          "Interactive nx_info.json config editor (all fields)"
    printf "  ${C_CYN}❯${C_R} %-10s %-18s %s\n" "nxstatus" "[-w]"            "Full status overview; -w for live refresh"
    printf "  ${C_CYN}❯${C_R} %-10s %-18s %s\n" "nxhelp"  "-"                "Show this help table"
    echo ""
}
