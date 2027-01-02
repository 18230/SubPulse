package main

import (
	"encoding/json"
	"github.com/pion/webrtc/v4"
	"net/http"
	"net/http/httptest"
	"testing"
	"time"
)

func TestFinishFlags(t *testing.T) {
	ok, ret, clip, tr := parseFinish("finish_clip_translate_return")
	if !ok || !ret || !clip || !tr {
		t.Fatal("lost action")
	}
	for _, cmd := range []string{"finish_return_return", "finish_", "finish_unknown", "stop"} {
		if valid, _, _, _ := parseFinish(cmd); valid {
			t.Fatal(cmd)
		}
	}
}

func TestStaleFinish(t *testing.T) {
	p := &peerConn{activeGen: 12, holding: true, pcm: []byte{0, 1}}
	b := &Bridge{activeDictPeer: p, activeDictGen: 12}
	b.finishDictSession(p, 11)
	b.handleStdinLine([]byte(`{"type":"finished","session":11}`))
	if !p.holding || len(p.pcm) != 2 || b.activeDictGen != 12 {
		t.Fatal("stale reply cancelled recording")
	}
	b.finishDictSession(p, 12)
	if p.holding || p.pcm != nil || b.activeDictPeer != nil {
		t.Fatal("recording leaked")
	}
}

func TestAcknowledgedAnswersReleaseSDP(t *testing.T) {
	b := &Bridge{answersQueue: make([]answerItem, 2, 4)}
	b.answersQueue[0] = answerItem{"one", "first SDP"}
	b.answersQueue[1] = answerItem{"two", "second SDP"}
	sent := len(b.answersQueue)
	later := answerItem{"three", "in-flight arrival"}
	b.answersQueue = append(b.answersQueue, later)
	storage := b.answersQueue
	b.acknowledgeAnswersLocked(sent)
	if len(b.answersQueue) != 1 || b.answersQueue[0] != later {
		t.Fatal("dropped later answer")
	}
	if storage[1] != (answerItem{}) || storage[2] != (answerItem{}) {
		t.Fatal("obsolete SDP retained")
	}
	b.acknowledgeAnswersLocked(1)
	if b.answersQueue != nil || storage[0] != (answerItem{}) {
		t.Fatal("drained queue retained storage")
	}
}

func TestHeartbeatAcknowledgment(t *testing.T) {
	calls := make(chan []answerItem, 5)
	responses := []string{"busy", "{", `{"ok":false}`, `{"ok":true}`, `{"ok":true}`}
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != "/api/rtc/mac/heartbeat" {
			return
		}
		var body struct{ Answers []answerItem }
		if err := json.NewDecoder(r.Body).Decode(&body); err != nil {
			t.Error(err)
		}
		calls <- body.Answers
		if responses[0] == "busy" {
			w.WriteHeader(503)
		}
		_, _ = w.Write([]byte(responses[0]))
		responses = responses[1:]
	}))
	defer srv.Close()
	stop := make(chan struct{})
	done := make(chan struct{})
	b := &Bridge{signalURL: srv.URL, wake: make(chan struct{}, 1), answersQueue: make([]answerItem, 9)}
	b.answersQueue[0].ReqID = "first"
	b.answersQueue[8].ReqID = "last"
	go func() { defer close(done); b.signalLoop(stop) }()
	defer func() { close(stop); <-done }()
	for i := 0; i < 5; i++ {
		select {
		case batch := <-calls:
			if i < 4 && (len(batch) != 8 || batch[0].ReqID != "first") {
				t.Fatalf("attempt %d lost batch", i)
			}
			if i == 4 && (len(batch) != 1 || batch[0].ReqID != "last") {
				t.Fatal("overflow lost")
			}
			if i < 3 {
				b.wake <- struct{}{}
			}
		case <-time.After(2 * time.Second):
			t.Fatal("signal timeout")
		}
	}
}

// Exercise the real ordered data channel without public signaling or STUN.
func TestDictationChannel(t *testing.T) {
	var se webrtc.SettingEngine
	se.SetIncludeLoopbackCandidate(true)
	se.SetInterfaceFilter(func(name string) bool { return name == "lo0" || name == "lo" })
	api := webrtc.NewAPI(webrtc.WithSettingEngine(se))
	newPC := func() *webrtc.PeerConnection {
		pc, err := api.NewPeerConnection(webrtc.Configuration{})
		if err != nil {
			t.Fatal(err)
		}
		t.Cleanup(func() { _ = pc.Close() })
		return pc
	}
	client, server := newPC(), newPC()
	b := &Bridge{allowInput: true, trusted: map[string]DeviceRecord{"test": {}}}
	p := &peerConn{deviceID: "test", pc: server}
	b.peers = map[string]*peerConn{"test": p}
	server.OnDataChannel(func(dc *webrtc.DataChannel) {
		p.dict = dc
		b.attachDictation(p, dc)
	})
	dc, err := client.CreateDataChannel(dictationLabel, nil)
	if err != nil {
		t.Fatal(err)
	}
	opened := make(chan struct{})
	dc.OnOpen(func() { close(opened) })
	replies := make(chan string, 8)
	dc.OnMessage(func(msg webrtc.DataChannelMessage) {
		var payload struct{ Type, Outcome string }
		_ = json.Unmarshal(msg.Data, &payload)
		replies <- payload.Type + payload.Outcome
	})
	exchange := func(from, to *webrtc.PeerConnection, desc webrtc.SessionDescription, err error) {
		if err != nil {
			t.Fatal(err)
		}
		gather := webrtc.GatheringCompletePromise(from)
		if err := from.SetLocalDescription(desc); err != nil {
			t.Fatal(err)
		}
		select {
		case <-gather:
		case <-time.After(3 * time.Second):
			t.Fatal("ICE timeout")
		}
		if err := to.SetRemoteDescription(*from.LocalDescription()); err != nil {
			t.Fatal(err)
		}
	}
	offer, err := client.CreateOffer(nil)
	exchange(client, server, offer, err)
	answer, err := server.CreateAnswer(nil)
	exchange(server, client, answer, err)
	select {
	case <-opened:
	case <-time.After(5 * time.Second):
		t.Fatal("open timeout")
	}
	expect := func(value string) {
		select {
		case got := <-replies:
			if got != value {
				t.Fatalf("expected %s, got %s", value, got)
			}
		case <-time.After(3 * time.Second):
			t.Fatal("no response", value)
		}
	}
	send := func(cmd string) {
		if err := dc.SendText(cmd); err != nil {
			t.Fatal(err)
		}
	}
	send("hold")
	expect("ready")
	if err := dc.Send([]byte{10, 0, 0, 1}); err != nil {
		t.Fatal(err)
	}
	send("finish_return:6")
	expect("finishedfailed")
	send("hold")
	expect("ready")
	b.handleStdinLine([]byte(`{"type":"allowInput","enabled":false}`))
	send("hold")
	expect("finishedfailed")
	b.mu.Lock()
	defer b.mu.Unlock()
	if b.activeDictPeer != nil {
		t.Fatal("disabled input kept the microphone reserved")
	}
}
