package main

import (
	"fmt"
	"strings"
	"testing"
	"time"

	"github.com/pion/webrtc/v4"
)

func testBridge(t *testing.T) *Bridge {
	return &Bridge{pairingDir: t.TempDir(), peers: map[string]*peerConn{}, allPeers: map[*peerConn]struct{}{},
		trusted: map[string]DeviceRecord{}, pending: map[string]DeviceRecord{}}
}

func (b *Bridge) testPeer(t *testing.T, id string, manual bool) *peerConn {
	pc, err := webrtc.NewPeerConnection(webrtc.Configuration{})
	if err != nil {
		t.Fatal(err)
	}
	p := &peerConn{deviceID: id, manual: manual, pc: pc}
	b.mu.Lock()
	b.allPeers[p] = struct{}{}
	b.mu.Unlock()
	t.Cleanup(func() { b.cleanupPeer(p) })
	b.registerOrAuthPeer(p)
	return p
}

func (b *Bridge) testDecision(id, action string) {
	b.handleStdinLine([]byte(fmt.Sprintf(`{"type":"device","action":"%s","id":"%s"}`, action, id)))
}

func TestDisconnectGrace(t *testing.T) {
	b := testBridge(t)
	p := b.testPeer(t, randomHex(32), false)
	b.connectionChanged(p, webrtc.PeerConnectionStateDisconnected)
	first := p.disconnectEpoch
	if p.closed || p.disconnectTimer == nil {
		t.Fatal("premature teardown")
	}
	b.connectionChanged(p, webrtc.PeerConnectionStateConnected)
	if p.closed || p.disconnectTimer != nil {
		t.Fatal("recovery timer")
	}
	b.connectionChanged(p, webrtc.PeerConnectionStateDisconnected)
	b.closePeer(p, first)
	if p.closed {
		t.Fatal("old timer closed new connection")
	}
	b.connectionChanged(p, webrtc.PeerConnectionStateFailed)
	if !p.closed || p.disconnectTimer != nil || len(b.pending) > 0 {
		t.Fatal("failed connection retained")
	}
	b.testDecision(p.deviceID, "allow")
	if len(b.trusted) > 0 {
		t.Fatal("stale approval accepted")
	}
}

func TestApprovalLifecycle(t *testing.T) {
	b := testBridge(t)
	id := randomHex(32)
	old := b.testPeer(t, id, false)
	current := b.testPeer(t, id, false)
	b.expireApproval(old)
	b.cleanupPeer(old)
	b.mu.Lock()
	if len(b.pending) != 1 || b.peers[id] != current {
		t.Error("replacement lost")
	}
	b.mu.Unlock()
	b.testDecision(id, "deny")
	auto := b.testPeer(t, id, false)
	b.mu.Lock()
	if len(b.pending) != 0 || b.peers[id] != nil || time.Until(b.deniedUntil[id]) < 9*time.Minute {
		t.Error("automatic retry not blocked")
	}
	b.mu.Unlock()
	manual := b.testPeer(t, id, true)
	b.testDecision(id, "allow")
	b.expireApproval(manual)
	if !b.isTrusted(manual) || b.isTrusted(auto) {
		t.Fatal("manual reapproval")
	}
	b.testDecision(id, "revoke")
	if b.isTrusted(manual) {
		t.Fatal("still authorized")
	}
	b.mu.Lock()
	b.deniedUntil[id] = time.Now().Add(-time.Second)
	b.mu.Unlock()
	next := b.testPeer(t, id, false)
	b.mu.Lock()
	if b.peers[id] != next || len(b.pending) != 1 {
		t.Error("cooldown failed to expire")
	}
	b.mu.Unlock()
	b.expireApproval(next)
	b.mu.Lock()
	defer b.mu.Unlock()
	if len(b.pending) != 0 || b.peers[id] != nil {
		t.Error("stale approval")
	}
}

func TestFullQueueAndDiscoveryName(t *testing.T) {
	b := testBridge(t)
	b.macID = "aabbcc0123456789"
	b.macName = "Private device"
	if b.discoveryName() != "Mac · AABBCC" {
		t.Fatal("wrong discovery name")
	}
	for i := 0; i < maxPending; i++ {
		b.pending[randomHex(32)] = DeviceRecord{}
	}
	p := b.testPeer(t, randomHex(32), false)
	if b.peers[p.deviceID] != nil || len(b.pending) != maxPending {
		t.Fatal("overflow peer was admitted")
	}
}

func TestClipboardCodePoints(t *testing.T) {
	for _, s := range []string{strings.Repeat("🙂", 16000), strings.Repeat("中", 16000), strings.Repeat("e\u0301", 8000)} {
		if !validClipText(s) || validClipText(s+"a") {
			t.Fatal("incorrect scalar limit")
		}
	}
	if validClipText(string([]byte{0xff})) {
		t.Fatal("invalid UTF-8")
	}
}
