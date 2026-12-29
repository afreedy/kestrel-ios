// kestrel-away gives this computer an internet address that a paired iPhone or iPad can
// reach from any network, with Tailscale Funnel. Bridge/away.mjs starts it. It needs no
// administrator and leaves the computer's own network settings as they are.
//
// It says what is going on as one JSON object to a line, and ends when its input closes:
//
//	{"state":"signin","url":"…"}   the owner has to sign in to Tailscale
//	{"state":"approve"}            someone else has to let this computer into their network
//	{"state":"allow","url":"…"}    the owner has to allow Funnel, once
//	{"state":"on","name":"…"}      the address works
//	{"state":"failed"}             it couldn't, and has ended
//
// What comes in goes to the bridge's outer door, which answers only paired devices.
package main

import (
	"context"
	"crypto/tls"
	"encoding/json"
	"flag"
	"io"
	"net"
	"os"
	"strings"
	"time"

	"tailscale.com/envknob"
	"tailscale.com/ipn"
	"tailscale.com/tsnet"
)

type news struct {
	State string `json:"state"`
	URL   string `json:"url,omitempty"`
	Name  string `json:"name,omitempty"`
}

var last news

func say(now news) {
	if now == last {
		return
	}
	last = now
	line, _ := json.Marshal(now)
	os.Stdout.Write(append(line, '\n'))
}

// A link the owner is asked to open. Only Tailscale's own sites, and only over HTTPS.
func ours(link string) bool {
	host, ok := strings.CutPrefix(link, "https://")
	host, _, _ = strings.Cut(host, "/")
	return ok && (host == "tailscale.com" || strings.HasSuffix(host, ".tailscale.com"))
}

func main() {
	folder := flag.String("folder", "", "where the sign-in is kept")
	to := flag.String("to", "", "the bridge's outer door")
	flag.Parse()
	if host, _, err := net.SplitHostPort(*to); err != nil || host != "127.0.0.1" || *folder == "" {
		os.Exit(2)
	}
	ctx, stop := context.WithCancel(context.Background())
	// It never outlives the bridge.
	go func() { io.Copy(io.Discard, os.Stdin); stop() }()

	// Nothing about this computer goes to Tailscale's log service.
	envknob.SetNoLogsNoSupport()
	server := &tsnet.Server{Dir: *folder, Hostname: "kestrel", Logf: quiet, UserLogf: quiet}
	err := run(ctx, server, *to)
	done := make(chan struct{})
	go func() { server.Close(); close(done) }()
	select {
	case <-done:
	case <-time.After(3 * time.Second):
	}
	if err != nil && ctx.Err() == nil {
		io.WriteString(os.Stderr, err.Error()+"\n")
		say(news{State: "failed"})
		os.Exit(1)
	}
}

func quiet(format string, args ...any) {}

func run(ctx context.Context, server *tsnet.Server, to string) error {
	if err := server.Start(); err != nil {
		return err
	}
	local, err := server.LocalClient()
	if err != nil {
		return err
	}
	// Signed in, and allowed to have an address.
	var name string
	var asked time.Time
	var allow string
	for name == "" {
		status, err := local.StatusWithoutPeers(ctx)
		if err != nil {
			return err
		}
		switch status.BackendState {
		case ipn.NeedsMachineAuth.String():
			say(news{State: "approve"})
		case ipn.Running.String():
			if status.Self != nil && ipn.CheckFunnelAccess(443, status.Self) == nil && len(status.CertDomains) > 0 {
				name = status.CertDomains[0]
				continue
			}
			// The page both turns on certificates and allows Funnel. Asking again renews a link that ran out.
			if time.Since(asked) > 2*time.Minute {
				asked = time.Now()
				if answer, err := local.QueryFeature(ctx, "funnel"); err == nil && !answer.Complete && ours(answer.URL) {
					allow = answer.URL
				}
			}
			if allow != "" {
				say(news{State: "allow", URL: allow})
			}
		default:
			if ours(status.AuthURL) {
				say(news{State: "signin", URL: status.AuthURL})
			}
		}
		if err := pause(ctx, time.Second); err != nil {
			return err
		}
	}
	listener, err := server.ListenFunnel("tcp", ":443", tsnet.FunnelOnly())
	if err != nil {
		return err
	}
	go func() { <-ctx.Done(); listener.Close() }()
	go func() {
		// The first certificate takes a while. A phone shouldn't be the one to wait for it.
		for try := 0; ctx.Err() == nil; try++ {
			limit, over := context.WithTimeout(ctx, 2*time.Minute)
			_, _, err := local.CertPair(limit, name)
			over()
			if err == nil {
				say(news{State: "on", Name: name})
				return
			}
			io.WriteString(os.Stderr, err.Error()+"\n")
			pause(ctx, time.Duration(min(5<<try, 300))*time.Second)
		}
	}()
	// Someone who only knocks gets little room. The bridge limits those who get further.
	knocking := make(chan struct{}, 32)
	for {
		visitor, err := listener.Accept()
		if err != nil {
			return err
		}
		select {
		case knocking <- struct{}{}:
			go func() {
				ready := greet(ctx, visitor)
				<-knocking
				if ready {
					join(visitor, to)
				} else {
					visitor.Close()
				}
			}()
		default:
			visitor.Close()
		}
	}
}

func pause(ctx context.Context, wait time.Duration) error {
	select {
	case <-ctx.Done():
		return ctx.Err()
	case <-time.After(wait):
		return nil
	}
}

func greet(ctx context.Context, visitor net.Conn) bool {
	secure, ok := visitor.(*tls.Conn)
	if !ok {
		return false
	}
	limit, over := context.WithTimeout(ctx, 15*time.Second)
	defer over()
	return secure.HandshakeContext(limit) == nil
}

func join(visitor net.Conn, to string) {
	defer visitor.Close()
	bridge, err := net.DialTimeout("tcp", to, 5*time.Second)
	if err != nil {
		return
	}
	defer bridge.Close()
	over := make(chan struct{}, 2)
	pass := func(to, from net.Conn) {
		io.Copy(to, from)
		// The other way may still have an answer to finish.
		if half, ok := to.(interface{ CloseWrite() error }); ok {
			half.CloseWrite()
		}
		over <- struct{}{}
	}
	go pass(bridge, visitor)
	pass(visitor, bridge)
	// Once the bridge is done, so is the visitor.
}
