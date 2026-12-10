# A simple TCP echo-server in Go

A minimal, blocking TCP echo server written with only Go's standard library 
(`net`, `io`, `bytes`, `log`). It is a line-for-line port of the Python socket 
tutorial: accept one client, read until the client stops sending, echo 
everything back, close, and repeat.

Based on the [iximiuz Labs How Servers Work: A Hands-On Introduction to TCP Sockets tutorial](https://labs.iximiuz.com/tutorials/how-servers-work-tcp-sockets).

## How it works

`main.go` listens on `0.0.0.0:6543` and serves one client at a time.

```text
    Client (nc)                          Server (main.go)
        |                                     |  net.Listen("tcp", "0.0.0.0:6543")
        |                                     |    = socket + SO_REUSEADDR + bind + listen
        |                                     |  ln.Accept() <- blocks, waiting
        |  1. connect  (SYN, SYN-ACK, ACK)    |
        |------------------------------------>|  Accept() returns conn
        |                                     |
        |  2. send "hello\n"                  |
        |------------------------------------>|  conn.Read() -> append to buffer
        |                                     |
        |  3. half-close  (FIN)               |
        |------------------------------------>|  conn.Read() -> io.EOF
        |                                     |
        |  4. echo "hello\n"  (whole buffer)  |
        |<------------------------------------|  conn.Write(buffer)
        |                                     |
        |  5. close                           |
        |<------------------------------------|  conn.Close()
        |                                     |
        |                                     |  back to ln.Accept() for next client
```

## Prerequisites

- `Go` (any recent version) with a working toolchain
- `nc` (OpenBSD netcat, which supports `-N`) for testing
- Optional: `ss` (from `iproute2`) to inspect the listening socket, and `strace` to 
watch the underlying syscalls

## Usage

```bash
# Terminal 1: start the server (listens on 0.0.0.0:6543)
go run .

# Terminal 2: verify the listening socket
ss -tulpn | grep 6543

# Terminal 2: send bytes, -N half-closes after stdin EOF, which triggers the echo
printf "Hello server\n" | nc -N 127.0.0.1 6543
```

Prove the server is sequential (second client blocks until the first finishes):

```bash
# Terminal A (first client): connect and stay idle
nc -N 127.0.0.1 6543

# Terminal B (second client): this hangs...
printf "Second client\n" | nc -N 127.0.0.1 6543

# Back in Terminal A: type "hi", press Enter, then Ctrl+D.
# A gets "hi" echoed, and B immediately gets "second client".
```
