package main

import (
	"bytes"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"image/png"
	"os"
	"path/filepath"
	"time"
	"unicode/utf8"

	"github.com/pion/webrtc/v4"
)

// One ordered control channel per peer. Audio runs on its own channel.
const clipChunk = 24 * 1024
const maxClipText = 16_000 // Unicode code points
const maxTextBytes = maxClipText * utf8.UTFMax

func validClipText(s string) bool {
	return len(s) <= maxTextBytes && utf8.ValidString(s) && utf8.RuneCountInString(s) <= maxClipText
}

func (b *Bridge) validPNG(data []byte) bool {
	// Validate the complete stream before reporting success. Serialize only the
	// memory-intensive decode, never file I/O, Mac receipts or audio processing.
	b.pngMu.Lock()
	defer b.pngMu.Unlock()
	_, err := png.Decode(bytes.NewReader(data))
	return err == nil
}

type upload struct {
	request  string
	kind     string
	size     int
	data     []byte
	deadline time.Time
	timer    *time.Timer
}

func (b *Bridge) clipError(dc *webrtc.DataChannel, request, reason string) {
	b.sendJSON(dc, map[string]any{"type": "clip_push_error", "request": request, "message": reason})
}

func (b *Bridge) beginUpload(p *peerConn, dc *webrtc.DataChannel, req map[string]any) {
	token, _ := req["request"].(string)
	kind, _ := req["kind"].(string)
	n, _ := req["bytes"].(float64)
	if !hex32Re.MatchString(token) || n < 1 || n > maxImageBytes || (kind != "image" && kind != "text") || (kind == "text" && n > maxTextBytes) {
		b.clipError(dc, token, "传输大小无效")
		return
	}
	p.mu.Lock()
	if p.upload != nil {
		p.upload.timer.Stop()
	}
	p.upload = &upload{request: token, kind: kind, size: int(n), deadline: time.Now().Add(time.Minute)}
	current := p.upload
	current.timer = time.AfterFunc(time.Minute, func() {
		p.mu.Lock()
		if p.upload == current {
			p.upload = nil
		}
		p.mu.Unlock()
	})
	p.mu.Unlock()
}

func (b *Bridge) receivePart(p *peerConn, dc *webrtc.DataChannel, part []byte) {
	p.mu.Lock()
	u := p.upload
	if u == nil {
		p.mu.Unlock()
		return
	}
	if len(part) == 0 || len(part) > clipChunk || len(u.data)+len(part) > u.size || time.Now().After(u.deadline) {
		p.upload = nil
		u.timer.Stop()
		u.data = nil
		p.mu.Unlock()
		b.clipError(dc, u.request, "传输中断")
		return
	}
	u.data = append(u.data, part...)
	p.mu.Unlock()
}
func (b *Bridge) endUpload(p *peerConn, dc *webrtc.DataChannel, req map[string]any) {
	token, _ := req["request"].(string)
	p.mu.Lock()
	u := p.upload
	if u != nil {
		u.timer.Stop()
	}
	p.upload = nil
	p.mu.Unlock()
	if u == nil || u.request != token || len(u.data) != u.size || time.Now().After(u.deadline) {
		b.clipError(dc, token, "传输不完整")
		return
	}
	data := u.data
	u.data = nil
	b.pushClip(p, dc, token, u.kind, data)
}

// An acknowledgement comes from the Mac after paste, copy or translation fallback.
func (b *Bridge) pushClip(p *peerConn, dc *webrtc.DataChannel, token, kind string, data []byte) {
	if len(data) == 0 {
		b.clipError(dc, token, "内容为空或过长")
		return
	}
	item := ClipItem{Origin: "web", Kind: kind, TS: time.Now().Unix()}
	if kind == "image" {
		cfg, err := png.DecodeConfig(bytes.NewReader(data))
		if err != nil || len(data) > maxImageBytes || int64(cfg.Width)*int64(cfg.Height) > 24000000 {
			b.clipError(dc, token, "图片太大或 PNG 无效")
			return
		}
		if !b.validPNG(data) {
			b.clipError(dc, token, "图片不完整")
			return
		}
		// Approval may have been revoked while waiting for another decode.
		if !b.isTrusted(p) {
			return
		}
		item.Bytes = len(data)
		item.Path = filepath.Join(b.clipsDir, "web-"+randomHex(16)+".png")
		if os.MkdirAll(b.clipsDir, 0700) != nil || os.WriteFile(item.Path, data, 0600) != nil {
			b.clipError(dc, token, "无法保存图片")
			return
		}
	} else {
		item.Text = string(data)
		if !validClipText(item.Text) {
			b.clipError(dc, token, "文字超过 16000 字，请分段发送")
			return
		}
	}
	reqID := randomHex(16)
	ch := make(chan map[string]any, 1)
	b.mu.Lock()
	b.lastWebClipID = max(b.lastWebClipID+1, time.Now().UnixMilli())
	item.ID = b.lastWebClipID + (1 << 50) // Keep web IDs distinct from Mac epoch milliseconds and exactly representable in JS.
	b.replies[reqID] = ch
	b.mu.Unlock()
	b.emit("clip_push", map[string]any{"request": reqID, "kind": kind, "text": item.Text, "path": item.Path, "bytes": item.Bytes, "id": item.ID})
	go func() {
		defer func() { b.mu.Lock(); delete(b.replies, reqID); b.mu.Unlock() }()
		var rep map[string]any
		select {
		case rep = <-ch:
		case <-time.After(25 * time.Second):
		}
		if rep["ok"] != true {
			if item.Path != "" {
				_ = os.Remove(item.Path)
			}
			msg, _ := rep["message"].(string)
			if msg == "" {
				msg = "未收到电脑确认，请先检查是否已输入"
			}
			b.clipError(dc, token, msg)
			return
		}
		if text, ok := rep["translatedText"].(string); ok && text != "" && text != item.Text && validClipText(text) {
			item.Original, item.Text, item.Translated = item.Text, text, true
		}
		b.recordClip(item)
		b.sendJSON(dc, map[string]any{"type": "clip_push_ok", "request": token, "message": rep["message"], "id": item.ID})
		b.broadcastCtrl(map[string]any{"type": "clip_new", "item": item})
	}()
}

func (b *Bridge) sendImage(p *peerConn, dc *webrtc.DataChannel, id int64) {
	b.mu.Lock()
	var path string
	for _, c := range b.clips {
		if c.ID == id && c.Kind == "image" {
			path = c.Path
			break
		}
	}
	b.mu.Unlock()
	fail := func() { b.sendJSON(dc, map[string]any{"type": "image_error", "id": id}) }
	if path == "" || filepath.Dir(path) != b.clipsDir {
		fail()
		return
	}
	f, err := os.Open(path)
	if err != nil {
		fail()
		return
	}
	defer f.Close()
	info, err := f.Stat()
	if err != nil || info.Size() <= 0 || info.Size() > maxImageBytes {
		fail()
		return
	}
	deadline := time.Now().Add(time.Minute)
	buf := make([]byte, clipChunk)
	for offset := 0; offset < int(info.Size()); {
		for dc.BufferedAmount() > 256*1024 {
			if time.Now().After(deadline) || dc.ReadyState() != webrtc.DataChannelStateOpen {
				fail()
				return
			}
			time.Sleep(20 * time.Millisecond)
		}
		if !b.isTrusted(p) {
			return
		}
		n, err := f.Read(buf)
		if err != nil || n == 0 {
			fail()
			return
		}
		raw, _ := json.Marshal(map[string]any{"type": "image_part", "id": id, "offset": offset, "bytes": info.Size(), "data": base64.StdEncoding.EncodeToString(buf[:n])})
		if dc.SendText(string(raw)) != nil {
			fail()
			return
		}
		offset += n
	}
}

func (b *Bridge) macImagePath(id int64) string {
	return filepath.Join(b.clipsDir, fmt.Sprintf("%d.png", id))
}
