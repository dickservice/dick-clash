package core

// This is a transport-independent listener seam, not a production listener.
// Bind one slot to one authorized endpoint. Route producer events through Publish
// BEFORE typed batching; typed bindings supply their existing enqueue function.
import (
	"encoding/json"
	"errors"
	"sync"
)

const TypedEventV1 LegacyWireMode = "typed-method-v1"

type EventPublishResult uint8

const (
	EventAccepted EventPublishResult = iota
	EventInactive
	EventOverflow // drop incoming; never evict an accepted event
	EventUnsupported
	EventEncodingFailed
	EventTooLarge
	EventTransportFailed
)

// EventListenerOptions are copied at installation. Callbacks must belong to the
// captured connection/native reference, never look up a mutable current listener.
// Deliver owns its bytes and must return an error on disconnect. Release runs
// exactly once after retirement and all claimed callbacks finish. It may reenter.
// Callbacks must eventually return; retirement does not cancel an in-flight call.
// TypedEnqueue preserves the existing typed batch policy; the eventual typed
// transport must independently enforce the captured generation.
type EventListenerOptions struct {
	Mode          LegacyWireMode
	QueueSize     int // legacy pending frames, 1..4096 (plus one in-flight)
	MaxFrameBytes int // legacy serialized bytes, 1..legacyWireMaxBytes
	Deliver       func([]byte) error
	TypedEnqueue  func(Message)
	Release       func()
}

// EventListenerSlot is independent of all other slots and of action wire modes.
// Its zero value is usable. Generation is monotonic within this slot only.
type EventListenerSlot struct {
	mu         sync.Mutex
	generation uint64
	current    *EventListener
}

// EventListener has immutable mode, generation, callbacks and resource bounds.
// Its queue and lifecycle state are protected by mu. Never copy a listener.
type EventListener struct {
	mode               LegacyWireMode
	generation         uint64
	deliver            func([]byte) error
	typedEnqueue       func(Message)
	release            func()
	capacity, maxBytes int
	mu                 sync.Mutex
	queue              [][]byte
	closed             bool
	inFlight           int
	released           bool
	wake               chan struct{}
	done               chan struct{}
}

func (s *EventListenerSlot) Install(o EventListenerOptions) (*EventListener, error) {
	switch o.Mode {
	case LegacyActionV1:
		if o.Deliver == nil || o.TypedEnqueue != nil || o.QueueSize < 1 || o.QueueSize > 4096 || o.MaxFrameBytes < 1 || o.MaxFrameBytes > legacyWireMaxBytes {
			return nil, errors.New("invalid legacy event binding")
		}
	case TypedEventV1:
		if o.TypedEnqueue == nil || o.Deliver != nil {
			return nil, errors.New("invalid typed event binding")
		}
	default:
		return nil, errors.New("event mode must be explicit")
	}
	l := &EventListener{mode: o.Mode, deliver: o.Deliver, typedEnqueue: o.TypedEnqueue, release: o.Release,
		capacity: o.QueueSize, maxBytes: o.MaxFrameBytes, wake: make(chan struct{}, 1), done: make(chan struct{})}
	s.mu.Lock()
	if s.generation == ^uint64(0) {
		s.mu.Unlock()
		return nil, errors.New("event generation exhausted")
	}
	s.generation++
	l.generation = s.generation
	old := s.current
	// Retire under the slot lock so a concurrent Publish cannot capture the new
	// listener while the old one is still accepting. Retirement never calls out.
	var release func()
	if old != nil {
		release = old.retire()
	}
	s.current = l
	s.mu.Unlock()
	if l.mode == LegacyActionV1 {
		go l.run()
	}
	if release != nil {
		release()
	}
	return l, nil
}

func (l *EventListener) Mode() LegacyWireMode { return l.mode }
func (l *EventListener) Generation() uint64   { return l.generation }

// Done closes after retirement and all claimed calls finish, before Release.
// Do not wait for Done from inside the listener's own callback.
func (l *EventListener) Done() <-chan struct{} { return l.done }

// Unregister uses handle identity, not a generation supplied by an untrusted
// peer. Stale unregister/disconnect cannot retire a replacement.
func (s *EventListenerSlot) Unregister(l *EventListener) bool {
	s.mu.Lock()
	if l == nil || s.current != l {
		s.mu.Unlock()
		return false
	}
	release := l.retire()
	s.current = nil
	s.mu.Unlock()
	if release != nil {
		release()
	}
	return true
}

func (s *EventListenerSlot) Publish(m Message) EventPublishResult {
	s.mu.Lock()
	l := s.current
	s.mu.Unlock()
	if l == nil {
		return EventInactive
	}
	return l.Publish(m)
}

// Publish on a captured handle cannot reroute to a replacement. Legacy payloads
// are fully encoded before queue acceptance; later producer mutation is safe
// only AFTER this call returns (concurrent mutation during marshal is not safe).
// FIFO means serialized acceptance order, not concurrent producer start order.
func (l *EventListener) Publish(m Message) EventPublishResult {
	l.mu.Lock()
	if l.closed {
		l.mu.Unlock()
		return EventInactive
	}
	if l.mode == TypedEventV1 {
		l.inFlight++
		l.mu.Unlock()
		err := callTypedEvent(l.typedEnqueue, m)
		if err != nil {
			l.Close()
		}
		l.finish()
		if err != nil {
			return EventTransportFailed
		}
		return EventAccepted
	}
	l.mu.Unlock()
	b, result := encodeLegacyEvent(m, l.maxBytes)
	if result != EventAccepted {
		return result
	}
	l.mu.Lock()
	defer l.mu.Unlock()
	if l.closed {
		return EventInactive
	}
	if len(l.queue) >= l.capacity {
		return EventOverflow
	}
	l.queue = append(l.queue, b)
	select {
	case l.wake <- struct{}{}:
	default:
	}
	return EventAccepted
}

func encodeLegacyEvent(m Message, maxBytes int) (b []byte, result EventPublishResult) {
	result = EventEncodingFailed
	defer func() {
		if recover() != nil {
			b = nil
			result = EventEncodingFailed
		}
	}()
	switch m.Type {
	case LogMessage, DelayMessage, RequestMessage, LoadedMessage:
	default:
		return nil, EventUnsupported // notably geoUpdate: no proven legacy enum
	}
	b, err := json.Marshal(LegacyWireResponse{ID: "", Method: "message", Data: m, Code: 0})
	if err != nil {
		return nil, EventEncodingFailed
	}
	if len(b) > maxBytes {
		return nil, EventTooLarge
	}
	return b, EventAccepted
}

func callTypedEvent(f func(Message), m Message) (err error) {
	defer func() {
		if recover() != nil {
			err = errors.New("event callback panic")
		}
	}()
	f(m)
	return nil
}
func callLegacyEvent(f func([]byte) error, b []byte) (err error) {
	defer func() {
		if recover() != nil {
			err = errors.New("event callback panic")
		}
	}()
	return f(b)
}

// Close is nonblocking and reentrant, discards pending frames and rejects new
// events. A delivery claimed before Close may finish on its OLD callback only.
// Native references must be freed in Release, never immediately in Close.
func (l *EventListener) Close() {
	if release := l.retire(); release != nil {
		release()
	}
}
func (l *EventListener) retire() func() {
	l.mu.Lock()
	defer l.mu.Unlock()
	l.closed = true
	l.queue = nil
	select {
	case l.wake <- struct{}{}:
	default:
	}
	return l.releaseLocked()
}
func (l *EventListener) releaseLocked() func() {
	if !l.closed || l.inFlight != 0 || l.released {
		return nil
	}
	l.released = true
	close(l.done)
	return l.release
}
func (l *EventListener) finish() {
	l.mu.Lock()
	l.inFlight--
	release := l.releaseLocked()
	l.mu.Unlock()
	if release != nil {
		release()
	}
}
func (l *EventListener) run() {
	for {
		l.mu.Lock()
		if l.closed {
			l.mu.Unlock()
			return
		}
		if len(l.queue) == 0 {
			l.mu.Unlock()
			<-l.wake
			continue
		}
		b := l.queue[0]
		l.queue[0] = nil
		l.queue = l.queue[1:]
		l.inFlight++
		l.mu.Unlock()
		if callLegacyEvent(l.deliver, b) != nil {
			l.Close()
		}
		l.finish()
	}
}
