package main

import (
	"os"
	"testing"
)

func TestPartialUploadNeverCommits(t *testing.T) {
	b := &Bridge{}
	p := &peerConn{}
	r := map[string]any{"request": randomHex(16), "bytes": float64(12), "kind": "image"}
	for _, length := range []int{0, 8, 13, clipChunk + 1} {
		b.beginUpload(p, nil, r)
		b.receivePart(p, nil, make([]byte, length))
		b.endUpload(p, nil, r)
		if p.upload != nil || len(b.clips) != 0 || len(b.replies) != 0 {
			t.Fatal("incomplete transfer committed")
		}
	}
}

func TestBoundedImageHistory(t *testing.T) {
	b := &Bridge{clipsDir: t.TempDir()}
	for i := int64(1); i <= 100; i++ {
		path := b.macImagePath(i)
		if err := os.WriteFile(path, []byte("fixture"), 0600); err != nil {
			t.Fatal(err)
		}
		b.recordClip(ClipItem{Kind: "image", ID: i, Path: path})
	}
	files, err := os.ReadDir(b.clipsDir)
	if err != nil || len(files) != maxClipItems || len(b.clips) != maxClipItems {
		t.Fatal("stale files", len(files), err)
	}
	if _, err := os.Stat(b.macImagePath(1)); !os.IsNotExist(err) {
		t.Fatal("old image retained")
	}
}
