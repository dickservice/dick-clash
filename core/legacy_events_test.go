package main

import (
	"encoding/json"
	"errors"
	"reflect"
	"sync"
	"sync/atomic"
	"testing"
	"time"
)

func eventWait(t *testing.T, ch <-chan struct{}) {
	t.Helper()
	select {
	case <-ch:
	case <-time.After(3 * time.Second):
		t.Fatal("event operation timed out")
	}
}
func eventInstall(t *testing.T, s *EventListenerSlot, deliver func([]byte) error, release func(), size int) *EventListener {
	t.Helper()
	l, err := s.Install(EventListenerOptions{Mode: LegacyActionV1, QueueSize: size, MaxFrameBytes: 4096, Deliver: deliver, Release: release})
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(l.Close)
	return l
}
func eventData(t *testing.T, b []byte) any {
	t.Helper()
	var r struct {
		ID     string `json:"id"`
		Method string `json:"method"`
		Data   struct {
			Type string `json:"type"`
			Data any    `json:"data"`
		} `json:"data"`
		Code int `json:"code"`
	}
	if err := json.Unmarshal(b, &r); err != nil {
		t.Fatal(err)
	}
	if r.ID != "" || r.Method != "message" || r.Code != 0 {
		t.Fatalf("wrong envelope %s", b)
	}
	return r.Data.Data
}

func TestLegacyEventsIndividualWireAndImmutablePayload(t *testing.T) {
	var s EventListenerSlot
	entered, resume := make(chan struct{}), make(chan struct{})
	var mu sync.Mutex
	var frames [][]byte
	drained := make(chan struct{})
	l := eventInstall(t, &s, func(b []byte) error {
		mu.Lock()
		frames = append(frames, b)
		n := len(frames)
		mu.Unlock()
		if n == 1 {
			close(entered)
			<-resume
		}
		if n == 4 {
			close(drained)
		}
		return nil
	}, nil, 8)
	if l.Mode() != LegacyActionV1 || l.Generation() != 1 {
		t.Fatal("wrong immutable binding")
	}
	s.Publish(Message{Type: LoadedMessage, Data: "first"})
	eventWait(t, entered)
	payload := map[string]any{"name": "雪", "value": float64(-1)}
	for _, typ := range []MessageType{LogMessage, DelayMessage, RequestMessage} {
		if got := s.Publish(Message{Type: typ, Data: payload}); got != EventAccepted {
			t.Fatal(got)
		}
	}
	payload["name"] = "changed"
	close(resume)
	eventWait(t, drained)
	l.Close()
	eventWait(t, l.Done())
	mu.Lock()
	defer mu.Unlock()
	if got := eventData(t, frames[0]); got != "first" {
		t.Fatal(got)
	}
	for _, b := range frames[1:] {
		if got := eventData(t, b).(map[string]any)["name"]; got != "雪" {
			t.Fatal("queued data mutated", got)
		}
		var outer map[string]json.RawMessage
		json.Unmarshal(b, &outer)
		if len(outer) != 4 || outer["arguments"] != nil {
			t.Fatalf("not legacy frame: %s", b)
		}
	}
}

func TestLegacyEventsReplacementOverflowAndStaleUnregister(t *testing.T) {
	var s EventListenerSlot
	entered, resume, released := make(chan struct{}), make(chan struct{}), make(chan struct{})
	var calls atomic.Int32
	old := eventInstall(t, &s, func([]byte) error { calls.Add(1); close(entered); <-resume; return nil }, func() { close(released) }, 1)
	if old.Publish(Message{Type: LoadedMessage, Data: "inflight"}) != EventAccepted {
		t.Fatal("not accepted")
	}
	eventWait(t, entered)
	if old.Publish(Message{Type: LoadedMessage, Data: "pending"}) != EventAccepted {
		t.Fatal("pending not accepted")
	}
	if old.Publish(Message{Type: LoadedMessage, Data: "overflow"}) != EventOverflow {
		t.Fatal("missing overflow")
	}
	received := make(chan []byte, 1)
	next := eventInstall(t, &s, func(b []byte) error { received <- b; return nil }, nil, 2)
	if next.Generation() != 2 || s.Unregister(old) {
		t.Fatal("stale unregister replaced current")
	}
	if old.Publish(Message{Type: LoadedMessage, Data: "late"}) != EventInactive {
		t.Fatal("late old event accepted")
	}
	select {
	case <-released:
		t.Fatal("released reference while callback active")
	default:
	}
	s.Publish(Message{Type: LoadedMessage, Data: "new"})
	select {
	case b := <-received:
		if eventData(t, b) != "new" {
			t.Fatal("generation leak")
		}
	case <-time.After(3 * time.Second):
		t.Fatal("new callback missing")
	}
	close(resume)
	eventWait(t, released)
	if calls.Load() != 1 {
		t.Fatal("retired pending event delivered")
	}
	if !s.Unregister(next) || s.Publish(Message{Type: LoadedMessage}) != EventInactive {
		t.Fatal("unregister failed")
	}
}

func TestLegacyEventsOverflowRetainsFIFO(t *testing.T) {
	var s EventListenerSlot
	entered, resume, done := make(chan struct{}), make(chan struct{}), make(chan struct{})
	var mu sync.Mutex
	var got []any
	eventInstall(t, &s, func(b []byte) error {
		data := eventData(t, b)
		mu.Lock()
		got = append(got, data)
		n := len(got)
		mu.Unlock()
		if n == 1 {
			close(entered)
			<-resume
		}
		if n == 3 {
			close(done)
		}
		return nil
	}, nil, 2)
	s.Publish(Message{Type: LoadedMessage, Data: 0})
	eventWait(t, entered)
	for i := 1; i <= 2; i++ {
		if s.Publish(Message{Type: LoadedMessage, Data: i}) != EventAccepted {
			t.Fatal("enqueue failed")
		}
	}
	if s.Publish(Message{Type: LoadedMessage, Data: 3}) != EventOverflow {
		t.Fatal("not overflow")
	}
	close(resume)
	eventWait(t, done)
	mu.Lock()
	defer mu.Unlock()
	if !reflect.DeepEqual(got, []any{float64(0), float64(1), float64(2)}) {
		t.Fatal(got)
	}
}

func TestLegacyEventsReentrantCallbackAndRelease(t *testing.T) {
	var s EventListenerSlot
	trigger := make(chan struct{})
	finished := make(chan struct{})
	released := make(chan struct{})
	var old *EventListener
	old = eventInstall(t, &s, func([]byte) error {
		<-trigger
		if !s.Unregister(old) {
			t.Error("reentrant unregister failed")
		}
		next := eventInstall(t, &s, func([]byte) error { return nil }, nil, 1)
		if s.Publish(Message{Type: LoadedMessage, Data: "nested"}) != EventAccepted {
			t.Error("nested publish failed")
		}
		s.Unregister(next)
		close(finished)
		return nil
	}, func() {
		// Release must also execute outside every listener/slot lock.
		if s.Publish(Message{Type: LoadedMessage}) != EventInactive {
			t.Error("release saw active slot")
		}
		close(released)
	}, 1)
	old.Publish(Message{Type: LoadedMessage})
	close(trigger)
	eventWait(t, finished)
	eventWait(t, released)
}

func TestLegacyEventsDisconnectAndPanic(t *testing.T) {
	for _, panicCallback := range []bool{false, true} {
		t.Run(map[bool]string{false: "disconnect", true: "panic"}[panicCallback], func(t *testing.T) {
			var s EventListenerSlot
			entered, resume, released := make(chan struct{}), make(chan struct{}), make(chan struct{})
			var calls, releaseCalls atomic.Int32
			l := eventInstall(t, &s, func([]byte) error {
				calls.Add(1)
				close(entered)
				<-resume
				if panicCallback {
					panic("broken callback")
				}
				return errors.New("disconnect")
			}, func() { releaseCalls.Add(1); close(released) }, 2)
			l.Publish(Message{Type: LoadedMessage})
			eventWait(t, entered)
			l.Publish(Message{Type: LoadedMessage, Data: "pending"})
			close(resume)
			eventWait(t, released)
			if s.Publish(Message{Type: LoadedMessage}) != EventInactive {
				t.Fatal("disconnected binding active")
			}
			l.Close()
			s.Unregister(l)
			if calls.Load() != 1 || releaseCalls.Load() != 1 {
				t.Fatal("replayed callback/release")
			}
		})
	}
}

type eventPanicJSON struct{}

func (eventPanicJSON) MarshalJSON() ([]byte, error) { panic("bad marshaler") }
func TestLegacyEventsEncodingAndExplicitModes(t *testing.T) {
	var s EventListenerSlot
	for _, mode := range []LegacyWireMode{"", "auto", "unknown"} {
		if _, err := s.Install(EventListenerOptions{Mode: mode}); err == nil {
			t.Fatal("implicit mode accepted")
		}
	}
	l := eventInstall(t, &s, func([]byte) error { return nil }, nil, 1)
	for _, tc := range []struct {
		m    Message
		want EventPublishResult
	}{
		{Message{Type: GeoUpdateMessage, Data: "geo"}, EventUnsupported},
		{Message{Type: MessageType("crash")}, EventUnsupported},
		{Message{Type: LogMessage, Data: make(chan int)}, EventEncodingFailed},
		{Message{Type: LogMessage, Data: eventPanicJSON{}}, EventEncodingFailed},
		{Message{Type: LoadedMessage, Data: string(make([]byte, 5000))}, EventTooLarge},
	} {
		if got := l.Publish(tc.m); got != tc.want {
			t.Fatalf("%s: %v want %v", tc.m.Type, got, tc.want)
		}
	}
	// Invalid replacement preserves the previous listener/generation.
	if _, err := s.Install(EventListenerOptions{Mode: LegacyActionV1}); err == nil {
		t.Fatal("invalid bounds accepted")
	}
	if s.current != l || l.Generation() != 1 {
		t.Fatal("invalid install changed generation")
	}
}

func TestLegacyEventsTypedBranchAndIndependentListeners(t *testing.T) {
	var typed, legacy EventListenerSlot
	var got []Message
	tl, err := typed.Install(EventListenerOptions{Mode: TypedEventV1, TypedEnqueue: func(m Message) { got = append(got, m) }})
	if err != nil {
		t.Fatal(err)
	}
	defer tl.Close()
	done := make(chan struct{})
	ll := eventInstall(t, &legacy, func(b []byte) error { eventData(t, b); close(done); return nil }, nil, 1)
	for _, typ := range []MessageType{LogMessage, DelayMessage, RequestMessage, LoadedMessage, GeoUpdateMessage} {
		if typed.Publish(Message{Type: typ, Data: "typed"}) != EventAccepted {
			t.Fatal("typed route rejected")
		}
	}
	if len(got) != 5 || got[4].Type != GeoUpdateMessage || tl.Mode() != TypedEventV1 || ll.Mode() != LegacyActionV1 {
		t.Fatal("mode contamination")
	}
	legacy.Publish(Message{Type: LoadedMessage, Data: "legacy"})
	eventWait(t, done)
	if len(got) != 5 {
		t.Fatal("legacy entered typed enqueue")
	}
}

func TestLegacyEventsConcurrentProducersAndRetirement(t *testing.T) {
	var s EventListenerSlot
	var active atomic.Int32
	var overlap atomic.Bool
	deliver := func([]byte) error {
		if active.Add(1) != 1 {
			overlap.Store(true)
		}
		active.Add(-1)
		return nil
	}
	l := eventInstall(t, &s, deliver, nil, 64)
	var wg sync.WaitGroup
	for i := 0; i < 8; i++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			for n := 0; n < 100; n++ {
				l.Publish(Message{Type: LoadedMessage, Data: n})
			}
		}()
	}
	wg.Wait()
	s.Unregister(l)
	eventWait(t, l.Done())
	if overlap.Load() {
		t.Fatal("legacy callbacks were concurrent")
	}
}

func TestLegacyEventsTypedReentrantRetirement(t *testing.T) {
	var s EventListenerSlot
	var l *EventListener
	var released atomic.Int32
	var err error
	l, err = s.Install(EventListenerOptions{Mode: TypedEventV1, TypedEnqueue: func(Message) {
		if !s.Unregister(l) {
			t.Error("typed reentrant unregister failed")
		}
		if released.Load() != 0 {
			t.Error("typed callback released before return")
		}
	}, Release: func() { released.Add(1) }})
	if err != nil {
		t.Fatal(err)
	}
	if l.Publish(Message{Type: GeoUpdateMessage}) != EventAccepted {
		t.Fatal("typed enqueue failed")
	}
	eventWait(t, l.Done())
	if released.Load() != 1 {
		t.Fatal("typed release missing")
	}
}

func TestLegacyEventsConcurrentReplacement(t *testing.T) {
	var s EventListenerSlot
	var wg sync.WaitGroup
	var releases atomic.Int32
	deliver := func([]byte) error { return nil }
	for i := 0; i < 4; i++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			for n := 0; n < 200; n++ {
				s.Publish(Message{Type: LoadedMessage, Data: n})
			}
		}()
	}
	var listeners []*EventListener
	for i := 0; i < 30; i++ {
		l := eventInstall(t, &s, deliver, func() { releases.Add(1) }, 4)
		listeners = append(listeners, l)
		if i > 0 && s.Unregister(listeners[i-1]) {
			t.Fatal("stale concurrent unregister")
		}
	}
	wg.Wait()
	s.Unregister(listeners[len(listeners)-1])
	for _, l := range listeners {
		eventWait(t, l.Done())
	}
	// Done precedes Release, so explicitly join release observations too.
	deadline := time.After(3 * time.Second)
	for releases.Load() != 30 {
		select {
		case <-deadline:
			t.Fatal("missing releases")
		default:
			time.Sleep(time.Millisecond)
		}
	}
}

func TestLegacyEventsExplicitPreBatchHook(t *testing.T) {
	var s EventListenerSlot
	entered, resume := make(chan struct{}), make(chan struct{})
	l := eventInstall(t, &s, func([]byte) error { close(entered); <-resume; return nil }, nil, 1)
	if sendMessageToListener(l, Message{Type: LoadedMessage, Data: "legacy"}) != EventAccepted {
		t.Fatal("hook rejected")
	}
	eventWait(t, entered)
	if sendMessageToListener(l, Message{Type: LoadedMessage, Data: "pending"}) != EventAccepted {
		t.Fatal("hook pending rejected")
	}
	if sendMessageToListener(l, Message{Type: LoadedMessage, Data: "overflow"}) != EventOverflow {
		t.Fatal("hook fell back on overflow")
	}
	if sendMessageToListener(l, Message{Type: GeoUpdateMessage}) != EventUnsupported {
		t.Fatal("hook fell back on unsupported")
	}
	l.Close()
	if sendMessageToListener(l, Message{Type: LoadedMessage}) != EventInactive {
		t.Fatal("hook fell back after retirement")
	}
	close(resume)
	eventWait(t, l.Done())
}
