package core

// Standalone codec only: nothing in this file dispatches a method or installs a
// transport/listener. Mode is supplied by an authorized endpoint, never sniffed.
import (
	"bytes"
	"encoding"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"reflect"
	"strconv"
	"strings"
	"unicode/utf8"
)

type LegacyWireMode string

const (
	LegacyActionV1     LegacyWireMode = "legacy-action-v1"
	legacyWireMaxBytes                = 64 << 20
	legacyWireMaxDepth                = 64
	// Boundary safety limit, not a claim about historical timeout semantics.
	legacyWireMaxDelayMS = 120000
)

type LegacyWireCodec struct {
	Mode           LegacyWireMode
	RequireID      bool // desktop correlation; callback-local bindings may omit/null id
	AllowUpdateDNS bool // explicit Android capability, not inferred from the JSON
}

type LegacyWireResponse struct {
	ID     string `json:"id"`
	Method string `json:"method"`
	Data   any    `json:"data"`
	Code   int    `json:"code"`
}

// LegacyWireInvocation is immutable correlation state for one invocation.
// A nonnil rejection always means Call must NOT be dispatched.
type LegacyWireInvocation struct {
	id     string
	method string
	call   MethodCall
}

func (v LegacyWireInvocation) Call() MethodCall {
	c := v.call
	c.Arguments = append(json.RawMessage(nil), c.Arguments...)
	return c
}
func (v LegacyWireInvocation) reply(data any, code int) *LegacyWireResponse {
	return &LegacyWireResponse{ID: v.id, Method: v.method, Data: data, Code: code}
}

// Decode rejects contradictory envelopes and ambiguous input before effects.
// Historical malformed init/delay syntax has a no-dispatch success sentinel;
// duplicates, wrong field types and null objects do NOT receive that exception.
func (c LegacyWireCodec) Decode(payload []byte) (LegacyWireInvocation, *LegacyWireResponse) {
	v := LegacyWireInvocation{}
	invalid := func() (LegacyWireInvocation, *LegacyWireResponse) { return v, v.reply("invalid legacy request", -1) }
	if c.Mode != LegacyActionV1 {
		return invalid()
	}
	if err := legacyStrictJSON(payload); err != nil {
		return invalid()
	}
	var outer map[string]json.RawMessage
	if json.Unmarshal(payload, &outer) != nil || outer == nil || payload[0] == '[' {
		return invalid()
	}
	for k := range outer {
		if k != "id" && k != "method" && k != "data" {
			return invalid()
		}
	}
	if b, ok := outer["id"]; ok && string(b) != "null" {
		if json.Unmarshal(b, &v.id) != nil {
			return invalid()
		}
	}
	if json.Unmarshal(outer["method"], &v.method) != nil || v.method == "" {
		return invalid()
	}
	if c.RequireID && v.id == "" {
		return invalid()
	}
	fail := func(msg string) (LegacyWireInvocation, *LegacyWireResponse) { return v, v.reply(msg, -1) }
	switch v.method {
	case "crash", "deleteFile", "message", "clearEffect":
		return fail("method disabled: " + v.method)
	case "getCountryCode":
		return fail("unknown method: " + v.method)
	case "updateDns":
		if !c.AllowUpdateDNS {
			return fail("unknown method: " + v.method)
		}
	}
	kind, known := legacyInputKinds[v.method]
	if !known {
		return fail("unknown method: " + v.method)
	}
	data, exists := outer["data"]
	bad := func() (LegacyWireInvocation, *LegacyWireResponse) { return fail("invalid data for " + v.method) }
	if !exists {
		return bad()
	}
	args := data
	switch kind {
	case "none":
		if string(data) != "null" {
			return bad()
		}
	case "string":
		var s string
		if string(data) == "null" || json.Unmarshal(data, &s) != nil {
			return bad()
		}
	case "bool":
		var b bool
		if string(data) == "null" || json.Unmarshal(data, &b) != nil {
			return bad()
		}
	case "object":
		var s string
		if string(data) == "null" || json.Unmarshal(data, &s) != nil {
			return bad()
		}
		args = []byte(s)
		if err := legacyStrictJSON(args); err != nil {
			// Only malformed JSON syntax receives the old sentinel. All valid but
			// ambiguous JSON (duplicate keys, excessive nesting etc.) is rejected.
			if json.Valid(args) == false && utf8.Valid(args) && len(args) <= legacyWireMaxBytes {
				if v.method == "initClash" {
					return v, v.reply(false, 0)
				}
				if v.method == "asyncTestDelay" {
					return v, v.reply("", 0)
				}
			}
			return bad()
		}
		var obj map[string]json.RawMessage
		if json.Unmarshal(args, &obj) != nil || obj == nil {
			return bad()
		}
		if err := legacyValidateParams(v.method, obj, args); err != nil {
			return bad()
		}
	}
	v.call = MethodCall{ID: v.id, Method: CoreMethod(v.method), Arguments: append(json.RawMessage(nil), args...)}
	return v, nil
}

var legacyInputKinds = map[string]string{
	"initClash": "object", "getIsInit": "none", "forceGc": "none", "shutdown": "none",
	"validateConfig": "string", "updateConfig": "object", "setupConfig": "object", "getConfig": "string",
	"getProxies": "none", "changeProxy": "object", "getTraffic": "bool", "getTotalTraffic": "bool",
	"resetTraffic": "none", "asyncTestDelay": "object", "getConnections": "none", "closeConnections": "none",
	"resetConnections": "none", "closeConnection": "string", "getExternalProviders": "none", "getExternalProvider": "string",
	"updateExternalProvider": "string", "sideLoadExternalProvider": "object", "updateGeoData": "object",
	"startLog": "none", "stopLog": "none", "startListener": "none", "stopListener": "none", "getMemory": "none", "updateDns": "string",
}

func legacyValidateParams(method string, obj map[string]json.RawMessage, args []byte) error {
	var target any
	var required []string
	switch method {
	case "initClash":
		target = &InitParams{}
	case "setupConfig":
		target = &legacySetupParams{}
	case "updateConfig":
		target = &UpdateParams{}
		for _, key := range []string{"authentication", "geo-auto-update", "geo-update-interval"} {
			if _, ok := obj[key]; ok {
				return errors.New("typed-only field")
			}
		}
	case "changeProxy":
		target = &ChangeProxyParams{}
		required = []string{"group-name", "proxy-name"}
	case "asyncTestDelay":
		target = &TestDelayParams{}
		required = []string{"proxy-name", "test-url", "timeout"}
	case "sideLoadExternalProvider":
		target = &legacySideLoadParams{}
		required = []string{"providerName", "data"}
	case "updateGeoData":
		return nil // Existing Geo owner validates semantics. No reinvention here.
	default:
		return errors.New("unsupported schema")
	}
	for _, key := range required {
		if b, ok := obj[key]; !ok || string(b) == "null" {
			return errors.New("missing field")
		}
	}
	if err := legacyValidateSchema(args, reflect.TypeOf(target).Elem(), false); err != nil {
		return err
	}
	dec := json.NewDecoder(bytes.NewReader(args))
	dec.DisallowUnknownFields()
	if err := dec.Decode(target); err != nil {
		return err
	}
	if p, ok := target.(*TestDelayParams); ok && (p.Timeout < 0 || p.Timeout > legacyWireMaxDelayMS) {
		return errors.New("unsafe timeout")
	}
	return nil
}

// Validate exact declared keys before encoding/json can apply case-insensitive
// struct matching. These parameter structs have explicitly tagged, nonembedded
// fields; tag options are not part of the wire name. Maps retain arbitrary keys.
// Custom JSON/text scalar types (notably netip.Prefix) are leaves whose nonnull
// values are validated by the subsequent typed decoder, not reflected objects.
var legacyJSONUnmarshaler = reflect.TypeOf((*json.Unmarshaler)(nil)).Elem()
var legacyTextUnmarshaler = reflect.TypeOf((*encoding.TextUnmarshaler)(nil)).Elem()

func legacyValidateSchema(b json.RawMessage, t reflect.Type, nullable bool) error {
	if bytes.Equal(bytes.TrimSpace(b), []byte("null")) {
		if nullable && t.Kind() == reflect.Pointer {
			return nil // Intentionally nullable pointer update: no update.
		}
		return errors.New("null value")
	}
	for t.Kind() == reflect.Pointer {
		t = t.Elem()
	}
	if reflect.PointerTo(t).Implements(legacyJSONUnmarshaler) || reflect.PointerTo(t).Implements(legacyTextUnmarshaler) {
		return nil
	}
	switch t.Kind() {
	case reflect.Struct:
		var obj map[string]json.RawMessage
		if json.Unmarshal(b, &obj) != nil || obj == nil {
			return errors.New("invalid object")
		}
		fields := make(map[string]reflect.Type, t.NumField())
		for i := 0; i < t.NumField(); i++ {
			f := t.Field(i)
			if f.PkgPath != "" {
				continue
			} // Unexported field.
			name := strings.Split(f.Tag.Get("json"), ",")[0]
			if name == "-" {
				continue
			}
			// Fail closed if a future parameter schema introduces embedding:
			// encoding/json field promotion needs a separately reviewed schema.
			if f.Anonymous {
				return errors.New("unsupported embedded schema")
			}
			if name == "" {
				name = f.Name
			}
			if _, exists := fields[name]; exists {
				return errors.New("ambiguous schema")
			}
			fields[name] = f.Type
		}
		for name, value := range obj {
			ft, ok := fields[name]
			if !ok {
				return errors.New("unknown field")
			}
			if err := legacyValidateSchema(value, ft, true); err != nil {
				return err
			}
		}
	case reflect.Map:
		var values map[string]json.RawMessage
		if json.Unmarshal(b, &values) != nil || values == nil {
			return errors.New("invalid map")
		}
		for _, value := range values {
			if err := legacyValidateSchema(value, t.Elem(), false); err != nil {
				return err
			}
		}
	case reflect.Slice, reflect.Array:
		var values []json.RawMessage
		if json.Unmarshal(b, &values) != nil {
			return errors.New("invalid array")
		}
		for _, value := range values {
			if err := legacyValidateSchema(value, t.Elem(), false); err != nil {
				return err
			}
		}
	}
	return nil
}

// Response transforms only; never calls MethodResponse.success/send/claim.
// Marshal completes serialization before a future transport attempts delivery.
func (v LegacyWireInvocation) Marshal(result any, methodError *MethodError) (encoded []byte, marshalErr error) {
	defer func() {
		if recover() != nil {
			encoded, marshalErr = legacyMarshalFailure(v)
		}
	}()
	r := v.reply(result, 0)
	if methodError != nil {
		r = v.reply("core method failed", -1)
		if v.method == "getConfig" {
			r.Data = "config unavailable"
		}
		if methodError.Code == "internal_error" {
			r.Data = "internal core error"
		}
		if (v.method == "updateExternalProvider" || v.method == "sideLoadExternalProvider") &&
			(methodError.Code == "provider_not_found" || methodError.Code == "provider_updating" || methodError.Code == "provider_update_error" || methodError.Code == "request_error" || methodError.Code == "request_bad_response") {
			r.Code = 0
			r.Data = "external provider operation failed"
			if methodError.Code == "provider_not_found" {
				r.Data = "external provider is not exist"
			}
			if methodError.Code == "provider_updating" {
				r.Data = "external provider is updating"
			}
		}
	} else {
		switch v.method {
		case "getMemory":
			n, ok := result.(uint64)
			if !ok {
				return legacyMarshalFailure(v)
			}
			r.Data = strconv.FormatUint(n, 10)
		case "getTraffic", "getTotalTraffic":
			// Canonical historical map order is down/up, not Traffic struct order.
			traffic, ok := result.(Traffic)
			if !ok {
				if p, yes := result.(*Traffic); yes && p != nil {
					traffic = *p
					ok = true
				}
			}
			if !ok {
				return legacyMarshalFailure(v)
			}
			b, err := json.Marshal(map[string]int64{"down": traffic.Down, "up": traffic.Up})
			if err != nil {
				return legacyMarshalFailure(v)
			}
			r.Data = string(b)
		case "asyncTestDelay", "getConnections", "getExternalProviders", "getExternalProvider":
			if legacyIsNil(result) && v.method == "getExternalProvider" {
				r.Data = ""
				break
			}
			if legacyIsNil(result) && v.method == "getExternalProviders" {
				r.Data = "[]"
				break
			}
			// Do not double stringify an already encoded value.
			if _, ok := result.(string); ok {
				return legacyMarshalFailure(v)
			}
			b, err := json.Marshal(result)
			if err != nil || legacyStrictJSON(b) != nil {
				return legacyMarshalFailure(v)
			}
			want := byte('{')
			if v.method == "getExternalProviders" {
				want = '['
			}
			if len(b) == 0 || bytes.TrimSpace(b)[0] != want {
				return legacyMarshalFailure(v)
			}
			r.Data = string(b)
		}
	}
	b, err := json.Marshal(r)
	if err != nil {
		return legacyMarshalFailure(v)
	}
	return b, nil
}
func legacyIsNil(v any) bool {
	if v == nil {
		return true
	}
	rv := reflect.ValueOf(v)
	switch rv.Kind() {
	case reflect.Pointer, reflect.Map, reflect.Slice, reflect.Interface:
		return rv.IsNil()
	}
	return false
}
func legacyMarshalFailure(v LegacyWireInvocation) ([]byte, error) {
	return json.Marshal(v.reply("internal core error", -1))
}

// Validate one complete UTF-8 JSON value, rejecting duplicate keys at every
// depth, even escaped spellings of the same key. Decoder numbers stay lexical.
func legacyStrictJSON(b []byte) error {
	if len(b) == 0 || len(b) > legacyWireMaxBytes || !utf8.Valid(b) {
		return errors.New("invalid JSON size/encoding")
	}
	d := json.NewDecoder(bytes.NewReader(b))
	d.UseNumber()
	var value func(int) error
	value = func(depth int) error {
		if depth > legacyWireMaxDepth {
			return errors.New("excessive nesting")
		}
		token, err := d.Token()
		if err != nil {
			return err
		}
		delim, ok := token.(json.Delim)
		if !ok {
			return nil
		}
		switch delim {
		case '{':
			seen := map[string]bool{}
			for d.More() {
				k, err := d.Token()
				if err != nil {
					return err
				}
				s, ok := k.(string)
				if !ok || seen[s] {
					return errors.New("duplicate/invalid key")
				}
				seen[s] = true
				if err := value(depth + 1); err != nil {
					return err
				}
			}
		case '[':
			for d.More() {
				if err := value(depth + 1); err != nil {
					return err
				}
			}
		default:
			return fmt.Errorf("unexpected delimiter")
		}
		_, err = d.Token()
		return err
	}
	if err := value(0); err != nil {
		return err
	}
	if _, err := d.Token(); err != io.EOF {
		return errors.New("trailing JSON")
	}
	return nil
}

type legacySetupParams struct {
	SelectedMap map[string]string `json:"selected-map"`
	TestURL     string            `json:"test-url"`
}
type legacySideLoadParams struct {
	ProviderName string `json:"providerName"`
	Data         string `json:"data"`
}
