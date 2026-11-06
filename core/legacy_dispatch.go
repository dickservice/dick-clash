package main

import (
	"encoding/json"
	"errors"
	"sync/atomic"
)

// responseCompletion owns one invocation, not a listener or global connection.
// Winning reserves completion before running a serializer; delivery sees only
// complete bytes. All outcomes (including cancellation) share this gate. A
// transport error never retries serialization, delivery, or the handler.
// sink/release must belong to the captured endpoint generation. Neither may
// redirect to a replacement connection/listener. release runs even if sink panics.
type responseCompletion struct {
	done    atomic.Bool
	sink    func([]byte) error
	release func()
}

func (c *responseCompletion) finish(encode func() []byte) bool {
	if !c.done.CompareAndSwap(false, true) {
		return false
	}
	defer func() {
		if c.release != nil {
			c.release()
		}
	}()
	// Never let a sink panic provoke a second completion via worker recovery.
	defer func() { _ = recover() }()
	data := encode()
	if c.sink != nil {
		_ = c.sink(data)
	}
	return true
}

func marshalTypedResponse(response MethodResponse) (data []byte) {
	defer func() {
		if recover() != nil {
			data = typedMarshalFailure(response.ID)
		}
	}()
	data, err := response.JSON()
	if err != nil {
		return typedMarshalFailure(response.ID)
	}
	return data
}

func typedMarshalFailure(id string) []byte {
	// Only strings and fixed fields: the failed custom value is never retried.
	data, _ := json.Marshal(MethodResponse{ID: id, Error: &MethodError{
		Code: "internal_error", Message: "internal core error",
	}})
	return data
}

// legacyDispatchEndpoint is a reusable integration seam, NOT an installed
// transport. Only a separately authorized binding can construct one. Configuration
// is copied at construction and private thereafter; requests never select mode.
// authorize must enforce home-root/path/capability policy before ANY dispatch.
// Existing desktop/JNI bindings cannot supply that policy yet, so remain typed.
type legacyDispatchEndpoint struct {
	codec     LegacyWireCodec
	authorize func(MethodCall) error
	dispatch  methodHandler
}

func newLegacyDispatchEndpoint(codec LegacyWireCodec, authorize func(MethodCall) error, dispatch methodHandler) (*legacyDispatchEndpoint, error) {
	if codec.Mode != LegacyActionV1 || authorize == nil || dispatch == nil {
		return nil, errors.New("explicit legacy mode, authorization and dispatcher required")
	}
	return &legacyDispatchEndpoint{codec: codec, authorize: authorize, dispatch: dispatch}, nil
}

type legacyDispatchRequest struct {
	response MethodResponse
}

// Cancel completes the callback once. It does not roll back effects already
// started; late handler results cannot serialize or touch a released callback.
func (r *legacyDispatchRequest) Cancel() {
	r.response.failure("cancelled", "request cancelled", nil)
}

// Invoke captures its sink and callback release before parsing. No inference,
// downgrade, handler replay, or default authorization is available. An owner may
// use Cancel for a timeout/disconnect; this seam creates no timers itself.
func (e *legacyDispatchEndpoint) Invoke(payload []byte, sink func([]byte) error, release func()) *legacyDispatchRequest {
	completion := &responseCompletion{sink: sink, release: release}
	invocation, immediate := e.codec.Decode(payload)
	response := MethodResponse{ID: invocation.id, completion: completion, sent: &completion.done,
		encode: func(result any, methodError *MethodError) []byte {
			data, _ := invocation.Marshal(result, methodError)
			return data // codec guarantees a serialized safe fallback on failure
		},
	}
	request := &legacyDispatchRequest{response: response}
	if immediate != nil {
		completion.finish(func() []byte {
			data, _ := json.Marshal(immediate) // fixed safe scalar response
			return data
		})
		return request
	}
	call := invocation.Call()
	safeGo(response, func() {
		// Authorization sees a separate arguments copy and cannot rewrite the
		// dispatchable call (or correlation) while checking it.
		if err := e.authorize(invocation.Call()); err != nil {
			response.failure("unauthorized", "legacy request not authorized", nil)
			return
		}
		if completion.done.Load() {
			return
		}
		e.dispatch(&call, response)
	})
	return request
}
