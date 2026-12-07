package core

import (
	"encoding/json"
	"errors"
	"sync"
	"sync/atomic"
	"testing"
	"time"
)

func awaitLegacy(t *testing.T, done <-chan struct{}) {
	t.Helper()
	select {
	case <-done:
	case <-time.After(3 * time.Second):
		t.Fatal("completion timed out")
	}
}

func TestLegacyDispatchExplicitImmutableMode(t *testing.T) {
	allow := func(MethodCall) error { return nil }
	dispatch := func(_ *MethodCall, r MethodResponse) { r.success(true) }
	for _, mode := range []LegacyWireMode{"", "typed", "auto"} {
		if _, err := newLegacyDispatchEndpoint(LegacyWireCodec{Mode: mode}, allow, dispatch); err == nil {
			t.Fatal("non-explicit mode accepted")
		}
	}
	if _, err := newLegacyDispatchEndpoint(LegacyWireCodec{Mode: LegacyActionV1}, nil, dispatch); err == nil {
		t.Fatal("missing authorization accepted")
	}
	codec := LegacyWireCodec{Mode: LegacyActionV1, RequireID: true}
	e, err := newLegacyDispatchEndpoint(codec, allow, dispatch)
	if err != nil {
		t.Fatal(err)
	}
	codec.Mode, codec.RequireID, codec.AllowUpdateDNS = "auto", false, true
	if e.codec.Mode != LegacyActionV1 || !e.codec.RequireID || e.codec.AllowUpdateDNS {
		t.Fatal("configuration was not copied")
	}
}

func TestLegacyDispatchNoEffectsBeforeValidationAndAuthorization(t *testing.T) {
	var auth, effects atomic.Int32
	e, _ := newLegacyDispatchEndpoint(LegacyWireCodec{Mode: LegacyActionV1}, func(call MethodCall) error {
		auth.Add(1)
		return errors.New("private /home/root")
	}, func(_ *MethodCall, r MethodResponse) { effects.Add(1); r.success(true) })
	for _, payload := range []string{
		`{"method":"getIsInit","arguments":null}`,
		`{"method":"crash","data":null}`,
		`{"method":"deleteFile","data":"/tmp/file"}`,
		`{"method":"initClash","data":"{"}`,
		`{"method":"getIsInit","data":null}`,
	} {
		done := make(chan struct{})
		var frame []byte
		r := e.Invoke([]byte(payload), func(data []byte) error { frame = append([]byte(nil), data...); return nil }, func() { close(done) })
		awaitLegacy(t, done)
		r.Cancel() // parse rejection and authorization rejection already completed
		if !json.Valid(frame) {
			t.Fatalf("invalid envelope %s", frame)
		}
		var response LegacyWireResponse
		if err := json.Unmarshal(frame, &response); err != nil {
			t.Fatal(err)
		}
		if response.Data == "private /home/root" {
			t.Fatal("authorization details leaked")
		}
	}
	if effects.Load() != 0 || auth.Load() != 1 {
		t.Fatalf("effects=%d auth=%d", effects.Load(), auth.Load())
	}
}

type countedLegacyMarshal struct {
	calls      *atomic.Int32
	panicValue bool
}

func (v countedLegacyMarshal) MarshalJSON() ([]byte, error) {
	v.calls.Add(1)
	if v.panicValue {
		panic("private serializer panic")
	}
	return nil, errors.New("private marshal error")
}

func TestLegacyDispatchMarshalFailureAndSinkFailureNeverReplay(t *testing.T) {
	for _, panics := range []bool{false, true} {
		// Go 1.21 module semantics reuse range variables. Late completions can
		// still read this closure after release, so capture this case's value.
		panics := panics
		var effects, marshals, sinks, releases atomic.Int32
		done := make(chan struct{})
		e, _ := newLegacyDispatchEndpoint(LegacyWireCodec{Mode: LegacyActionV1}, func(MethodCall) error { return nil },
			func(_ *MethodCall, r MethodResponse) {
				effects.Add(1)
				r.success(countedLegacyMarshal{&marshals, panics})
				r.success(countedLegacyMarshal{&marshals, panics})
				r.failure("core_error", "late", nil)
			})
		var frame []byte
		e.Invoke([]byte(`{"id":"original","method":"getProxies","data":null}`), func(data []byte) error {
			sinks.Add(1)
			frame = append([]byte(nil), data...)
			return errors.New("disconnected")
		}, func() { releases.Add(1); close(done) })
		awaitLegacy(t, done)
		if effects.Load() != 1 || marshals.Load() != 1 || sinks.Load() != 1 || releases.Load() != 1 {
			t.Fatalf("effects/marshal/sink/release %d/%d/%d/%d", effects.Load(), marshals.Load(), sinks.Load(), releases.Load())
		}
		var response LegacyWireResponse
		if err := json.Unmarshal(frame, &response); err != nil {
			t.Fatal(err)
		}
		if response.ID != "original" || response.Method != "getProxies" || response.Code != -1 || response.Data != "internal core error" {
			t.Fatalf("unexpected fallback %s", frame)
		}
	}
}

func TestLegacyDispatchCancelLateResultAndWorkerPanic(t *testing.T) {
	for _, panics := range []bool{false, true} {
		started, resume, workerDone := make(chan struct{}), make(chan struct{}), make(chan struct{})
		var marshals, sinks, releases atomic.Int32
		done := make(chan struct{})
		e, _ := newLegacyDispatchEndpoint(LegacyWireCodec{Mode: LegacyActionV1}, func(MethodCall) error { return nil },
			func(_ *MethodCall, r MethodResponse) {
				defer close(workerDone)
				close(started)
				<-resume
				if panics {
					panic("private worker panic")
				}
				r.success(countedLegacyMarshal{&marshals, false})
			})
		r := e.Invoke([]byte(`{"method":"getProxies","data":null}`), func(data []byte) error {
			sinks.Add(1)
			if !json.Valid(data) {
				t.Error("sink received incomplete JSON")
			}
			return nil
		}, func() { releases.Add(1); close(done) })
		awaitLegacy(t, started)
		r.Cancel()
		awaitLegacy(t, done)
		close(resume)
		awaitLegacy(t, workerDone)
		// Complete again through the same gate, after the handler has returned.
		r.response.success(countedLegacyMarshal{&marshals, false})
		if sinks.Load() != 1 || releases.Load() != 1 || marshals.Load() != 0 {
			t.Fatalf("late access sink/release/marshal %d/%d/%d", sinks.Load(), releases.Load(), marshals.Load())
		}
	}
}

func TestLegacyDispatchWorkerPanicCompletes(t *testing.T) {
	done := make(chan struct{})
	e, _ := newLegacyDispatchEndpoint(LegacyWireCodec{Mode: LegacyActionV1}, func(MethodCall) error { return nil },
		func(_ *MethodCall, r MethodResponse) { panic("private worker failure") })
	var frame []byte
	e.Invoke([]byte(`{"method":"getIsInit","data":null}`), func(data []byte) error { frame = append([]byte(nil), data...); return nil }, func() { close(done) })
	awaitLegacy(t, done)
	var response LegacyWireResponse
	if err := json.Unmarshal(frame, &response); err != nil {
		t.Fatal(err)
	}
	if response.Code != -1 || response.Data != "internal core error" {
		t.Fatalf("panic response %s", frame)
	}
}

func TestCompletionRaceAndReentrantSink(t *testing.T) {
	var sends, releases, encodes atomic.Int32
	var c *responseCompletion
	c = &responseCompletion{sink: func(data []byte) error {
		sends.Add(1)
		c.finish(func() []byte { t.Error("reentrant serializer called"); return nil })
		panic("sink failed")
	}, release: func() { releases.Add(1) }}
	var wg sync.WaitGroup
	for i := 0; i < 64; i++ {
		wg.Add(1)
		go func() { defer wg.Done(); c.finish(func() []byte { encodes.Add(1); return []byte(`{}`) }) }()
	}
	wg.Wait()
	if sends.Load() != 1 || releases.Load() != 1 || encodes.Load() != 1 {
		t.Fatalf("send/release/encode %d/%d/%d", sends.Load(), releases.Load(), encodes.Load())
	}
}

func TestLegacyDispatchAuthorizationCannotRewriteCall(t *testing.T) {
	done := make(chan struct{})
	e, _ := newLegacyDispatchEndpoint(LegacyWireCodec{Mode: LegacyActionV1}, func(c MethodCall) error {
		for i := range c.Arguments {
			c.Arguments[i] = 'x'
		}
		return nil
	}, func(c *MethodCall, r MethodResponse) {
		if string(c.Arguments) != `"original"` {
			t.Error("authorization mutated dispatch arguments")
		}
		c.ID, c.Method = "mutated", CoreMethod("getMemory")
		r.success(true)
	})
	var frame []byte
	e.Invoke([]byte(`{"id":"id","method":"closeConnection","data":"original"}`), func(data []byte) error { frame = data; return nil }, func() { close(done) })
	awaitLegacy(t, done)
	var response LegacyWireResponse
	if err := json.Unmarshal(frame, &response); err != nil {
		t.Fatal(err)
	}
	if response.ID != "id" || response.Method != "closeConnection" {
		t.Fatalf("correlation rewritten: %s", frame)
	}
}
