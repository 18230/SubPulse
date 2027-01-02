package main

import (
	"bufio"
	"bytes"
	"context"
	"crypto/rand"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"flag"
	"fmt"
	"io"
	"net/http"
	"os"
	"os/signal"
	"path/filepath"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"syscall"
	"time"

	"github.com/pion/ice/v4"
	"github.com/pion/webrtc/v4"
)

const (
	maxDictationBytes = 5 * 60 * 16000 * 2 // 5 minutes PCM16 16kHz mono
	maxImageBytes     = 10 * 1024 * 1024
	maxClipItems      = 10
	disconnectGrace   = 5 * time.Second
	approvalLifetime  = 2 * time.Minute
	rejectionCooldown = 10 * time.Minute
	maxPending        = 12
	chunkSize         = 32000
	controlLabel      = "control"
	dictationLabel    = "dictation"
)

var (
	hex32Re = regexp.MustCompile(`^[a-f0-9]{32}$`)
	hex64Re = regexp.MustCompile(`^[a-f0-9]{64}$`)
)

type DeviceRecord struct {
	ID   string `json:"id"`
	Name string `json:"name"`
	IP   string `json:"ip"`
	TS   int64  `json:"ts"`
}

type ClipItem struct {
	ID         int64  `json:"id"`
	Kind       string `json:"kind"`
	Text       string `json:"text,omitempty"`
	Original   string `json:"original,omitempty"`
	Translated bool   `json:"translated,omitempty"`
	Bytes      int    `json:"bytes,omitempty"`
	TS         int64  `json:"ts"`
	Path       string `json:"-"`
	Origin     string `json:"origin,omitempty"`
}

type pendingOffer struct {
	Manual     bool   `json:"manual"`
	ReqID      string `json:"reqId"`
	DeviceID   string `json:"deviceId"`
	DeviceName string `json:"deviceName"`
	OfferSDP   string `json:"offerSdp"`
}

type answerItem struct {
	ReqID     string `json:"reqId"`
	AnswerSDP string `json:"answerSdp"`
}

type peerConn struct {
	manual          bool
	disconnectTimer *time.Timer // protected by p.mu
	disconnectEpoch uint64
	approvalTimer   *time.Timer // protected by b.mu
	id              string
	deviceID        string
	deviceName      string
	pc              *webrtc.PeerConnection
	ctrl            *webrtc.DataChannel
	dict            *webrtc.DataChannel
	mu              sync.Mutex
	activeGen       int
	holding         bool
	pcm             []byte
	closed          bool
	upload          *upload
	downloading     bool
}

type Bridge struct {
	pairingDir string
	clipsDir   string
	signalURL  string
	macID      string
	macName    string

	devicesMu sync.Mutex // serialize snapshots with their delivery to Swift
	pngMu     sync.Mutex // one full image decode at a time, independent of signaling and audio
	outMu     sync.Mutex
	wake      chan struct{}
	binaryPCM bool

	mu               sync.Mutex
	allowInput       bool
	targetLabel      string
	translateEnabled bool
	trusted          map[string]DeviceRecord
	pending          map[string]DeviceRecord
	deniedUntil      map[string]time.Time
	peers            map[string]*peerConn // by deviceID (active peer)
	allPeers         map[*peerConn]struct{}
	clips            []ClipItem
	replies          map[string]chan map[string]any
	answersQueue     []answerItem
	generation       int
	activeDictPeer   *peerConn
	activeDictGen    int
	lastWebClipID    int64
}

func randomHex(nBytes int) string {
	b := make([]byte, nBytes)
	_, _ = rand.Read(b)
	return hex.EncodeToString(b)
}

func (b *Bridge) emit(event string, fields map[string]any) {
	if fields == nil {
		fields = map[string]any{}
	}
	fields["event"] = event
	raw, err := json.Marshal(fields)
	if err != nil {
		return
	}
	b.outMu.Lock()
	defer b.outMu.Unlock()
	_, _ = os.Stdout.Write(append(raw, '\n'))
}

func (b *Bridge) emitAudio(gen int, data []byte) {
	if !b.binaryPCM {
		b.emit("pcm", map[string]any{"session": gen, "data": base64.StdEncoding.EncodeToString(data)})
		return
	}
	b.outMu.Lock()
	defer b.outMu.Unlock()
	fmt.Fprintf(os.Stdout, "@%d:%d\n", gen, len(data))
	_, _ = os.Stdout.Write(data)
}

func (b *Bridge) loadOrCreateMacID() {
	p := filepath.Join(b.pairingDir, "webrtc_mac_id")
	if data, err := os.ReadFile(p); err == nil {
		id := strings.TrimSpace(string(data))
		if len(id) >= 16 && len(id) <= 64 {
			b.macID = id
			return
		}
	}
	b.macID = randomHex(16)
	_ = os.WriteFile(p, []byte(b.macID), 0o600)
}

// Only trusted, directly connected peers get the real host name.
func (b *Bridge) discoveryName() string {
	return "Mac · " + strings.ToUpper(b.macID[:min(6, len(b.macID))])
}

func (b *Bridge) loadTrusted() {
	p := filepath.Join(b.pairingDir, "web_devices.json")
	data, err := os.ReadFile(p)
	if err != nil {
		return
	}
	var list []DeviceRecord
	if err := json.Unmarshal(data, &list); err != nil {
		return
	}
	for _, d := range list {
		if hex64Re.MatchString(d.ID) {
			b.trusted[d.ID] = d
		}
	}
}

func (b *Bridge) saveTrustedLocked() {
	list := make([]DeviceRecord, 0, len(b.trusted))
	for _, d := range b.trusted {
		list = append(list, d)
	}
	raw, err := json.MarshalIndent(list, "", "  ")
	if err != nil {
		return
	}
	tmp := filepath.Join(b.pairingDir, "web_devices.json.tmp")
	p := filepath.Join(b.pairingDir, "web_devices.json")
	if os.WriteFile(tmp, raw, 0o600) == nil {
		_ = os.Rename(tmp, p)
	}
}

func (b *Bridge) emitDevices() {
	b.devicesMu.Lock()
	defer b.devicesMu.Unlock()
	b.mu.Lock()
	pend := make([]DeviceRecord, 0, len(b.pending))
	for _, d := range b.pending {
		pend = append(pend, d)
	}
	trus := make([]DeviceRecord, 0, len(b.trusted))
	for _, d := range b.trusted {
		trus = append(trus, d)
	}
	b.mu.Unlock()
	b.emit("devices", map[string]any{"pending": pend, "trusted": trus})
}

func (b *Bridge) sendJSON(dc *webrtc.DataChannel, payload map[string]any) {
	if dc == nil || dc.ReadyState() != webrtc.DataChannelStateOpen {
		return
	}
	raw, err := json.Marshal(payload)
	if err != nil {
		return
	}
	if len(raw) > 48000 && dc.Label() == controlLabel {
		id := randomHex(12)
		for offset := 0; offset < len(raw); offset += clipChunk {
			end := min(offset+clipChunk, len(raw))
			part, _ := json.Marshal(map[string]any{"type": "ctrl_part", "key": id, "offset": offset, "total": len(raw), "data": base64.StdEncoding.EncodeToString(raw[offset:end])})
			if dc.SendText(string(part)) != nil {
				return
			}
		}
		return
	}
	_ = dc.SendText(string(raw))
}

func (b *Bridge) broadcastCtrl(payload map[string]any) {
	b.mu.Lock()
	var targets []*webrtc.DataChannel
	for devID, pc := range b.peers {
		if _, ok := b.trusted[devID]; ok && pc.ctrl != nil {
			targets = append(targets, pc.ctrl)
		}
	}
	b.mu.Unlock()
	for _, dc := range targets {
		b.sendJSON(dc, payload)
	}
}

func filterHostOnlySDP(sdp string) string {
	lines := strings.Split(sdp, "\n")
	out := make([]string, 0, len(lines))
	for _, raw := range lines {
		line := strings.TrimSuffix(raw, "\r")
		if strings.HasPrefix(line, "a=candidate:") {
			lower := strings.ToLower(line)
			if !strings.Contains(lower, " typ host") {
				continue
			}
			// Keep only private/link-local/mDNS host candidates.
			fields := strings.Fields(line)
			if len(fields) >= 5 {
				addr := strings.ToLower(fields[4])
				allowed := strings.HasSuffix(addr, ".local") ||
					strings.HasPrefix(addr, "192.168.") ||
					strings.HasPrefix(addr, "10.") ||
					strings.HasPrefix(addr, "fe80:") ||
					strings.HasPrefix(addr, "fc") ||
					strings.HasPrefix(addr, "fd") ||
					is172Private(addr)
				if !allowed {
					continue
				}
			}
		}
		out = append(out, line)
	}
	return strings.Join(out, "\r\n")
}

func is172Private(addr string) bool {
	if !strings.HasPrefix(addr, "172.") {
		return false
	}
	parts := strings.SplitN(addr, ".", 3)
	if len(parts) < 2 {
		return false
	}
	n, err := strconv.Atoi(parts[1])
	return err == nil && n >= 16 && n <= 31
}

func parseFinish(action string) (ok, pressReturn, attachClip, translate bool) {
	if action == "finish" {
		return true, false, false, false
	}
	if !strings.HasPrefix(action, "finish_") {
		return false, false, false, false
	}
	parts := strings.Split(action[len("finish_"):], "_")
	seen := map[string]bool{}
	for _, p := range parts {
		switch p {
		case "return", "clip", "translate":
			if seen[p] {
				return false, false, false, false
			}
			seen[p] = true
		default:
			return false, false, false, false
		}
	}
	return true, seen["return"], seen["clip"], seen["translate"]
}

func (b *Bridge) handleOffer(offer pendingOffer) {
	if !hex64Re.MatchString(offer.DeviceID) || offer.OfferSDP == "" {
		return
	}
	se := webrtc.SettingEngine{}
	se.SetIncludeLoopbackCandidate(false)
	se.SetICEMulticastDNSMode(ice.MulticastDNSModeQueryOnly)
	se.SetInterfaceFilter(func(ifaceName string) bool {
		return strings.HasPrefix(ifaceName, "en")
	})
	api := webrtc.NewAPI(webrtc.WithSettingEngine(se))

	pc, err := api.NewPeerConnection(webrtc.Configuration{ICEServers: []webrtc.ICEServer{}})
	if err != nil {
		return
	}

	p := &peerConn{
		id:         offer.ReqID,
		manual:     offer.Manual,
		deviceID:   offer.DeviceID,
		deviceName: strings.TrimSpace(offer.DeviceName),
		pc:         pc,
	}
	if p.deviceName == "" {
		p.deviceName = "网页端"
	}

	b.mu.Lock()
	b.allPeers[p] = struct{}{}
	b.mu.Unlock()

	pc.OnConnectionStateChange(func(state webrtc.PeerConnectionState) {
		b.connectionChanged(p, state)
	})

	pc.OnDataChannel(func(dc *webrtc.DataChannel) {
		dc.OnClose(func() { go b.cleanupPeer(p) })
		switch dc.Label() {
		case controlLabel:
			p.mu.Lock()
			if p.closed || p.ctrl != nil {
				p.mu.Unlock()
				_ = dc.Close()
				return
			}
			p.ctrl = dc
			p.mu.Unlock()
			b.attachControl(p, dc)
		case dictationLabel:
			p.mu.Lock()
			if p.closed || p.dict != nil {
				p.mu.Unlock()
				_ = dc.Close()
				return
			}
			p.dict = dc
			p.mu.Unlock()
			b.attachDictation(p, dc)
		}
	})

	cleanOffer := filterHostOnlySDP(offer.OfferSDP)
	if err := pc.SetRemoteDescription(webrtc.SessionDescription{Type: webrtc.SDPTypeOffer, SDP: cleanOffer}); err != nil {
		_ = pc.Close()
		b.cleanupPeer(p)
		return
	}
	answer, err := pc.CreateAnswer(nil)
	if err != nil {
		_ = pc.Close()
		b.cleanupPeer(p)
		return
	}
	gatherDone := webrtc.GatheringCompletePromise(pc)
	if err := pc.SetLocalDescription(answer); err != nil {
		_ = pc.Close()
		b.cleanupPeer(p)
		return
	}
	select {
	case <-gatherDone:
	case <-time.After(2500 * time.Millisecond):
	}
	local := pc.LocalDescription()
	if local == nil {
		_ = pc.Close()
		b.cleanupPeer(p)
		return
	}
	filtered := filterHostOnlySDP(local.SDP)
	b.mu.Lock()
	b.answersQueue = append(b.answersQueue, answerItem{ReqID: offer.ReqID, AnswerSDP: filtered})
	select {
	case b.wake <- struct{}{}:
	default:
	}
	b.mu.Unlock()
}

func (b *Bridge) connectionChanged(p *peerConn, state webrtc.PeerConnectionState) {
	if state == webrtc.PeerConnectionStateFailed || state == webrtc.PeerConnectionStateClosed {
		b.cleanupPeer(p)
		return
	}
	p.mu.Lock()
	defer p.mu.Unlock()
	if p.closed {
		return
	}
	if state != webrtc.PeerConnectionStateDisconnected {
		if p.disconnectTimer != nil {
			p.disconnectTimer.Stop()
			p.disconnectTimer = nil
		}
		return
	}
	if p.disconnectTimer == nil {
		p.disconnectEpoch++
		epoch := p.disconnectEpoch
		p.disconnectTimer = time.AfterFunc(disconnectGrace, func() { b.closePeer(p, epoch) })
	}
}

func (b *Bridge) cleanupPeer(p *peerConn) { b.closePeer(p, 0) }

func (b *Bridge) closePeer(p *peerConn, epoch uint64) {
	p.mu.Lock()
	// A recovery can race a timer already queued on another goroutine.
	if p.closed || (epoch != 0 && (p.disconnectTimer == nil || p.disconnectEpoch != epoch ||
		p.pc.ConnectionState() != webrtc.PeerConnectionStateDisconnected)) {
		p.mu.Unlock()
		return
	}
	if p.disconnectTimer != nil {
		p.disconnectTimer.Stop()
		p.disconnectTimer = nil
	}
	p.closed = true
	if p.upload != nil {
		p.upload.timer.Stop()
		p.upload = nil
	}
	dictGen := p.activeGen
	p.holding = false
	p.pcm = nil
	p.activeGen = 0
	p.mu.Unlock()

	b.mu.Lock()
	delete(b.allPeers, p)
	if p.approvalTimer != nil {
		p.approvalTimer.Stop()
	}
	removed := false
	if b.peers[p.deviceID] == p {
		delete(b.peers, p.deviceID)
		_, removed = b.pending[p.deviceID]
		delete(b.pending, p.deviceID)
	}
	disconnectGen := 0
	if b.activeDictPeer == p && dictGen != 0 {
		disconnectGen = dictGen
		b.activeDictPeer = nil
		b.activeDictGen = 0
	}
	b.mu.Unlock()

	if removed {
		b.emitDevices()
	}
	_ = p.pc.Close()
	if disconnectGen != 0 {
		b.emit("disconnected", map[string]any{"session": disconnectGen})
	}
}

func (b *Bridge) attachControl(p *peerConn, dc *webrtc.DataChannel) {
	dc.OnOpen(func() {
		b.registerOrAuthPeer(p)
	})
	dc.OnMessage(func(msg webrtc.DataChannelMessage) {
		if msg.IsString {
			b.handleControlMsg(p, dc, msg.Data)
		} else if b.isTrusted(p) {
			b.receivePart(p, dc, msg.Data)
		}
	})
}

// Send a terminal response before closing so the browser stops auto-retrying.
func (b *Bridge) rejectPeer(p *peerConn, reason string) {
	b.sendJSON(p.ctrl, map[string]any{"type": "auth", "state": "denied", "reason": reason})
	time.AfterFunc(500*time.Millisecond, func() { b.cleanupPeer(p) })
}

func (b *Bridge) expireApproval(p *peerConn) {
	b.mu.Lock()
	_, waiting := b.pending[p.deviceID]
	if !waiting || b.peers[p.deviceID] != p {
		b.mu.Unlock()
		return
	}
	delete(b.pending, p.deviceID)
	delete(b.peers, p.deviceID)
	b.mu.Unlock()
	b.rejectPeer(p, "expired")
	b.emitDevices()
}

func (b *Bridge) registerOrAuthPeer(p *peerConn) {
	b.mu.Lock()
	if _, ok := b.allPeers[p]; !ok {
		b.mu.Unlock()
		return
	}
	now := time.Now()
	for id, until := range b.deniedUntil {
		if !until.After(now) {
			delete(b.deniedUntil, id)
		}
	}
	if _, blocked := b.deniedUntil[p.deviceID]; blocked && !p.manual {
		b.mu.Unlock()
		b.rejectPeer(p, "cooldown")
		return
	}
	_, known := b.trusted[p.deviceID]
	_, waiting := b.pending[p.deviceID]
	if !known && !waiting && len(b.pending) >= maxPending {
		b.mu.Unlock()
		b.rejectPeer(p, "busy")
		return
	}
	delete(b.deniedUntil, p.deviceID)
	if old, ok := b.peers[p.deviceID]; ok && old != p {
		go b.cleanupPeer(old)
	}
	b.peers[p.deviceID] = p
	if known {
		rec := b.trusted[p.deviceID]
		rec.IP = "WebRTC 局域网"
		rec.TS = time.Now().Unix()
		b.trusted[p.deviceID] = rec
		b.saveTrustedLocked()
		lbl := b.targetLabel
		tr := b.translateEnabled
		items := append([]ClipItem{}, b.clips...)
		allow := b.allowInput
		b.mu.Unlock()
		b.sendJSON(p.ctrl, map[string]any{
			"type":             "auth",
			"state":            "trusted",
			"macName":          b.macName,
			"clipV2":           true,
			"targetLabel":      lbl,
			"translateEnabled": tr,
			"allowInput":       allow,
		})
		b.sendJSON(p.ctrl, map[string]any{"type": "clip_list", "items": items})
		b.emit("seen", map[string]any{"peer": p.deviceName})
		return
	}
	b.pending[p.deviceID] = DeviceRecord{
		ID: p.deviceID, Name: p.deviceName, IP: "WebRTC 局域网", TS: now.Unix(),
	}
	p.approvalTimer = time.AfterFunc(approvalLifetime, func() { b.expireApproval(p) })
	code := strings.ToUpper(p.deviceID[:8])
	b.mu.Unlock()
	b.sendJSON(p.ctrl, map[string]any{"type": "auth", "state": "pending", "code": code})
	b.emitDevices()
}

func (b *Bridge) isTrusted(p *peerConn) bool {
	b.mu.Lock()
	defer b.mu.Unlock()
	_, ok := b.trusted[p.deviceID]
	return ok && b.peers[p.deviceID] == p
}

func (b *Bridge) handleControlMsg(p *peerConn, dc *webrtc.DataChannel, raw []byte) {
	var req map[string]any
	if json.Unmarshal(raw, &req) != nil {
		return
	}
	typ, _ := req["type"].(string)
	if typ == "ping" {
		b.sendJSON(dc, map[string]any{"type": "pong"})
		return
	}
	if !b.isTrusted(p) {
		return
	}

	b.emit("seen", map[string]any{"peer": p.deviceName})

	switch typ {
	case "clip_list":
		b.mu.Lock()
		items := append([]ClipItem{}, b.clips...)
		b.mu.Unlock()
		b.sendJSON(dc, map[string]any{"type": "clip_list", "items": items})

	case "clip_begin":
		b.beginUpload(p, dc, req)
	case "clip_end":
		b.endUpload(p, dc, req)
	case "clip_get_image":
		id, _ := req["id"].(float64)
		p.mu.Lock()
		if p.downloading {
			p.mu.Unlock()
			b.sendJSON(dc, map[string]any{"type": "image_error", "id": id})
			return
		}
		p.downloading = true
		p.mu.Unlock()
		go func() { b.sendImage(p, dc, int64(id)); p.mu.Lock(); p.downloading = false; p.mu.Unlock() }()
	case "clip_push":
		text, _ := req["text"].(string)
		b.pushClip(p, dc, "", "text", []byte(text))
	case "clip_push_image":
		raw, _ := req["data"].(string)
		data, err := base64.StdEncoding.DecodeString(raw)
		if err != nil {
			b.clipError(dc, "", "图片转换失败")
			return
		}
		b.pushClip(p, dc, "", "image", data)
	case "clip_pin":
		text, _ := req["text"].(string)
		original, _ := req["original"].(string)
		if validClipText(text) && validClipText(original) && strings.TrimSpace(text) != "" {
			b.emit("clip_pin", map[string]any{"text": text, "original": original})
		}

	case "clip_unpin":
		b.emit("clip_unpin", nil)

	case "clip_preview":
		reqID := randomHex(16)
		ch := make(chan map[string]any, 1)
		b.mu.Lock()
		b.replies[reqID] = ch
		b.mu.Unlock()
		b.emit("capture_clip", map[string]any{"request": reqID, "device": p.deviceID})
		go func() {
			defer func() {
				b.mu.Lock()
				delete(b.replies, reqID)
				b.mu.Unlock()
			}()
			select {
			case rep := <-ch:
				b.sendJSON(dc, map[string]any{
					"type":     "clip_preview",
					"snapshot": rep["snapshot"],
					"kind":     rep["kind"],
					"preview":  rep["preview"],
				})
			case <-time.After(3 * time.Second):
				b.sendJSON(dc, map[string]any{"type": "clip_preview", "snapshot": "", "kind": "", "preview": ""})
			}
		}()

	case "clip_release":
		if snap, ok := req["snapshot"].(string); ok && hex32Re.MatchString(snap) {
			b.emit("release_clip", map[string]any{"device": p.deviceID, "snapshot": snap})
		}

	case "set_translate":
		enabled, _ := req["enabled"].(bool)
		b.mu.Lock()
		b.translateEnabled = enabled
		b.mu.Unlock()
		b.emit("set_translate", map[string]any{"enabled": enabled})
		b.broadcastCtrl(map[string]any{"type": "translate_state", "enabled": enabled})

	case "remote_key":
		key, _ := req["key"].(string)
		if key != "undo" && key != "backspace" && key != "return" {
			return
		}
		reqID := randomHex(16)
		ch := make(chan map[string]any, 1)
		b.mu.Lock()
		b.replies[reqID] = ch
		b.mu.Unlock()
		b.emit("remote_key", map[string]any{
			"request":  reqID,
			"key":      key,
			"deadline": float64(time.Now().Add(4*time.Second).UnixNano()) / 1e9,
		})
		go func() {
			defer func() {
				b.mu.Lock()
				delete(b.replies, reqID)
				b.mu.Unlock()
			}()
			select {
			case rep := <-ch:
				ok, _ := rep["ok"].(bool)
				msg, _ := rep["message"].(string)
				b.sendJSON(dc, map[string]any{"type": "key_result", "key": key, "ok": ok, "message": msg})
			case <-time.After(4 * time.Second):
				b.sendJSON(dc, map[string]any{"type": "key_result", "key": key, "ok": false, "message": "按键请求超时"})
			}
		}()
	}
}

func (b *Bridge) attachDictation(p *peerConn, dc *webrtc.DataChannel) {
	dc.OnMessage(func(msg webrtc.DataChannelMessage) {
		if !b.isTrusted(p) {
			b.sendJSON(dc, map[string]any{"type": "finished", "outcome": "failed", "message": "请先在电脑端允许此设备"})
			return
		}
		if msg.IsString {
			text := string(msg.Data)
			if text == "hold" {
				b.mu.Lock()
				if !b.allowInput {
					b.mu.Unlock()
					b.sendJSON(dc, map[string]any{"type": "finished", "outcome": "failed", "message": "请先在电脑端允许语音输入"})
					return
				}
				if b.activeDictPeer != nil {
					b.mu.Unlock()
					b.sendJSON(dc, map[string]any{"type": "finished", "outcome": "failed", "message": "电脑正在处理其他录音，请稍后重试"})
					return
				}
				b.generation++
				gen := b.generation
				b.activeDictPeer = p
				b.activeDictGen = gen
				lbl := b.targetLabel
				tr := b.translateEnabled
				p.mu.Lock()
				if p.closed {
					b.activeDictPeer = nil
					b.activeDictGen = 0
					p.mu.Unlock()
					b.mu.Unlock()
					return
				}
				p.activeGen = gen
				p.holding = true
				p.pcm = nil
				b.mu.Unlock()
				b.emit("connected", map[string]any{"session": gen, "mode": "dictation"})
				p.mu.Unlock()
				b.sendJSON(dc, map[string]any{
					"type":                    "ready",
					"supportsReturn":          true,
					"supportsSnapshot":        true,
					"supportsClipboard":       true,
					"supportsClipboardReturn": true,
					"supportsTranslate":       true,
					"targetLabel":             lbl,
					"translateEnabled":        tr,
					"supportsBatch":           true,
					"supportsBatchLength":     true,
				})
				return
			}
			if text == "cancel" {
				b.finishDictSession(p, 0)
				return
			}
			// finish[_return][_clip][_translate][@snapshot]:<bytes>
			action, sizeStr, hasSep := strings.Cut(text, ":")
			action, snapshot, hasSnap := strings.Cut(action, "@")
			ok, pressReturn, attachClip, translate := parseFinish(action)
			if !ok || (hasSnap && (!attachClip || !hex32Re.MatchString(snapshot))) {
				b.finishDictSession(p, 0)
				b.sendJSON(dc, map[string]any{"type": "finished", "outcome": "failed", "message": "录音指令无效"})
				return
			}
			p.mu.Lock()
			if !p.holding || p.activeGen == 0 {
				p.mu.Unlock()
				return
			}
			gen := p.activeGen
			pcm := p.pcm
			p.holding = false
			p.pcm = nil
			p.mu.Unlock()

			if !hasSep || len(pcm) == 0 || sizeStr != strconv.Itoa(len(pcm)) {
				b.finishDictSession(p, 0)
				b.sendJSON(dc, map[string]any{"type": "finished", "outcome": "failed", "message": "录音接收不完整，未输入或回车"})
				return
			}
			b.emit("options", map[string]any{
				"session":         gen,
				"device":          p.deviceID,
				"snapshot":        snapshot,
				"pressReturn":     pressReturn,
				"attachClipboard": attachClip,
				"translate":       translate,
			})
			go func() {
				for start := 0; start < len(pcm); start += chunkSize {
					end := start + chunkSize
					if end > len(pcm) {
						end = len(pcm)
					}
					b.emitAudio(gen, pcm[start:end])
				}
				b.emit("finish", map[string]any{"session": gen})
			}()
			return
		}

		// Binary PCM chunk during hold.
		part := msg.Data
		if len(part) == 0 || len(part) > chunkSize || len(part)%2 != 0 {
			return
		}
		p.mu.Lock()
		if !p.holding || len(p.pcm)+len(part) > maxDictationBytes {
			p.mu.Unlock()
			return
		}
		p.pcm = append(p.pcm, part...)
		p.mu.Unlock()
	})
}

func (b *Bridge) finishDictSession(p *peerConn, expected int) {
	p.mu.Lock()
	gen := p.activeGen
	if expected != 0 && expected != gen {
		p.mu.Unlock()
		return
	}
	p.holding = false
	p.pcm = nil
	p.activeGen = 0
	p.mu.Unlock()
	if gen == 0 {
		return
	}
	b.mu.Lock()
	if b.activeDictPeer == p && b.activeDictGen == gen {
		b.activeDictPeer = nil
		b.activeDictGen = 0
	}
	b.mu.Unlock()
	b.emit("disconnected", map[string]any{"session": gen})
}

func (b *Bridge) recordClip(item ClipItem) ClipItem {
	var expired []string
	b.mu.Lock()
	filtered := make([]ClipItem, 0, len(b.clips)+1)
	filtered = append(filtered, item)
	for _, old := range b.clips {
		if old.ID != item.ID && len(filtered) < maxClipItems {
			filtered = append(filtered, old)
		} else if old.Path != "" && old.Path != item.Path && filepath.Dir(old.Path) == b.clipsDir {
			expired = append(expired, old.Path)
		}
	}
	b.clips = filtered
	b.mu.Unlock()
	for _, path := range expired {
		_ = os.Remove(path)
	}
	return item
}

func (b *Bridge) handleStdinLine(line []byte) {
	var msg map[string]any
	if json.Unmarshal(line, &msg) != nil {
		return
	}
	typ, _ := msg["type"].(string)
	switch typ {
	case "allowInput":
		enabled, _ := msg["enabled"].(bool)
		b.mu.Lock()
		b.allowInput = enabled
		active, gen := b.activeDictPeer, b.activeDictGen
		b.mu.Unlock()
		if !enabled && active != nil {
			b.finishDictSession(active, gen)
		}
		b.broadcastCtrl(map[string]any{"type": "allow_input", "enabled": enabled})

	case "target_label":
		lbl, _ := msg["label"].(string)
		b.mu.Lock()
		b.targetLabel = lbl
		b.mu.Unlock()
		b.broadcastCtrl(map[string]any{"type": "target_label", "label": lbl})

	case "translate_enabled":
		enabled, _ := msg["enabled"].(bool)
		b.mu.Lock()
		b.translateEnabled = enabled
		b.mu.Unlock()
		b.broadcastCtrl(map[string]any{"type": "translate_state", "enabled": enabled})

	case "clip":
		id := int64(0)
		if v, ok := msg["id"].(float64); ok {
			id = int64(v)
		}
		kind, _ := msg["kind"].(string)
		text, _ := msg["text"].(string)
		orig, _ := msg["original"].(string)
		if !validClipText(text) || !validClipText(orig) {
			return
		}
		tr, _ := msg["translated"].(bool)
		ts := int64(time.Now().Unix())
		if v, ok := msg["ts"].(float64); ok {
			ts = int64(v)
		}
		clip := ClipItem{Origin: "mac", ID: id, Kind: kind, Text: text, Original: orig, Translated: tr, TS: ts}
		if kind == "image" {
			clip.Path = b.macImagePath(id)
			if info, err := os.Stat(clip.Path); err == nil {
				clip.Bytes = int(info.Size())
			}
		}
		if clip.ID <= 0 {
			return
		}
		item := b.recordClip(clip)
		b.broadcastCtrl(map[string]any{"type": "clip_new", "item": item})

	case "clip_update":
		id := int64(0)
		if v, ok := msg["id"].(float64); ok {
			id = int64(v)
		}
		text, _ := msg["text"].(string)
		orig, _ := msg["original"].(string)
		if !validClipText(text) || !validClipText(orig) {
			return
		}
		tr, _ := msg["translated"].(bool)
		b.mu.Lock()
		for i := range b.clips {
			if b.clips[i].ID == id {
				b.clips[i].Text = text
				b.clips[i].Original = orig
				b.clips[i].Translated = tr
				updated := b.clips[i]
				b.mu.Unlock()
				b.broadcastCtrl(map[string]any{"type": "clip_update", "item": updated})
				return
			}
		}
		b.mu.Unlock()

	case "device":
		devID, _ := msg["id"].(string)
		action, _ := msg["action"].(string)
		if !hex64Re.MatchString(devID) {
			return
		}
		b.mu.Lock()
		notifyPeer := b.peers[devID]
		rec, waiting := b.pending[devID]
		_, known := b.trusted[devID]
		switch {
		case action == "allow" && waiting && notifyPeer != nil:
			b.trusted[devID] = rec
			b.saveTrustedLocked()
		case action == "deny" && waiting, action == "revoke" && known:
			delete(b.peers, devID)
			delete(b.trusted, devID)
			if b.deniedUntil == nil {
				b.deniedUntil = make(map[string]time.Time)
			}
			b.deniedUntil[devID] = time.Now().Add(rejectionCooldown)
			if known {
				b.saveTrustedLocked()
			}
		default:
			b.mu.Unlock()
			return
		}
		delete(b.pending, devID)
		if notifyPeer != nil && notifyPeer.approvalTimer != nil {
			notifyPeer.approvalTimer.Stop()
		}
		lbl := b.targetLabel
		tr := b.translateEnabled
		allow := b.allowInput
		items := append([]ClipItem{}, b.clips...)
		b.mu.Unlock()

		if notifyPeer != nil {
			if action == "allow" {
				b.sendJSON(notifyPeer.ctrl, map[string]any{
					"type":             "auth",
					"state":            "trusted",
					"macName":          b.macName,
					"clipV2":           true,
					"targetLabel":      lbl,
					"translateEnabled": tr,
					"allowInput":       allow,
				})
				b.sendJSON(notifyPeer.ctrl, map[string]any{"type": "clip_list", "items": items})
			} else {
				b.rejectPeer(notifyPeer, "denied")
			}
		}
		b.emitDevices()

	case "reply":
		reqID, _ := msg["request"].(string)
		b.mu.Lock()
		ch := b.replies[reqID]
		b.mu.Unlock()
		if ch != nil {
			select {
			case ch <- msg:
			default:
			}
		}

	case "input", "finished":
		sess := 0
		if v, ok := msg["session"].(float64); ok {
			sess = int(v)
		}
		b.mu.Lock()
		p := b.activeDictPeer
		gen := b.activeDictGen
		b.mu.Unlock()
		if p != nil && sess == gen {
			b.sendJSON(p.dict, msg)
			if typ == "finished" {
				b.finishDictSession(p, gen)
			}
		}
	}
}

// Called under b.mu only after a successful heartbeat. Answers appended while
// the request was in flight must remain queued for the next batch.
func (b *Bridge) acknowledgeAnswersLocked(count int) {
	// slices.Delete also clears the obsolete tail, releasing the SDP strings.
	b.answersQueue = slices.Delete(b.answersQueue, 0, count)
	if len(b.answersQueue) == 0 {
		b.answersQueue = nil
	}
}

func (b *Bridge) signalLoop(stop <-chan struct{}) {
	client := &http.Client{Timeout: 28 * time.Second}
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	go func() {
		select {
		case <-stop:
			cancel()
		case <-ctx.Done():
		}
	}()
	var gathering atomic.Int32
	longPoll := false
	handling := make(map[string]time.Time)
	backoff := 2200 * time.Millisecond
	fastUntil := time.Now().Add(30 * time.Second)
	for {
		select {
		case <-stop:
			b.sendOffline(client)
			return
		default:
		}
		b.mu.Lock()
		canWait := gathering.Load() == 0
		ans := b.answersQueue[:min(8, len(b.answersQueue))]
		b.mu.Unlock()

		wait := 0
		if longPoll && len(ans) == 0 && canWait {
			wait = 20000
		}
		bodyBytes, _ := json.Marshal(map[string]any{
			"waitMs":  wait,
			"macId":   b.macID,
			"name":    b.discoveryName(),
			"answers": ans,
		})
		req, err := http.NewRequest("POST", strings.TrimRight(b.signalURL, "/")+"/api/rtc/mac/heartbeat", bytes.NewReader(bodyBytes))
		if err != nil {
			time.Sleep(backoff)
			continue
		}
		req.Header.Set("Content-Type", "application/json")
		resp, err := client.Do(req.WithContext(ctx))
		var out struct {
			OK       bool           `json:"ok"`
			Offers   []pendingOffer `json:"offers"`
			Adaptive bool           `json:"adaptive"`
			LongPoll bool           `json:"longPoll"`
		}
		success := false
		if err == nil {
			success = resp.StatusCode == 200 && json.NewDecoder(resp.Body).Decode(&out) == nil && out.OK
			resp.Body.Close()
		}
		if !success {
			backoff = min(8*time.Second, max(time.Second, backoff*2))
		} else {
			b.mu.Lock()
			b.acknowledgeAnswersLocked(len(ans))
			more := len(b.answersQueue) > 0
			connected := len(b.peers) > 0
			b.mu.Unlock()
			if len(out.Offers) > 0 {
				fastUntil = time.Now().Add(30 * time.Second)
			}
			longPoll = out.LongPoll
			now := time.Now()
			for key, t := range handling {
				if now.Sub(t) > 40*time.Second {
					delete(handling, key)
				}
			}
			for _, off := range out.Offers {
				if _, ok := handling[off.ReqID]; ok {
					continue
				}
				handling[off.ReqID] = now
				gathering.Add(1)
				go func() { defer gathering.Add(-1); b.handleOffer(off) }()
			}
			backoff = 2200 * time.Millisecond
			if longPoll {
				backoff = 100 * time.Millisecond
				if gathering.Load() > 0 {
					backoff = 500 * time.Millisecond
				}
			} else if out.Adaptive && time.Now().After(fastUntil) {
				backoff = 15 * time.Second
				if connected {
					backoff = 20 * time.Second
				}
			}
			if more {
				continue
			}
		}
		select {
		case <-stop:
			b.sendOffline(client)
			return
		case <-b.wake:
		case <-time.After(backoff):
		}
	}
}

func (b *Bridge) sendOffline(client *http.Client) {
	body, _ := json.Marshal(map[string]any{"macId": b.macID})
	req, err := http.NewRequest("POST", strings.TrimRight(b.signalURL, "/")+"/api/rtc/mac/offline", bytes.NewReader(body))
	if err != nil {
		return
	}
	req.Header.Set("Content-Type", "application/json")
	if resp, err := client.Do(req); err == nil {
		_, _ = io.Copy(io.Discard, resp.Body)
		_ = resp.Body.Close()
	}
}

func main() {
	home, _ := os.UserHomeDir()
	defaultDir := filepath.Join(home, "Library/Application Support/SubPulse/Pairing")
	hostName, _ := os.Hostname()
	hostName = strings.TrimSuffix(hostName, ".local")
	if hostName == "" {
		hostName = "Mac"
	}

	pairingDir := flag.String("pairing-dir", defaultDir, "Pairing directory")
	signalURL := flag.String("signal-url", "https://subpulse.geekicool.com", "Signaling origin URL")
	macName := flag.String("name", hostName, "Display name for this Mac")
	allowInput := flag.Bool("allow-input", true, "Allow voice input")
	binaryPCM := flag.Bool("binary-pcm", os.Getenv("SUBPULSE_BINARY_PCM") == "1", "Use framed PCM on stdout")
	flag.Parse()

	_ = os.MkdirAll(*pairingDir, 0o700)
	b := &Bridge{
		wake:       make(chan struct{}, 1),
		binaryPCM:  *binaryPCM,
		pairingDir: *pairingDir,
		clipsDir:   filepath.Join(*pairingDir, "web-clips"),
		signalURL:  *signalURL,
		macName:    *macName,
		allowInput: *allowInput,
		trusted:    map[string]DeviceRecord{},
		pending:    map[string]DeviceRecord{},
		peers:      map[string]*peerConn{},
		allPeers:   map[*peerConn]struct{}{},
		replies:    map[string]chan map[string]any{},
	}
	if files, err := filepath.Glob(filepath.Join(b.clipsDir, "*.png")); err == nil {
		for _, path := range files {
			_ = os.Remove(path)
		}
	}
	b.loadOrCreateMacID()
	b.loadTrusted()
	b.emit("listening", map[string]any{"macId": b.macID, "discoveryName": b.discoveryName()})
	b.emitDevices()

	stop := make(chan struct{})
	sig := make(chan os.Signal, 1)
	signal.Notify(sig, syscall.SIGINT, syscall.SIGTERM)
	done := make(chan struct{})
	go func() {
		defer close(done)
		b.signalLoop(stop)
	}()
	eof := make(chan struct{})
	go func() {
		defer close(eof)
		scanner := bufio.NewScanner(os.Stdin)
		scanner.Buffer(make([]byte, 64*1024), 16*1024*1024)
		for scanner.Scan() {
			b.handleStdinLine(scanner.Bytes())
		}
	}()
	select {
	case <-sig:
	case <-eof:
	}
	close(stop)
	select {
	case <-done:
	case <-time.After(800 * time.Millisecond):
	}
}
