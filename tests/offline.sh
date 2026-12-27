#!/usr/bin/env bash
# Run from any directory. No SSH connections, network calls or user files.
set -eo pipefail

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
export HOME="$tmp"
# timeout executes external commands without inheriting shell function mocks.
mkdir "$tmp/bin"
for tool in ssh ssh-copy-id ssh-keygen curl; do
    printf '%s\n' '#!/usr/bin/env bash' 'touch "$HOME/network-blocked"' 'exit 99' > "$tmp/bin/$tool"
    chmod +x "$tmp/bin/$tool"
done
export PATH="$tmp/bin:$PATH"
mkdir "$tmp/scripts with spaces"
cd "$tmp/scripts with spaces"
cp "$root/nxinit.sh" "$root/swapnx.sh" .
printf 'nxstatus\nnxedit\n' > "$HOME/.bash_history"

fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }
check() { [[ "$1" == "$2" ]] || fail "expected [$2], got [$1]"; }

# Exercise the wizard without using the current account or host.
wizard() {
    printf '%s\n' analyst localhost "$1" '1080 1081' "$2" 12 9999 8998 \
        '9998 9997' 'https://example.org' gpu 192.0.2.1 22 0 \
        client 192.0.2.2 2200 1 ''
}

# Keep $HOME literal throughout the JSON round trip.
# shellcheck disable=SC2016
url='https://example.org/?val=$HOME&quote="quoted"'
wizard 7890 "$url" | bash nxinit.sh >/dev/null
if [[ $(uname -s) == Linux ]]; then
    check "$(stat -c %a nx_info.json)" 600
fi
cp nx_info.json original.json
if { printf 'y\n'; wizard 65536 "$url"; } | bash nxinit.sh >/dev/null 2>&1; then
    fail 'wizard accepted invalid proxy port'
fi
cmp nx_info.json original.json
echo 'ok 1 - wizard, validation and preservation of previous config'

# shellcheck source=swapnx.sh
source ./swapnx.sh
check "$NX_TEST_URL" "$url"
check "$NX_SSH_USER" analyst
check "${NX_PROXY_PORTS[*]}" '1080 1081'
check "${NX_SERVER_ROLE[gpu]}" 0
check "${NX_SERVER_ROLE[client]}" 1
check "${NX_SERVER_SSH_ADDR[client]}" '192.0.2.2:2200'
[[ "$(_nxedit_show_menu)" == *"2 servers"* ]] || fail 'incorrect server count'
echo 'ok 2 - quoted data, port arrays and server roles'

echo '{"NX_SSH_USER":"alice","NX_SERVER_SSH_PORTS":{"test":"192.0.2.5:2222"}}' > nx_info.json
_nx_load_config
check "${NX_SERVER_ROLE[test]}" 1
check "${NX_SERVER_ROLE[gpu]-}" ''
for bad in \
    '{"NX_SSH_USER":"bad name"}' \
    '{"NX_SSH_USER":"alice","NX_PROXY_PORTS":[0]}' \
    '{"NX_SSH_USER":"alice","NX_DEFAULT_TTL_HOURS":-1}' \
    '{"NX_SSH_USER":"alice","NX_SERVER_SSH_PORTS":{"bad":["host:22",2]}}' \
    '{'; do
    printf '%s\n' "$bad" > nx_info.json
    if _nx_load_config 2>/dev/null; then fail 'accepted invalid config'; fi
    check "${NX_SERVER_ROLE[test]}" 1
done
cp original.json nx_info.json
_nx_load_config
echo 'ok 3 - legacy config and failed reloads'

# stdin simulates the interactive port array editor.
_nxedit_edit_array NX_PROXY_PORTS Ports <<< $'s\n12345, 65535\nq' >/dev/null
_nx_load_config
check "${NX_PROXY_PORTS[*]}" '12345 65535'
_nxedit_edit_array NX_PROXY_PORTS Ports <<< $'s\n0, 65536\nq' >/dev/null
_nx_load_config
check "${NX_PROXY_PORTS[*]}" '12345 65535'
if _nxedit_edit_simple NX_TEST_URL URL url <<< 'https://' >/dev/null; then
    fail 'accepted a URL without a host'
fi
check "$(_nxedit_json get NX_TEST_URL)" "$url"
echo 'ok 4 - editor validates port lists and URLs'

check "$(_nx_parse_ttl '')" 43200
check "$(_nx_parse_ttl 08m)" 480
check "$(_nx_parse_ttl 4)" 14400
check "$(_nx_parse_ttl 1h)" 3600
check "$(_nx_parse_ttl 15s)" 15
check "$(_nx_parse_ttl a)" 0
check "$(_nx_parse_ttl 0)" 0
check "$(_nx_parse_ttl 2days)" -1
echo 'ok 5 - time units and decimal input'

hostname() { echo client; }
_check_port() { return 1; }
_nx_hint_cmd() { hint="$1"; }
nxmon 12345 65535 4h >/dev/null
check "$hint" 'ssh -o ExitOnForwardFailure=yes -p 2200 -L 127.0.0.1:65535:127.0.0.1:12345 -T analyst@192.0.2.2 sleep 14400'
nxmon 1 a >/dev/null
check "$hint" 'ssh -o ExitOnForwardFailure=yes -p 2200 -L 127.0.0.1:1:127.0.0.1:1 -N analyst@192.0.2.2'
_nx_forward_hint R '127.0.0.1:1080:localhost:7890' 1800
check "$hint" 'ssh -o ExitOnForwardFailure=yes -p 2200 -R 127.0.0.1:1080:localhost:7890 -T analyst@192.0.2.2 sleep 1800'
for port in 0 65536 9999999 bad; do
    if nxmon "$port" >/dev/null 2>&1; then fail "accepted $port"; fi
done
if nxmon 123 45 67 >/dev/null 2>&1; then fail 'accepted three ports'; fi
check "$NX_CUR_MAP_PORT" 1
nxmoff >/dev/null
check "$NX_CUR_MAP_PORT" ''
echo 'ok 6 - mapping range, generated command, TTL and cleanup'

ssh() { fail 'unexpected ssh invocation'; }
_check_port() { return 0; }
curl() { [[ "$*" == *"--proxy http://127.0.0.1:12345"* ]]; }
export http_proxy='http://old.invalid:8080'
nxpon http a >/dev/null
check "$http_proxy" 'http://127.0.0.1:12345'
if nxrun bash -c 'exit 17' >/dev/null; then
    fail 'command failure hidden'
else
    check "$?" 17
fi
check "$NX_ACTIVE_PROXY_PORT" 12345
nxpon socks5h >/dev/null
check "$(nxrun printenv http_proxy)" 'socks5h://127.0.0.1:12345'
check "$(nxrun http printenv http_proxy)" 'http://127.0.0.1:12345'
check "$http_proxy" 'socks5h://127.0.0.1:12345'
nxpoff >/dev/null
nxpoff >/dev/null
check "$http_proxy" 'http://old.invalid:8080'
check "$(cat "$HOME/.bash_history")" $'nxstatus\nnxedit'
echo 'ok 7 - proxy protocol, command exit code and preserved user state'

if _nxgon_gateway 0 >/dev/null 2>&1; then fail 'reused busy port'; fi
ssh() { check "$*" '-o BatchMode=yes -o ConnectTimeout=5 -o StrictHostKeyChecking=yes -p 22 analyst@192.0.2.1 true'; }
_nxg_check_remote 192.0.2.1 22
echo 'ok 8 - busy gateway and verified SSH options'

# No sockets are opened: fake SSH sleeps and fake ss reports readiness.
(
    ssh() {
        printf '%s\n' "$*" > ssh.args
        exec sleep 20
    }
    _nxg_forward 0 9999 -D 127.0.0.1:9999 localhost
    check "$(cat ssh.args)" '-N -o BatchMode=yes -o ServerAliveInterval=60 -o StrictHostKeyChecking=yes -o ExitOnForwardFailure=yes -D 127.0.0.1:9999 localhost'
    _nxg_stop "$_NXG_SSH_PID"
    wait "$_NXG_SSH_PID" 2>/dev/null && fail 'SSH job was left running'
    timer_pid=""
    _nxg_start timer_pid 1 sleep 20
    if wait "$timer_pid"; then
        fail 'TTL was ignored'
    else
        check "$?" 124
    fi
)
echo 'ok 9 - process ownership and bounded gateway lifetime'

# Capture the converter supplied to Python without opening a real listener.
(
    hostname() { echo gpu; }
    _nxg_stop() { :; }
    _check_port() { [[ -e converter.py ]]; }
    _nxg_forward() { check "$*" '0 9999 -D 127.0.0.1:9999 localhost'; }
    _nxg_start() {
        check "$3" python3
        check "$6" 127.0.0.1
        printf '%s\n' "$5" > converter.py
        _NXG_CONV_PID=$$
    }
    nxgon a >/dev/null
    check "$NXG_MODE" gateway
    nxgoff >/dev/null
)
python3 - <<'PYEOF'
from unittest.mock import MagicMock, patch

import converter

client = MagicMock()
client.recv.side_effect = [b"CONNECT example.org:443 HTTP/1.1\r\n", b"\r\n"]
remote = MagicMock()
remote.__enter__.return_value = remote
remote.recv.side_effect = [
    b"\x05", b"\x00", b"\x05\x00\x00\x01", bytes(6)
]
proxy = ("127.0.0.1", 9999)
with patch("socket.create_connection", return_value=remote) as dial:
    with patch("converter.relay") as relay:
        converter.SLOTS.acquire()
        converter.handle(client, proxy)
        dial.assert_called_once_with(proxy, timeout=10)
        relay.assert_called_once_with(client, remote)
        client.sendall.assert_called_once_with(b"HTTP/1.0 200 OK\r\n\r\n")

client = MagicMock()
client.recv.return_value = b"GET / HTTP/1.1\r\n\r\n"
with patch("socket.create_connection") as dial:
    converter.SLOTS.acquire()
    converter.handle(client, proxy)
    dial.assert_not_called()
    client.sendall.assert_called_once_with(b"HTTP/1.0 400\r\n\r\n")
PYEOF
echo 'ok 10 - loopback gateway, fragmented reply and HTTP method checks'

(
    hostname() { echo client; }
    _check_port() { return 1; }
    _nxg_check_remote() { return 0; }
    ssh() { return 0; }
    _nxg_forward() { check "$*" '7200 9998 -L 127.0.0.1:9998:127.0.0.1:8998 -p 22 analyst@192.0.2.1'; }
    curl() { return 0; }
    trap ':' EXIT
    cleanup=$(trap -p EXIT)
    nxgon http 2h >/dev/null
    check "$http_proxy" 'http://127.0.0.1:9998'
    _check_port() { return 0; }
    nxpon a >/dev/null
    check "$http_proxy" 'http://127.0.0.1:12345'
    # shellcheck source=swapnx.sh
    source ./swapnx.sh
    nxpoff >/dev/null
    check "$http_proxy" 'http://127.0.0.1:9998'
    nxgoff >/dev/null
    check "$http_proxy" 'http://old.invalid:8080'
    check "$(trap -p EXIT)" "$cleanup"
)
echo 'ok 11 - client forwarding, proxy overlap and existing exit handler'
[[ ! -e "$HOME/network-blocked" ]] || fail 'unexpected network command'
