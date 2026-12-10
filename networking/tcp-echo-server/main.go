package main

import (
	"bytes"
	"errors"
	"io"
	"log"
	"net"
)

func main() {
	// socket() + setsockopt(SO_REUSEADDR) + bind() + listen() in one call.
	log.Println("[*] Listening on 0.0.0.0:6543...")
	ln, err := net.Listen("tcp", "0.0.0.0:6543")
	if err != nil {
		log.Fatalf("Error: listen failed: %v", err)
	}
	defer ln.Close()
	log.Println("[+] Echo server is up.")

	for {
		// accept() in an infinite loop. One client at a time.
		conn, err := ln.Accept()
		if err != nil {
			log.Fatalf("Error: accept failed: %v", err)
		}
		client := conn.RemoteAddr().String()
		log.Printf("[*] New connection from %s...", client)

		var all bytes.Buffer // the Python "chunks" list
		chunk := make([]byte, 2048)
		for {
			n, err := conn.Read(chunk)
			if n > 0 {
				all.Write(chunk[:n])
			}
			if errors.Is(err, io.EOF) {
				break // client is done sending
			}
			if err != nil {
				log.Printf("Error: read from %s failed: %v", client, err)
				break
			}
		}

		// Echo everything back once the client has finished sending.
		if _, err := conn.Write(all.Bytes()); err != nil {
			log.Printf("Error: write to %s failed: %v", client, err)
		} else {
			log.Printf("[+] Echoed %d bytes back to %s.", all.Len(), client)
		}
		conn.Close()
	}
}
