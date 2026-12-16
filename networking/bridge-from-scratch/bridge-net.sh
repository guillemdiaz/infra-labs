#!/usr/bin/env bash
set -euo pipefail

# Container bridge network from scratch
# Usage: sudo ./bridge-net.sh {up|test|status|down}

BRIDGE="br0"
SUBNET="172.18.0.0/16"
BRIDGE_IP="172.18.0.1"
PREFIX_LEN="16"

NS0="netns0"
NS0_IP="172.18.0.10"
VETH0="veth0"
CETH0="ceth0"

NS1="netns1"
NS1_IP="172.18.0.20"
VETH1="veth1"
CETH1="ceth1"

HOST_PORT="5000"
CONTAINER_PORT="5000"

require_root() {
  if [[ "$EUID" -ne 0 ]]; then
    echo "Error: run as root (e.g., sudo $0 ${1:-up})" >&2
    exit 1
  fi
}

ns_exists() {
  grep -Fxq "$1" < <(ip netns list | awk '{print $1}')
}

ipt_add_once() {
  local table="$1"
  local chain="$2"
  shift 2
  if ! iptables -t "$table" -C "$chain" "$@" 2>/dev/null; then
    iptables -t "$table" -A "$chain" "$@"
  fi
}

ipt_del_if_exists() {
  local table="$1"
  local chain="$2"
  shift 2
  while iptables -t "$table" -C "$chain" "$@" 2>/dev/null; do
    iptables -t "$table" -D "$chain" "$@"
  done
}

create_ns_with_veth() {
  local ns="$1"
  local veth="$2"
  local ceth="$3"
  local ip_addr="$4"

  # 1. Create isolated network namespace
  if ! ns_exists "$ns"; then
    ip netns add "$ns"
  fi

  # 2. Bring up loopback inside namespace
  ip netns exec "$ns" ip link set lo up

  # 3. Create virtual Ethernet cable (veth <-> ceth)
  if ! ip link show "$veth" >/dev/null 2>&1; then
    ip link add "$veth" type veth peer name "$ceth"
  fi

  # 4. Attach host end to the virtual bridge and bring it up
  ip link set "$veth" master "$BRIDGE"
  ip link set "$veth" up

  # 5. Move container end into the namespace (if still on host)
  if ip link show "$ceth" >/dev/null 2>&1; then
    ip link set "$ceth" netns "$ns"
  fi

  # 6. Assign IP, bring up interface, and route external traffic via br0
  ip netns exec "$ns" ip addr replace "${ip_addr}/${PREFIX_LEN}" dev "$ceth"
  ip netns exec "$ns" ip link set "$ceth" up
  ip netns exec "$ns" ip route replace default via "$BRIDGE_IP"
}

cmd_up() {
  echo "[*] Creating bridge ${BRIDGE} (${BRIDGE_IP}/${PREFIX_LEN})..."
  if ! ip link show "$BRIDGE" >/dev/null 2>&1; then
    ip link add name "$BRIDGE" type bridge
  fi
  ip addr replace "${BRIDGE_IP}/${PREFIX_LEN}" dev "$BRIDGE"
  ip link set "$BRIDGE" up

  echo "[*] Creating namespaces and veth pairs..."
  create_ns_with_veth "$NS0" "$VETH0" "$CETH0" "$NS0_IP"
  create_ns_with_veth "$NS1" "$VETH1" "$CETH1" "$NS1_IP"

  echo "[*] Enabling IPv4 packet forwarding..."
  sysctl -q -w net.ipv4.ip_forward=1

  echo "[*] Configuring iptables (FORWARD, outbound MASQUERADE, inbound DNAT)..."
  # Allow traffic to/from br0 (needed on hosts where Docker sets FORWARD policy to DROP)
  ipt_add_once filter FORWARD -i "$BRIDGE" -j ACCEPT
  ipt_add_once filter FORWARD -o "$BRIDGE" -j ACCEPT

  # Outbound NAT: translate private container subnet IPs to the host's outbound IP
  ipt_add_once nat POSTROUTING -s "$SUBNET" ! -o "$BRIDGE" -j MASQUERADE

  # Inbound port publishing: host:<HOST_PORT> -> netns0:<CONTAINER_PORT>
  ipt_add_once nat PREROUTING \
    -m addrtype --dst-type LOCAL -p tcp --dport "$HOST_PORT" \
    -j DNAT --to-destination "${NS0_IP}:${CONTAINER_PORT}"

  ipt_add_once nat OUTPUT \
    -m addrtype --dst-type LOCAL ! -d 127.0.0.0/8 -p tcp --dport "$HOST_PORT" \
    -j DNAT --to-destination "${NS0_IP}:${CONTAINER_PORT}"

  echo "[+] Bridge network is up."
  echo "    ${BRIDGE}: ${BRIDGE_IP}/${PREFIX_LEN}"
  echo "    ${NS0}:  ${NS0_IP} (published port ${HOST_PORT} -> ${NS0_IP}:${CONTAINER_PORT})"
  echo "    ${NS1}:  ${NS1_IP}"
}

cmd_test() {
  echo "[1/5] Testing ${NS0} -> ${NS1} (${NS1_IP})..."
  ip netns exec "$NS0" ping -c 2 -W 2 "$NS1_IP" >/dev/null
  echo "      PASS"

  echo "[2/5] Testing ${NS1} -> ${NS0} (${NS0_IP})..."
  ip netns exec "$NS1" ping -c 2 -W 2 "$NS0_IP" >/dev/null
  echo "      PASS"

  echo "[3/5] Testing ${NS0} -> bridge gateway (${BRIDGE_IP})..."
  ip netns exec "$NS0" ping -c 2 -W 2 "$BRIDGE_IP" >/dev/null
  echo "      PASS"

  echo "[4/5] Testing ${NS0} -> outbound NAT (1.1.1.1)..."
  if ip netns exec "$NS0" ping -c 2 -W 3 1.1.1.1 >/dev/null 2>&1; then
    echo "      PASS"
  else
    echo "      SKIP/WARN (host or sandbox blocks outbound ICMP)"
  fi

  echo "[5/5] Testing DNAT port publishing (${BRIDGE_IP}:${HOST_PORT} -> ${NS0}:${CONTAINER_PORT})..."
  if command -v python3 >/dev/null 2>&1 && command -v curl >/dev/null 2>&1; then
    ip netns exec "$NS0" python3 -m http.server "$CONTAINER_PORT" --bind 0.0.0.0 >/dev/null 2>&1 &
    local srv_pid=$!
    sleep 1

    local rc=0
    curl -fsS --max-time 3 "http://${BRIDGE_IP}:${HOST_PORT}" >/dev/null || rc=$?
    kill "$srv_pid" 2>/dev/null || true
    wait "$srv_pid" 2>/dev/null || true

    if [[ "$rc" -eq 0 ]]; then
      echo "      PASS"
    else
      echo "      FAIL (could not reach http://${BRIDGE_IP}:${HOST_PORT})" >&2
      return 1
    fi
  else
    echo "      SKIP (requires python3 and curl)"
  fi
}

cmd_status() {
  echo "=== Network Namespaces ==="
  ip netns list
  echo
  echo "=== Bridge Ports ==="
  bridge link show || true
  echo
  echo "=== Routes in ${NS0} ==="
  ip netns exec "$NS0" ip route 2>/dev/null || echo "(${NS0} not found)"
  echo
  echo "=== iptables NAT Table ==="
  iptables -t nat -L -n -v
}

cmd_down() {
  echo "[*] Removing iptables rules..."
  ipt_del_if_exists nat OUTPUT \
    -m addrtype --dst-type LOCAL ! -d 127.0.0.0/8 -p tcp --dport "$HOST_PORT" \
    -j DNAT --to-destination "${NS0_IP}:${CONTAINER_PORT}"

  ipt_del_if_exists nat PREROUTING \
    -m addrtype --dst-type LOCAL -p tcp --dport "$HOST_PORT" \
    -j DNAT --to-destination "${NS0_IP}:${CONTAINER_PORT}"

  ipt_del_if_exists nat POSTROUTING -s "$SUBNET" ! -o "$BRIDGE" -j MASQUERADE
  ipt_del_if_exists filter FORWARD -o "$BRIDGE" -j ACCEPT
  ipt_del_if_exists filter FORWARD -i "$BRIDGE" -j ACCEPT

  echo "[*] Deleting network namespaces..."
  for ns in "$NS0" "$NS1"; do
    if ns_exists "$ns"; then
      ip netns delete "$ns"
    fi
  done

  # Clean up leftover host veths if a previous run stopped midway
  for v in "$VETH0" "$VETH1"; do
    if ip link show "$v" >/dev/null 2>&1; then
      ip link delete "$v"
    fi
  done

  echo "[*] Deleting bridge ${BRIDGE}..."
  if ip link show "$BRIDGE" >/dev/null 2>&1; then
    ip link set "$BRIDGE" down || true
    ip link delete "$BRIDGE" type bridge
  fi

  echo "[+] Teardown complete."
}

usage() {
  echo "Usage: sudo $0 {up|test|status|down}" >&2
  exit 1
}

main() {
  local action="${1:-}"
  [[ -z "$action" ]] && usage
  require_root "$action"

  case "$action" in
    up)     cmd_up ;;
    test)   cmd_test ;;
    status) cmd_status ;;
    down)   cmd_down ;;
    *)      usage ;;
  esac
}

main "$@"