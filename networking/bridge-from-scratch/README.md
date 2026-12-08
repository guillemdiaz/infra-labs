# Container bridge network from scratch

A Docker-style single-host container bridge network built only with native Linux 
primitives (`ip netns`, `veth`, Linux `bridge`, IP routing, and 
`iptables` NAT/DNAT).

Based on the [iximiuz Labs How Container Networking Works: Building a Bridge Network From Scratch tutorial](https://labs.iximiuz.com/tutorials/container-networking-from-scratch).

## How it works

`bridge-net.sh` wires two isolated network namespaces into a virtual Layer 2
switch (`br0`) on the host, then turns the host into a Layer 3 NAT router:

```text
                      Internet / External Network
                                   ^
                                   | Outbound: MASQUERADE (POSTROUTING)
                                   | Inbound:  DNAT :5000 -> netns0:5000
                                   v
+----------------------------------+-----------------------------------+
| Host Network Namespace           |                                   |
|                                  v                                   |
|                     +--------------------------+                     |
|                     |     Host NIC (eth0)      |                     |
|                     +------------+-------------+                     |
|                                  ^                                   |
|                                  | ip_forward=1 + FORWARD ACCEPT     |
|                                  v                                   |
|           +----------------------+-----------------------+           |
|           |       Linux Bridge: br0 (172.18.0.1/16)      |           |
|           |    Virtual L2 switch + L3 default gateway    |           |
|           +---+--------------------------------------+---+           |
|               |                                      |               |
|           [ veth0 ]                              [ veth1 ]           |
+---------------+--------------------------------------+---------------+
                | veth pair                            | veth pair
+---------------+---------------+      +---------------+---------------+
|           [ ceth0 ]           |      |           [ ceth1 ]           |
|                               |      |                               |
| netns0                        |      | netns1                        |
|   IP: 172.18.0.10/16          |      |   IP: 172.18.0.20/16          |
|   GW: 172.18.0.1              |      |   GW: 172.18.0.1              |
|   Published: :5000 -> :5000   |      |                               |
+-------------------------------+      +-------------------------------+
```

## Prerequisites

- Linux host with `root` / `sudo` access (works natively in WSL2 Ubuntu or Linux VMs)
- `iproute2` (`ip`, `bridge`), `iptables`, `sysctl`
- Optional for the port-publishing test: `python3` and `curl`

## Usage

```bash
chmod +x bridge-net.sh

# Provision bridge, namespaces, veth pairs, routing, and NAT/DNAT
sudo ./bridge-net.sh up

# Run automated connectivity, NAT, and port-publishing checks
sudo ./bridge-net.sh test

# Inspect namespaces, bridge ports, routes, and iptables counters
sudo ./bridge-net.sh status

# Clean teardown (namespaces, bridge, and only the iptables rules added by this script)
sudo ./bridge-net.sh down
```

