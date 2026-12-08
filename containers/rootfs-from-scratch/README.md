# Container filesystem from scratch

A minimal Docker-like container launcher built from standard Linux tools
(`unshare`, `mount`, `pivot_root`, `mknod`). It extracts an Alpine rootfs
with `crane` and runs a command in isolated mount, PID, UTS, cgroup and 
network namespaces.

Based on the [iximiuz Labs How Container Filesystem Works: Building a Docker-like Container From Scratch tutorial](https://labs.iximiuz.com/tutorials/container-filesystem-from-scratch).

## How it works

`run-container.sh` uses a self-re-execution pattern (`--child`) so host setup,
namespace initialization, and post-`pivot_root` hardening all run from a single
script:

```text
Host (Stage 1)
+----------------------------------------------------------------------+
| 1. crane export alpine:3 -> /opt/<name>/rootfs                       |
| 2. Write /opt/<name>/{hosts,hostname,resolv.conf}                    |
+----------------------------------------------------------------------+
                                   |
                                   | exec unshare (--mount --pid --fork
                                   |               --cgroup --uts --net)
                                   v
New namespaces -- PID 1 (Stage 2)
+----------------------------------------------------------------------+
| 3. mount --make-rslave / & bind-mount rootfs onto itself (private)   |
| 4. Mount /proc, minimal /dev (tmpfs + mknod), ro /sys & cgroup2      |
| 5. Bind-mount custom /etc/{hosts,hostname,resolv.conf}               |
+----------------------------------------------------------------------+
                                   |
                                   | pivot_root . .oldroot
                                   | exec /bin/sh
                                   v
Isolated Alpine container -- PID 1 (Stage 3)
+----------------------------------------------------------------------+
| 6. umount -l /.oldroot && rmdir /.oldroot                            |
| 7. Set UTS hostname, remount /proc/* ro, mask sensitive /proc & /sys |
| 8. exec <command> (replaces setup shell as PID 1)                    |
+----------------------------------------------------------------------+
```

## Prerequisites

- Linux host with root / `sudo` access (cgroup v2 required)
- [`crane`](https://github.com/google/go-containerregistry/blob/main/cmd/crane/README.md) (to export the OCI image filesystem), available in root's `PATH`

## Usage

```bash
chmod +x run-container.sh

# Launch an interactive Alpine shell
sudo ./run-container.sh alpine-box

# Run a single command inside the container
sudo ./run-container.sh alpine-box ps aux
```

Inside the container you can verify isolation with:

```bash
cat /etc/os-release  # Alpine Linux
ps aux               # only PID 1 (and ps itself)
hostname             # alpine-box
findmnt              # isolated mount table
```

## Cleanup

All mounts disappear automatically when the container exits. To remove the 
unpacked rootfs from disk:

```bash
sudo rm -rf /opt/alpine-box
```
