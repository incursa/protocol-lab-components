package main

import (
	"context"
	"crypto/tls"
	"encoding/json"
	"io"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"slices"
	"testing"
	"time"

	"github.com/quic-go/quic-go/http3"
	webtransport "github.com/quic-go/webtransport-go"
)

func TestRequestProofMatchesHTTP3Peer(t *testing.T) {
	certs := filepath.Join("..", "..", "..", "implementations", "webtransport-go", "certs")
	cert, err := tls.LoadX509KeyPair(filepath.Join(certs, "leaf.pem"), filepath.Join(certs, "leaf-key.pem"))
	if err != nil {
		t.Fatal(err)
	}
	roots, err := loadRoots(filepath.Join("..", "certs", "root.pem"))
	if err != nil {
		t.Fatal(err)
	}
	for _, spec := range []scenarioSpec{
		{ID: streamScenarioID, ProfileID: streamProfileID},
		{ID: datagramScenarioID, ProfileID: datagramProfileID, Datagram: true},
	} {
		t.Run(spec.ID, func(t *testing.T) {
			conn, err := net.ListenPacket("udp4", "127.0.0.1:0")
			if err != nil {
				t.Fatal(err)
			}
			defer conn.Close()
			h3 := &http3.Server{TLSConfig: http3.ConfigureTLSConfig(&tls.Config{
				Certificates: []tls.Certificate{cert}, MinVersion: tls.VersionTLS13,
			})}
			webtransport.ConfigureHTTP3Server(h3)
			server := &webtransport.Server{H3: h3}
			defer server.Close()
			type request struct {
				method, protocol string
				err              error
			}
			observed := make(chan request, 1)
			h3.Handler = http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				got := request{method: r.Method, protocol: r.Proto}
				session, err := server.Upgrade(w, r)
				if err == nil {
					err = echoSession(session, spec.Datagram)
				}
				got.err = err
				observed <- got
			})
			stopped := make(chan error, 1)
			go func() { stopped <- server.Serve(conn) }()

			actual, logical, err := normalizeTarget(conn.LocalAddr().String())
			if err != nil {
				t.Fatal(err)
			}
			op, err := runOperation(actual, logical, roots, spec, makePayload(), makeDatagramPayloadSet())
			if err != nil {
				t.Fatal(err)
			}
			var got request
			select {
			case serveErr := <-stopped:
				t.Fatalf("peer stopped: %v", serveErr)
			case got = <-observed:
				if got.err != nil {
					t.Fatal(got.err)
				}
			case <-time.After(operationTimeout):
				t.Fatal("peer did not finish")
			}
			t.Logf("HTTP/3 peer received :method=%s :protocol=%s", got.method, got.protocol)
			if got.method != http.MethodConnect || got.protocol != "webtransport-h3" {
				t.Fatalf("unexpected extended CONNECT request: %+v", got)
			}
			checkRequestArtifacts(t, spec, op, got.method, got.protocol)
		})
	}
}

func checkRequestArtifacts(t *testing.T, spec scenarioSpec, op operationResult, method, protocol string) {
	t.Helper()
	dir := t.TempDir()
	writeProofArtifacts(dir, spec, op)
	writeResult(dir, spec, summaryFromOperation(op))
	var result struct{ ProtocolProof protocolProof }
	var proof protocolProof
	var validation struct{ Checks []string }
	for name, value := range map[string]any{"result.json": &result, "protocol-proof.json": &proof, "validation.json": &validation} {
		data, err := os.ReadFile(filepath.Join(dir, name))
		if err != nil {
			t.Fatal(err)
		}
		if err := json.Unmarshal(data, value); err != nil {
			t.Fatal(err)
		}
	}
	for name, p := range map[string]protocolProof{"result.json": result.ProtocolProof, "protocol-proof.json": proof} {
		if p.Protocol != "webtransport" || p.RequestMethod != method || p.RequestProtocol != protocol {
			t.Errorf("%s reports family %q, method %q, protocol %q for %s %s", name, p.Protocol, p.RequestMethod, p.RequestProtocol, method, protocol)
		}
	}
	if !slices.Contains(validation.Checks, "pseudo-protocol:"+protocol) || slices.Contains(validation.Checks, "pseudo-protocol:webtransport") {
		t.Errorf("validation.json disagrees with peer: %v", validation.Checks)
	}
}

func echoSession(session *webtransport.Session, datagram bool) error {
	ctx, cancel := context.WithTimeout(session.Context(), operationTimeout)
	defer cancel()
	if datagram {
		for range datagramCount {
			data, err := session.ReceiveDatagram(ctx)
			if err != nil {
				return err
			}
			if err := session.SendDatagram(data); err != nil {
				return err
			}
		}
		return nil
	}
	stream, err := session.AcceptStream(ctx)
	if err != nil {
		return err
	}
	if err := stream.SetDeadline(time.Now().Add(operationTimeout)); err != nil {
		return err
	}
	if _, err := io.Copy(stream, io.LimitReader(stream, payloadBytes+1)); err != nil {
		return err
	}
	return stream.Close()
}
