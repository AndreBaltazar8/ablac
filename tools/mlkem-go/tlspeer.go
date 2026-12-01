// Go's crypto/tls as the other end of the X25519MLKEM768 handshake of abla/tls/pure (tools/test-mlkem-go-differential.sh):
//
//	tlspeer server PORT CERT KEY COUNT GROUPS     serves COUNT connections, offering only GROUPS (comma list of x25519mlkem768, x25519, p256), and prints
//	                                              "SERVER ok group=<name> version=<hex>" or "SERVER error <text>" for each
//	tlspeer client PORT CA COUNT GROUPS           connects COUNT times as "localhost", trusting CA, and prints the same lines with CLIENT
package main

import (
	"crypto/tls"
	"crypto/x509"
	"fmt"
	"net"
	"os"
	"strconv"
	"strings"
	"time"
)

func groups(list string) []tls.CurveID {
	var out []tls.CurveID
	for _, name := range strings.Split(list, ",") {
		switch name {
		case "x25519mlkem768":
			out = append(out, tls.X25519MLKEM768)
		case "x25519":
			out = append(out, tls.X25519)
		case "p256":
			out = append(out, tls.CurveP256)
		default:
			fmt.Fprintln(os.Stderr, "unknown group", name)
			os.Exit(2)
		}
	}
	return out
}

func name(id tls.CurveID) string {
	switch id {
	case tls.X25519MLKEM768:
		return "x25519mlkem768"
	case tls.X25519:
		return "x25519"
	case tls.CurveP256:
		return "p256"
	}
	return fmt.Sprint("curve-", uint16(id))
}

func report(role string, state tls.ConnectionState, err error) {
	if err != nil {
		fmt.Println(role, "error", err)
		return
	}
	fmt.Printf("%s ok group=%s version=%x\n", role, name(state.CurveID), state.Version)
}

func main() {
	countAt := 5
	if os.Args[1] == "client" {
		countAt = 4
	}
	count, _ := strconv.Atoi(os.Args[countAt])
	switch os.Args[1] {
	case "server":
		certificate, err := tls.LoadX509KeyPair(os.Args[3], os.Args[4])
		if err != nil {
			fmt.Fprintln(os.Stderr, err)
			os.Exit(2)
		}
		config := &tls.Config{Certificates: []tls.Certificate{certificate}, MinVersion: tls.VersionTLS13, CurvePreferences: groups(os.Args[6])}
		listener, err := net.Listen("tcp", "127.0.0.1:"+os.Args[2])
		if err != nil {
			fmt.Fprintln(os.Stderr, err)
			os.Exit(2)
		}
		fmt.Println("listening")
		for i := 0; i < count; i++ {
			connection, err := listener.Accept()
			if err != nil {
				continue
			}
			connection.SetDeadline(time.Now().Add(2 * time.Second))
			secured := tls.Server(connection, config)
			err = secured.Handshake()
			if err == nil { // the client's Finished was read: the keys agree; read what it sends until it closes
				buffer := make([]byte, 16)
				secured.Read(buffer)
			}
			report("SERVER", secured.ConnectionState(), err)
			connection.Close()
		}
	case "client":
		pem, err := os.ReadFile(os.Args[3])
		if err != nil {
			fmt.Fprintln(os.Stderr, err)
			os.Exit(2)
		}
		pool := x509.NewCertPool()
		pool.AppendCertsFromPEM(pem)
		config := &tls.Config{RootCAs: pool, ServerName: "localhost", MinVersion: tls.VersionTLS13, CurvePreferences: groups(os.Args[5])}
		for i := 0; i < count; i++ {
			connection, err := net.DialTimeout("tcp", "127.0.0.1:"+os.Args[2], 2*time.Second)
			if err != nil {
				fmt.Println("CLIENT error", err)
				continue
			}
			connection.SetDeadline(time.Now().Add(2 * time.Second))
			secured := tls.Client(connection, config)
			err = secured.Handshake()
			if err == nil {
				secured.Write([]byte("ping"))
			}
			report("CLIENT", secured.ConnectionState(), err)
			connection.Close()
		}
	}
}
