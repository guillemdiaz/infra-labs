# infra-labs

Hands-on Linux internals, container runtimes, networking, systems
troubleshooting drills and others.

## Labs

| Domain | Lab | Tools |
| :--- | :--- | :--- |
| Containers | [Container filesystem from scratch](./containers/rootfs-from-scratch) | `unshare`, `mount`, `pivot_root`, `mknod`, `crane` |
| Networking | [Container bridge network from scratch](./networking/bridge-from-scratch) | `ip netns`, `veth`, `bridge`, `iptables` (NAT/DNAT) |
| Networking | [TCP echo server in Go](./networking/tcp-echo-server) | `go`, `net`, `nc`, `ss`, `strace` |
| Networking | [SSH tunnels and jump-only bastion](./networking/ssh-tunnels) | `ssh`, `sshd`, `ip netns`, `veth`, `curl` |
