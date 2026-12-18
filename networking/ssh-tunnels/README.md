# SSH tunnel lab
 
A small sandbox on a single Linux host for practicing the four SSH tunnel types. 
It uses network namespaces and throwaway `sshd` instances, so your real SSH 
config is never touched.
 
Based on the [iximiuz Labs "Master SSH Tunnels" skill path](https://labs.iximiuz.com/skill-paths/master-ssh-tunnels).
 
## Setup

```text
+---------------------+          +----------------------+          +---------------------+
| ns-work             |          | ns-bastion           |          | ns-app              |
|                     |   veth   |                      |   veth   |                     |
| 10.10.0.2/24        |<-------->| 10.10.0.1/24         |<-------->| 10.20.0.2/24        |
|                     |          | 10.20.0.1/24         |          |                     |
| http 127.0.0.1:7000 |          | ip_forward = 0       |          | sshd (:22)          |
| (no route to        |          | sshd (:22)           |          | http 127.0.0.1:9000 |
|  10.20.0.0/24)      |          | ForceCommand: jump   |          | http 0.0.0.0:9200   |
+---------------------+          +----------------------+          +---------------------+
```
 
`ns-work` has no route to `10.20.0.0/24` and the bastion doesn't forward 
packets, so SSH tunnels are the only way in.
 
## Usage
 
Requires Linux with sudo, `iproute2`, `openssh-server`, `python3` and `curl`.
 
```bash
chmod +x ssh-lab.sh

sudo ./ssh-lab.sh up    # creates the lab

sudo ./ssh-lab.sh test  # runs the 6 checks

sudo ./ssh-lab.sh down  # removes everything
```
 
## The four tunnels
 
Run these inside `ns-work` (`sudo ip netns exec ns-work bash`) after `up`:
 
```bash
C="-F /tmp/ssh-lab/ssh_config"
```
 
| Type | Command | Then |
|---|---|---|
| Local `-L` | `ssh $C -f -N -L 8081:10.20.0.2:9200 bastion` | `curl localhost:8081` |
| Jump `-J` + `-L` | `ssh $C -f -N -J bastion -L 8082:127.0.0.1:9000 app` | `curl localhost:8082` |
| Remote `-R` | `ssh $C -f -N -R 0.0.0.0:8083:127.0.0.1:7000 bastion` | `curl 10.20.0.1:8083` from `ns-app` |
| Dynamic `-D` | `ssh $C -f -N -D 1080 bastion` | `curl --socks5-hostname localhost:1080 http://10.20.0.2:9200` |
 
What each one does:
 
- **`-L local_port:host:port`** opens a port on your machine. Traffic goes 
through the SSH server, which connects to `host:port`.
- **`-J` + `-L`** is for services bound to the target's own loopback. 
`-J bastion` makes the SSH session end on `app`, so `127.0.0.1:9000` means *app's* loopback.
- **`-R remote_port:host:port`** is the reverse: the SSH server opens the port 
and sends traffic back to you. Binding to `0.0.0.0` needs `GatewayPorts yes` on that server.
- **`-D port`** turns ssh into a SOCKS5 proxy that can reach any host the server can.
 
Common flags: `-N` runs no remote command, `-f` sends ssh to the background. 
Stop a background tunnel with `pkill -f 'ssh .* -N'`.
 
## Config snippets for real use
 
Client, in `~/.ssh/config`:
 
```sshconfig
Host bastion
    HostName 203.0.113.10
    User ops
 
Host inventory
    HostName 10.20.0.2
    User ops
    ProxyJump bastion
    LocalForward 8080 127.0.0.1:9000
```
 
Then `ssh -N inventory` opens the tunnel.
 
Hardened bastion, in `/etc/ssh/sshd_config.d/99-bastion.conf` (restricts 
users to forwarding only):
 
```sshconfig
Match User ops
    PermitTTY no
    ForceCommand echo "Forwarding only"
 
Match User dev
    PermitTTY no
    ForceCommand echo "Forwarding only"
    PermitOpen 10.20.0.2:9200
```
 
Check with `sudo sshd -t`, then `sudo systemctl reload ssh`. Note that 
`PermitOpen` compares literally, so list both the name and the IP if users may
 use either.
 