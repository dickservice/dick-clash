//go:build !cgo

package core

import (
	"encoding/json"
	"sync/atomic"
	"testing"
)

func TestIntegrationTypedMarshalFallbackCompletesOnce(t *testing.T) {
	for _, panics := range []bool{false, true} {
		var marshals atomic.Int32
		frames := captureFrames(t, func() {
			r := newMethodResponse("typed", nil)
			r.success(countedLegacyMarshal{&marshals, panics})
			r.success("late")
			r.failure("late", "late", nil)
			if !r.sent.Load() {
				t.Error("completion compatibility view not set")
			}
		})
		if len(frames) != 1 || marshals.Load() != 1 {
			t.Fatalf("frames=%d marshals=%d", len(frames), marshals.Load())
		}
		var response MethodResponse
		if err := json.Unmarshal(frames[0], &response); err != nil {
			t.Fatal(err)
		}
		if response.ID != "typed" || response.Error == nil || response.Error.Code != "internal_error" || response.Error.Message != "internal core error" {
			t.Fatalf("unexpected typed fallback %s", frames[0])
		}
		var fields map[string]json.RawMessage
		if err := json.Unmarshal(frames[0], &fields); err != nil {
			t.Fatal(err)
		}
		if _, legacy := fields["data"]; legacy {
			t.Fatal("typed default switched to legacy")
		}
	}
}

func TestIntegrationIPCResponseCannotReachReplacementConnection(t *testing.T) {
	old, replacement := &fakeConn{}, &fakeConn{}
	previous := swapConn(old)
	defer swapConn(previous)
	r := newIPCResponse("old-generation", old)
	swapConn(replacement)
	r.success(true)
	r.failure("late", "late", nil)
	old.mu.Lock()
	oldBytes := old.written.Len()
	old.mu.Unlock()
	replacement.mu.Lock()
	replacementBytes := replacement.written.Len()
	replacement.mu.Unlock()
	if oldBytes != 0 || replacementBytes != 0 {
		t.Fatalf("retired result wrote old=%d replacement=%d", oldBytes, replacementBytes)
	}
}
