#!/usr/bin/env bash
set -euo pipefail

# SSH tunnel lab: three network namespaces on one host
#   ns-work (10.10.0.2) <-> ns-bastion (10.10.0.1 / 10.20.0.1) <-> ns-app (10.20.0.2)
# Usage: sudo ./ssh-lab.sh {up|test|down}

DIR="/tmp/ssh-lab"
CFG="${DIR}/ssh_config"
SSHD="$(command -v sshd || echo /usr/sbin/sshd)"
TUNNEL=""

require_root() {
  if [[ "$EUID" -ne 0 ]]; then
    echo "Error: run as root (e.g., sudo $0 ${1:-up})" >&2
    exit 1
  fi
}

work() { ip netns exec ns-work "$@"; }

# link <ns1> <if1> <ip1> <ns2> <if2> <ip2>: connect two namespaces with a veth pair
link() {
  ip link add "$2" type veth peer name "$5"
  ip link set "$2" netns "$1"; ip link set "$5" netns "$4"
  ip -n "$1" addr add "$3" dev "$2"; ip -n "$1" link set "$2" up
  ip -n "$4" addr add "$6" dev "$5"; ip -n "$4" link set "$5" up
}

# start_sshd <ns> <listen-ip> <extra sshd options>
start_sshd() {
  cat > "${DIR}/sshd_$1" <<EOF
ListenAddress $2
HostKey ${DIR}/host_key
PidFile ${DIR}/sshd_$1.pid
AuthorizedKeysFile ${DIR}/key.pub
PasswordAuthentication no
UsePAM no
StrictModes no
PermitRootLogin prohibit-password
LogLevel ERROR
$3
EOF
  ip netns exec "$1" "$SSHD" -f "${DIR}/sshd_$1"
}

# serve <ns> <bind-ip> <port> <text>: tiny web server that answers with <text>
serve() {
  mkdir -p "${DIR}/www/$3"
  echo "$4" > "${DIR}/www/$3/index.html"
  ip netns exec "$1" python3 -m http.server "$3" --bind "$2" \
    --directory "${DIR}/www/$3" >/dev/null 2>&1 &
  echo "$!" > "${DIR}/http_$3.pid"
}

cmd_up() {
  [[ -x "$SSHD" ]] || { echo "Error: sshd not found (install openssh-server)." >&2; exit 1; }
  if [[ "$(ip netns list)" == *ns-bastion* ]]; then
    echo "Error: lab already exists. Run 'sudo $0 down' first." >&2
    exit 1
  fi

  rm -rf "$DIR"
  mkdir -p /run/sshd "$DIR"

  echo "[*] Creating namespaces and veth pairs..."
  for ns in ns-work ns-bastion ns-app; do
    ip netns add "$ns"
    ip -n "$ns" link set lo up
  done
  link ns-work    veth-w  10.10.0.2/24  ns-bastion veth-bw 10.10.0.1/24
  link ns-bastion veth-ba 10.20.0.1/24  ns-app     veth-a  10.20.0.2/24

  echo "[*] Disabling IPv4 forwarding on ns-bastion..."
  # No routing: SSH tunnels are the only way from ns-work into 10.20.0.0/24
  ip netns exec ns-bastion sysctl -q -w net.ipv4.ip_forward=0

  echo "[*] Generating throwaway SSH keys and configs..."
  # Nothing touches ~/.ssh or /etc/ssh
  ssh-keygen -q -t ed25519 -N "" -f "${DIR}/key"
  ssh-keygen -q -t ed25519 -N "" -f "${DIR}/host_key"

  cat > "$CFG" <<EOF
Host *
    User root
    IdentityFile ${DIR}/key
    IdentitiesOnly yes
    StrictHostKeyChecking no
    UserKnownHostsFile /dev/null
    BatchMode yes
    LogLevel ERROR
Host bastion
    HostName 10.10.0.1
Host app
    HostName 10.20.0.2
EOF
  chmod 600 "$CFG"

  echo "[*] Starting sshd instances and HTTP fixtures..."
  # Bastion allows forwarding only (no shell); GatewayPorts lets -R bind to 0.0.0.0
  start_sshd ns-bastion 10.10.0.1 $'GatewayPorts yes\nForceCommand echo "Jump-only bastion"'
  start_sshd ns-app     10.20.0.2 ""

  serve ns-app  127.0.0.1 9000 "APP-9000-OK"    # loopback-only debug port
  serve ns-app  0.0.0.0   9200 "APP-9200-OK"    # normal service
  serve ns-work 127.0.0.1 7000 "WORK-7000-OK"   # local dev service
  sleep 0.5

  echo "[+] SSH tunnel lab is up."
  echo "    ns-work:    10.10.0.2 (HTTP 127.0.0.1:7000)"
  echo "    ns-bastion: 10.10.0.1 / 10.20.0.1 (jump-only sshd)"
  echo "    ns-app:     10.20.0.2 (sshd, HTTP 127.0.0.1:9000, HTTP 0.0.0.0:9200)"
}

tunnel() {
  ip netns exec ns-work ssh -F "$CFG" -N "$@" &
  TUNNEL=$!
  sleep 0.5
}

stop() {
  if [[ -n "$TUNNEL" ]]; then
    kill "$TUNNEL" 2>/dev/null || true
    wait "$TUNNEL" 2>/dev/null || true
    TUNNEL=""
  fi
}

expect() {
  if [[ "$1" == "$2" ]]; then
    echo "      PASS"
  else
    echo "      FAIL (got '$1', wanted '$2')" >&2
    exit 1
  fi
}

cmd_test() {
  [[ -f "$CFG" ]] || { echo "Error: lab is not up. Run 'sudo $0 up' first." >&2; exit 1; }
  trap stop EXIT

  echo "[1/6] Testing direct access to private subnet (10.20.0.2:9200) is blocked..."
  if work curl -fsS --connect-timeout 1 http://10.20.0.2:9200 >/dev/null 2>&1; then
    echo "      FAIL (reached private subnet directly)" >&2
    exit 1
  fi
  echo "      PASS"

  echo "[2/6] Testing bastion enforces ForceCommand (no shell)..."
  expect "$(work ssh -T -F "$CFG" bastion 2>&1 || true)" "Jump-only bastion"

  echo "[3/6] Testing -L local forward through bastion to 10.20.0.2:9200..."
  tunnel -L 127.0.0.1:8081:10.20.0.2:9200 bastion
  expect "$(work curl -fsS http://127.0.0.1:8081)" "APP-9200-OK"
  stop

  echo "[4/6] Testing -J + -L forward to ns-app loopback (127.0.0.1:9000)..."
  tunnel -J bastion -L 127.0.0.1:8082:127.0.0.1:9000 app
  expect "$(work curl -fsS http://127.0.0.1:8082)" "APP-9000-OK"
  stop

  echo "[5/6] Testing -R reverse forward publishing ns-work :7000 on bastion :8083..."
  tunnel -R 0.0.0.0:8083:127.0.0.1:7000 bastion
  expect "$(ip netns exec ns-app curl -fsS http://10.20.0.1:8083)" "WORK-7000-OK"
  stop

  echo "[6/6] Testing -D SOCKS5 proxy into private subnet..."
  tunnel -D 127.0.0.1:1080 bastion
  expect "$(work curl -fsS --socks5-hostname 127.0.0.1:1080 http://10.20.0.2:9200)" "APP-9200-OK"
  stop
}

cmd_down() {
  echo "[*] Stopping lab daemons..."
  for f in "$DIR"/*.pid; do
    if [[ -f "$f" ]]; then
      kill "$(<"$f")" 2>/dev/null || true
    fi
  done

  echo "[*] Deleting network namespaces..."
  for ns in ns-work ns-bastion ns-app; do
    ip netns del "$ns" 2>/dev/null || true
  done

  echo "[*] Removing ${DIR}..."
  rm -rf "$DIR"
  echo "[+] Teardown complete."
}

usage() {
  echo "Usage: sudo $0 {up|test|down}" >&2
  exit 1
}

main() {
  local action="${1:-}"
  [[ -z "$action" ]] && usage
  require_root "$action"

  case "$action" in
    up)   cmd_up ;;
    test) cmd_test ;;
    down) cmd_down ;;
    *)    usage ;;
  esac
}

main "$@"