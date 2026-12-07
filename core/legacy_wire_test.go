package core

import (
	"bytes"
	"encoding/json"
	"os"
	"reflect"
	"strconv"
	"strings"
	"testing"
)

func legacyTestDecode(t *testing.T, method string, data any) (LegacyWireInvocation, *LegacyWireResponse) {
	t.Helper()
	b, err := json.Marshal(map[string]any{"id": "test", "method": method, "data": data})
	if err != nil {
		t.Fatal(err)
	}
	return (LegacyWireCodec{Mode: LegacyActionV1}).Decode(b)
}
func legacyTestJSON(t *testing.T, b []byte) any {
	t.Helper()
	d := json.NewDecoder(strings.NewReader(string(b)))
	d.UseNumber()
	var v any
	if err := d.Decode(&v); err != nil {
		t.Fatal(err)
	}
	return v
}

func TestLegacyWireGoldens(t *testing.T) {
	b, err := os.ReadFile("../../verification/autonomous-20261008/legacy-wire-goldens.json")
	if err != nil {
		t.Fatal(err)
	}
	var fixtures struct {
		Methods []struct {
			Name     string
			Request  json.RawMessage
			Response json.RawMessage
		}
		Errors []struct {
			Name     string
			Request  json.RawMessage
			Response json.RawMessage
		}
	}
	if err := json.Unmarshal(b, &fixtures); err != nil {
		t.Fatal(err)
	}
	for _, f := range fixtures.Methods {
		t.Run(f.Name, func(t *testing.T) {
			v, rejection := (LegacyWireCodec{Mode: LegacyActionV1, AllowUpdateDNS: true}).Decode(f.Request)
			var expected LegacyWireResponse
			if err := json.Unmarshal(f.Response, &expected); err != nil {
				t.Fatal(err)
			}
			var got []byte
			if rejection != nil {
				got, err = json.Marshal(rejection)
			} else {
				call := v.Call()
				if string(call.Method) != f.Name || call.ID != expected.ID {
					t.Fatalf("bad typed call: %+v", call)
				}
				var result any = expected.Data
				switch f.Name {
				case "getMemory":
					result = uint64(^uint64(0))
				case "getTraffic", "getTotalTraffic":
					var traffic Traffic
					if err := json.Unmarshal([]byte(expected.Data.(string)), &traffic); err != nil {
						t.Fatal(err)
					}
					result = traffic
				case "asyncTestDelay", "getConnections", "getExternalProviders", "getExternalProvider":
					if expected.Data == "" {
						result = nil
					} else {
						result = json.RawMessage(expected.Data.(string))
					}
				}
				got, err = v.Marshal(result, nil)
			}
			if err != nil {
				t.Fatal(err)
			}
			if !reflect.DeepEqual(legacyTestJSON(t, got), legacyTestJSON(t, f.Response)) {
				t.Fatalf("got %s, want %s", got, f.Response)
			}
		})
	}
	for _, f := range fixtures.Errors {
		t.Run("error/"+f.Name, func(t *testing.T) {
			v, r := (LegacyWireCodec{Mode: LegacyActionV1}).Decode(f.Request)
			var got []byte
			var err error
			if r == nil {
				switch f.Name {
				case "getConfig-error":
					got, err = v.Marshal(nil, &MethodError{Code: "core_error", Message: "private path"})
				case "setup-preinit":
					got, err = v.Marshal("not initialized", nil)
				default:
					t.Fatal("invalid input produced a dispatchable call")
				}
			} else {
				got, err = json.Marshal(r)
			}
			if err != nil {
				t.Fatal(err)
			}
			if !reflect.DeepEqual(legacyTestJSON(t, got), legacyTestJSON(t, f.Response)) {
				t.Fatalf("got %s want %s", got, f.Response)
			}
		})
	}
}

func TestLegacyWireStrictEnvelopes(t *testing.T) {
	inputs := []string{
		"", "null", "[]", "{}", "true", `{"method":"getTraffic","data":false,"arguments":false}`,
		`{"method":"getTraffic","method":"getMemory","data":false}`,
		`{"method":"getTraffic","\u0064ata":false,"data":true}`,
		`{"id":12,"method":"getMemory","data":null}`,
		`{"id":{},"method":"getMemory","data":null}`,
		`{"method":null,"data":null}`, `{"method":17,"data":null}`,
		`{"method":"getMemory","data":null,"extra":1}`,
		`{"method":"getMemory","data":null} {}`,
		`{"method":"getMemory","data":null,"nested":{"x":1,"x":2}}`,
		string([]byte{'{', 0xff, '}'}),
		strings.Repeat("[", 66) + "0" + strings.Repeat("]", 66),
	}
	for _, input := range inputs {
		t.Run(input, func(t *testing.T) {
			v, r := (LegacyWireCodec{Mode: LegacyActionV1}).Decode([]byte(input))
			if r == nil || r.Code != -1 || v.Call().Method != "" {
				t.Fatalf("accepted ambiguous envelope: %s", input)
			}
		})
	}
	for _, mode := range []LegacyWireMode{"", "typed-v1", "auto"} {
		_, r := (LegacyWireCodec{Mode: mode}).Decode([]byte(`{"method":"getMemory","data":null}`))
		if r == nil {
			t.Fatalf("accepted mode %q", mode)
		}
	}
	// Test the strict validator size cap directly without materializing JSON strings.
	if legacyStrictJSON(make([]byte, legacyWireMaxBytes+1)) == nil {
		t.Fatal("oversize accepted")
	}
	// The byte limit is inclusive, including legal JSON whitespace.
	maxSize := []byte(strings.Repeat(" ", legacyWireMaxBytes-3) + "0  ")
	if len(maxSize) != legacyWireMaxBytes {
		t.Fatalf("boundary fixture has %d bytes, want %d", len(maxSize), legacyWireMaxBytes)
	}
	if err := legacyStrictJSON(maxSize); err != nil {
		t.Fatalf("valid JSON at byte limit rejected: %v", err)
	}
}

// encoding/json accepts malformed UTF-8 inside quoted strings by replacing it.
// The wire boundary must reject those bytes before decoding can erase evidence.
func TestLegacyWireRejectsMalformedUTF8StringValues(t *testing.T) {
	for _, test := range []struct {
		name string
		text []byte
	}{
		{"isolated continuation", []byte{0x80}},
		{"truncated sequence", []byte{0xe2, 0x82}},
		{"overlong encoding", []byte{0xc0, 0xaf}},
		{"encoded surrogate", []byte{0xed, 0xa0, 0x80}},
		{"above Unicode maximum", []byte{0xf4, 0x90, 0x80, 0x80}},
	} {
		t.Run(test.name, func(t *testing.T) {
			payload := append([]byte(`{"id":"utf8","method":"validateConfig","data":"`), test.text...)
			payload = append(payload, []byte(`"}`)...)
			if !json.Valid(payload) {
				t.Fatal("fixture must reach the encoding guard, not fail JSON syntax")
			}
			v, rejection := (LegacyWireCodec{Mode: LegacyActionV1}).Decode(payload)
			if rejection == nil || rejection.Code != -1 || rejection.Data != "invalid legacy request" || v.Call().Method != "" {
				t.Fatalf("malformed UTF-8 reached dispatch: %+v %+v", v.Call(), rejection)
			}
		})
	}
	// An actual replacement character is valid Unicode, not malformed input.
	for _, text := range []string{"\ufffd", "\U0010ffff", "配置🦞"} {
		v, rejection := legacyTestDecode(t, "validateConfig", text)
		if rejection != nil {
			t.Fatalf("valid Unicode rejected: %q %+v", text, rejection)
		}
		var got string
		if err := json.Unmarshal(v.Call().Arguments, &got); err != nil || got != text {
			t.Fatalf("valid Unicode changed: %q => %q (%v)", text, got, err)
		}
	}
}

func TestLegacyWireStrictJSONDepthBoundary(t *testing.T) {
	withinLimit := strings.Repeat("[", legacyWireMaxDepth) + "0" + strings.Repeat("]", legacyWireMaxDepth)
	if err := legacyStrictJSON([]byte(withinLimit)); err != nil {
		t.Fatalf("valid JSON at depth limit rejected: %v", err)
	}
	overLimit := strings.Repeat("[", legacyWireMaxDepth+1) + "0" + strings.Repeat("]", legacyWireMaxDepth+1)
	if err := legacyStrictJSON([]byte(overLimit)); err == nil {
		t.Fatal("JSON deeper than the safety limit accepted")
	}
}

// Object values and array elements must consume the same recursion budget.
// A mixed tree must not reset that budget when crossing a container type.
func TestLegacyWireStrictJSONMixedDepthBoundary(t *testing.T) {
	for _, shape := range []string{"objects", "alternating"} {
		t.Run(shape, func(t *testing.T) {
			for _, depth := range []int{legacyWireMaxDepth, legacyWireMaxDepth + 1} {
				payload := "0"
				for level := 0; level < depth; level++ {
					if shape == "alternating" && level%2 == 0 {
						payload = "[" + payload + "]"
					} else {
						payload = `{"child":` + payload + "}"
					}
				}
				if !json.Valid([]byte(payload)) {
					t.Fatal("depth fixture is not valid JSON")
				}
				err := legacyStrictJSON([]byte(payload))
				if (err == nil) != (depth == legacyWireMaxDepth) {
					t.Fatalf("depth=%d: error=%v", depth, err)
				}
			}
		})
	}
}

// updateGeoData deliberately delegates semantic validation to its owner, but
// the codec must still reject ambiguous keys anywhere in the encoded object.
func TestLegacyWireNestedRequestKeyScopes(t *testing.T) {
	for _, tc := range []struct {
		name    string
		payload string
		accept  bool
	}{
		{"sibling objects", `{"items":[{"name":"a"},{"name":"b"}]}`, true},
		{"parent and child", `{"name":"parent","child":{"name":"child"}}`, true},
		{"nested duplicate", `{"items":[{"name":"a","name":"b"}]}`, false},
		{"nested escaped alias", `{"items":[{"name":"a","\u006eame":"b"}]}`, false},
		{"nested surrogate alias", `{"items":[{"🦞":1,"\ud83e\udd9e":2}]}`, false},
	} {
		t.Run(tc.name, func(t *testing.T) {
			if !json.Valid([]byte(tc.payload)) {
				t.Fatal("key scope fixture is not valid JSON")
			}
			v, rejection := legacyTestDecode(t, "updateGeoData", tc.payload)
			if tc.accept {
				if rejection != nil || v.Call().Method != "updateGeoData" || string(v.Call().Arguments) != tc.payload {
					t.Fatalf("valid key scopes changed: call=%+v rejection=%+v", v.Call(), rejection)
				}
			} else if rejection == nil || rejection.Code != -1 || rejection.Data != "invalid data for updateGeoData" || v.Call().Method != "" {
				t.Fatalf("ambiguous nested request dispatched: call=%+v rejection=%+v", v.Call(), rejection)
			}
		})
	}
}

func TestLegacyWireMalformedObjectSentinelClassification(t *testing.T) {
	for _, test := range []struct {
		name, method, inner string
		wantCode            int
		wantData            any
		wantCall            bool
	}{
		{"init malformed syntax", "initClash", `{`, 0, false, false},
		{"init trailing fragment", "initClash", `{} {}`, 0, false, false},
		{"delay malformed syntax", "asyncTestDelay", `{`, 0, "", false},
		{"delay trailing fragment", "asyncTestDelay", `{} {}`, 0, "", false},
		{"init duplicate key", "initClash", `{"home-dir":"a","home-dir":"b"}`, -1, "invalid data for initClash", false},
		{"delay duplicate key", "asyncTestDelay", `{"proxy-name":"p","test-url":"","timeout":1,"timeout":2}`, -1, "invalid data for asyncTestDelay", false},
		{"init valid non-object", "initClash", `null`, -1, "invalid data for initClash", false},
		{"delay valid non-object", "asyncTestDelay", `[]`, -1, "invalid data for asyncTestDelay", false},
	} {
		t.Run(test.name, func(t *testing.T) {
			inner, err := json.Marshal(test.inner)
			if err != nil {
				t.Fatal(err)
			}
			outer, err := json.Marshal(map[string]json.RawMessage{
				"method": json.RawMessage(`"` + test.method + `"`),
				"data":   inner,
			})
			if err != nil {
				t.Fatal(err)
			}
			invocation, response := (LegacyWireCodec{Mode: LegacyActionV1}).Decode(outer)
			if response == nil || response.Code != test.wantCode || response.Data != test.wantData {
				t.Fatalf("unexpected response: %#v", response)
			}
			gotCall := invocation.Call().Method != ""
			if gotCall != test.wantCall {
				t.Fatalf("dispatchable=%v, want %v", gotCall, test.wantCall)
			}
		})
	}
}

func TestLegacyWireIdentityAndCapabilities(t *testing.T) {
	for _, id := range []string{"", `,"id":null`, `,"id":""`} {
		b := []byte(`{"method":"getMemory","data":null` + id + `}`)
		v, r := (LegacyWireCodec{Mode: LegacyActionV1}).Decode(b)
		if r != nil || v.Call().ID != "" {
			t.Fatal("callback-local empty id rejected")
		}
		_, r = (LegacyWireCodec{Mode: LegacyActionV1, RequireID: true}).Decode(b)
		if r == nil {
			t.Fatal("desktop uncorrelated request accepted")
		}
	}
	for _, method := range []string{"crash", "deleteFile", "message", "clearEffect", "getCountryCode", "setState", "startTun", "stopTun", "getRunTime", "getAndroidVpnOptions", "getCurrentProfileName", "updateDns", "negotiateWire"} {
		v, r := legacyTestDecode(t, method, nil)
		if r == nil || r.Code != -1 || v.Call().Method != "" {
			t.Fatalf("unsafe/unsupported call dispatchable: %s", method)
		}
	}
	v, r := legacyTestDecode(t, "getMemory", nil)
	if r != nil {
		t.Fatal(r)
	}
	c := v.Call()
	c.Arguments[0] = 'X'
	if string(v.Call().Arguments) != "null" {
		t.Fatal("invocation mutable through Call")
	}
}

// Decode and Call must each detach arguments from caller-owned byte buffers.
// This is an internal ownership contract, not an independent legacy golden.
func TestLegacyWireInvocationOwnsRequestAndCallBuffers(t *testing.T) {
	for _, test := range []struct {
		name, request, method, arguments string
	}{
		{"null", `{"id":"owned","method":"getMemory","data":null}`, "getMemory", `null`},
		{"string", `{"id":"owned","method":"getConfig","data":"profile.yaml"}`, "getConfig", `"profile.yaml"`},
		{"object", `{"id":"owned","method":"changeProxy","data":"{\"group-name\":\"g\",\"proxy-name\":\"p\"}"}`, "changeProxy", `{"group-name":"g","proxy-name":"p"}`},
	} {
		t.Run(test.name, func(t *testing.T) {
			payload := []byte(test.request)
			invocation, rejection := (LegacyWireCodec{Mode: LegacyActionV1, RequireID: true}).Decode(payload)
			if rejection != nil {
				t.Fatalf("valid request rejected: %+v", rejection)
			}
			for i := range payload {
				payload[i] = 'X'
			}
			first, second := invocation.Call(), invocation.Call()
			for i := range first.Arguments {
				first.Arguments[i] = 'Y'
			}
			first.ID, first.Method = "changed", CoreMethod("getTraffic")
			if second.ID != "owned" || string(second.Method) != test.method || string(second.Arguments) != test.arguments {
				t.Fatalf("request/Call mutation changed independent call: %+v", second)
			}
			for i := range second.Arguments {
				second.Arguments[i] = 'Z'
			}
			if got := invocation.Call(); got.ID != "owned" || string(got.Method) != test.method || string(got.Arguments) != test.arguments {
				t.Fatalf("second Call mutation changed invocation: %+v", got)
			}
			encoded, err := invocation.Marshal(nil, &MethodError{Code: "internal_error"})
			if err != nil {
				t.Fatal(err)
			}
			var response LegacyWireResponse
			if err := json.Unmarshal(encoded, &response); err != nil {
				t.Fatal(err)
			}
			if response.ID != "owned" || response.Method != test.method || response.Code != -1 || response.Data != "internal core error" {
				t.Fatalf("caller mutation changed response correlation: %s", encoded)
			}
		})
	}
}

func TestLegacyWireUpdateDNSRequiresExplicitCapability(t *testing.T) {
	request := []byte(`{"id":"dns","method":"updateDns","data":"example.test"}`)
	if _, rejection := (LegacyWireCodec{Mode: LegacyActionV1}).Decode(request); rejection == nil || rejection.Code != -1 {
		t.Fatalf("updateDns dispatched without capability: %+v", rejection)
	}

	invocation, rejection := (LegacyWireCodec{Mode: LegacyActionV1, AllowUpdateDNS: true}).Decode(request)
	if rejection != nil {
		t.Fatalf("explicitly enabled updateDns rejected: %+v", rejection)
	}
	call := invocation.Call()
	if call.ID != "dns" || call.Method != CoreMethod("updateDns") || string(call.Arguments) != `"example.test"` {
		t.Fatalf("unexpected explicitly enabled invocation: %+v", call)
	}
}

func TestLegacyWireParameterValidation(t *testing.T) {
	for method, kind := range legacyInputKinds {
		t.Run(method, func(t *testing.T) {
			// All parameterized methods reject null, objects instead of strings, and missing data.
			if kind == "none" {
				_, r := legacyTestDecode(t, method, false)
				if r == nil {
					t.Fatal("ignored wrong scalar accepted")
				}
				return
			}
			for _, data := range []any{nil, map[string]any{}, float64(1), []any{}} {
				_, r := legacyTestDecode(t, method, data)
				if r == nil {
					t.Fatalf("wrong data accepted: %#v", data)
				}
			}
			_, r := (LegacyWireCodec{Mode: LegacyActionV1, AllowUpdateDNS: true}).Decode([]byte(`{"method":"` + method + `"}`))
			if r == nil {
				t.Fatal("missing data accepted")
			}
		})
	}
	invalid := []struct{ method, data string }{
		{"initClash", `{"home-dir":null}`}, {"initClash", `{"version":1.5}`}, {"initClash", `{"version":18446744073709551615}`},
		{"initClash", `{"home-dir":"a","home-dir":"b"}`}, {"initClash", `null`}, {"initClash", `[]`},
		{"setupConfig", `{} trailing`}, {"setupConfig", `{} {}`}, {"setupConfig", `{"test-url":null}`}, {"setupConfig", `{"selected-map":{"x":null}}`},
		{"changeProxy", `{}`}, {"changeProxy", `{"group-name":"g","proxy-name":null}`},
		{"asyncTestDelay", `{"proxy-name":"p","test-url":"","timeout":1.2}`}, {"asyncTestDelay", `{"proxy-name":"p","test-url":"","timeout":9223372036854775807}`},
		{"asyncTestDelay", `{"proxy-name":"p","test-url":"","timeout":-1}`}, {"asyncTestDelay", `{"proxy-name":"p","test-url":"","timeout":120001}`},
		{"sideLoadExternalProvider", `{"providerName":"p"}`}, {"sideLoadExternalProvider", `{"providerName":"p","data":null}`},
		{"updateConfig", `{"authentication":[]}`}, {"updateConfig", `{"geo-auto-update":true}`}, {"updateConfig", `{"geo-update-interval":1}`},
		{"updateConfig", `{"allow-lan":"false"}`}, {"updateConfig", `{"bogus":true}`}, {"updateConfig", `{"tun":{"enable":null}}`},
		{"updateConfig", `{"tun":{"dns-hijack":[null]}}`}, {"updateConfig", `{"tun":{"route-address":["not-a-prefix"]}}`},
		{"updateGeoData", `{"geo-type":"MMDB","geo-type":"DAT"}`}, {"updateGeoData", `null`},
	}
	for _, test := range invalid {
		t.Run(test.method+test.data, func(t *testing.T) {
			v, r := legacyTestDecode(t, test.method, test.data)
			if r == nil || r.Code != -1 || v.Call().Method != "" {
				t.Fatalf("invalid schema dispatchable: %+v %+v", v, r)
			}
		})
	}
	// Freeze omitted tun.enable=false; null optional update fields remain no-op.
	v, r := legacyTestDecode(t, "updateConfig", `{"tun":{"device":"utun"},"allow-lan":false,"mixed-port":0,"interface-name":"","sniffing":null}`)
	if r != nil {
		t.Fatal(r)
	}
	var p UpdateParams
	if err := v.Call().decodeArguments(&p); err != nil {
		t.Fatal(err)
	}
	if p.Tun == nil || p.Tun.Enable || p.AllowLan == nil || *p.AllowLan || p.MixedPort == nil || *p.MixedPort != 0 || p.Interface == nil || *p.Interface != "" || p.Sniffing != nil {
		t.Fatalf("lost presence semantics: %+v", p)
	}
	for _, data := range []string{`{}`, `{"selected-map":{},"test-url":""}`} {
		_, r := legacyTestDecode(t, "setupConfig", data)
		if r != nil {
			t.Fatal(r)
		}
	}
	// Geo is syntax/object-only; schema and authority belong to its existing handler.
	_, r = legacyTestDecode(t, "updateGeoData", `{"future-geo-field":"unchanged"}`)
	if r != nil {
		t.Fatal(r)
	}
}

// Codec-only regressions: no handler is invoked.
func TestLegacyWireDelayTimeoutBoundaries(t *testing.T) {
	for _, timeout := range []int{-1, 0, legacyWireMaxDelayMS, legacyWireMaxDelayMS + 1} {
		t.Run(strconv.Itoa(timeout), func(t *testing.T) {
			args, err := json.Marshal(map[string]any{
				"proxy-name": "local-only", "test-url": "", "timeout": timeout,
			})
			if err != nil {
				t.Fatal(err)
			}
			v, rejection := legacyTestDecode(t, "asyncTestDelay", string(args))
			if timeout < 0 || timeout > legacyWireMaxDelayMS {
				if rejection == nil || rejection.Code != -1 || v.Call().Method != "" {
					t.Fatalf("unsafe timeout became dispatchable: %+v %+v", v, rejection)
				}
				return
			}
			if rejection != nil {
				t.Fatalf("inclusive timeout boundary rejected: %+v", rejection)
			}
			var got TestDelayParams
			if err := v.Call().decodeArguments(&got); err != nil {
				t.Fatal(err)
			}
			if got.Timeout != int64(timeout) || got.ProxyName != "local-only" || got.TestUrl != "" {
				t.Fatalf("timeout arguments changed: %+v", got)
			}
		})
	}
}

func TestLegacyWireExactDeclaredFields(t *testing.T) {
	invalid := []struct{ method, data string }{
		{"setupConfig", `{"Test-URL":null}`},
		{"setupConfig", `{"Test-URL":"url"}`},
		{"initClash", `{"HOME-DIR":"/other"}`},
		{"initClash", `{"home-dir":"/authorized/app","HOME-DIR":"/other"}`},
		{"initClash", `{"HOME-DIR":"/other","home-dir":"/authorized/app"}`},
		{"initClash", `{"Version":null}`},
		{"updateConfig", `{"Authentication":["u:p"]}`},
		{"updateConfig", `{"Geo-Auto-Update":true}`},
		{"updateConfig", `{"Geo-Update-Interval":1}`},
		{"updateConfig", `{"allow-lan":false,"Allow-Lan":true}`},
		{"updateConfig", `{"tun":{"Enable":null}}`},
		{"updateConfig", `{"tun":{"enable":false,"Enable":true}}`},
		{"updateConfig", `{"Tun":{"enable":true}}`},
		{"updateConfig", `{"tun":{"DNS-Hijack":["any:53"]}}`},
		{"updateConfig", `{"tun":{"Route-Address":["192.0.2.0/24"]}}`},
		{"updateConfig", `{"tun":{"route-address":[null]}}`},
		{"updateConfig", `{"tun":{"route-address":["192.0.2.0/24",null]}}`},
		{"changeProxy", `{"group-name":"g","proxy-name":"p","Proxy-Name":null}`},
		{"asyncTestDelay", `{"proxy-name":"p","test-url":"","timeout":1,"Timeout":null}`},
		{"sideLoadExternalProvider", `{"providerName":"p","data":"","Data":null}`},
	}
	for _, test := range invalid {
		t.Run(test.method+test.data, func(t *testing.T) {
			v, r := legacyTestDecode(t, test.method, test.data)
			if r == nil || r.Code != -1 || v.Call().Method != "" {
				t.Fatalf("noncanonical schema dispatchable: %+v %+v", v, r)
			}
		})
	}
}

func TestLegacyWireStrictPresenceAndCustomScalars(t *testing.T) {
	v, r := legacyTestDecode(t, "updateConfig", `{"tun":{"enable":false,"device":"","stack":"system","dns-hijack":[],"auto-route":false,"route-address":["192.0.2.0/24","2001:db8::/32"]},"allow-lan":false,"mixed-port":0,"interface-name":"","find-process-mode":"always","mode":"rule","log-level":"info"}`)
	if r != nil {
		t.Fatal(r)
	}
	var p UpdateParams
	if err := v.Call().decodeArguments(&p); err != nil {
		t.Fatal(err)
	}
	if p.Tun == nil || p.Tun.Enable || p.Tun.Device == nil || *p.Tun.Device != "" || p.Tun.AutoRoute == nil || *p.Tun.AutoRoute || p.Tun.DNSHijack == nil || len(*p.Tun.DNSHijack) != 0 || p.Tun.RouteAddress == nil || len(*p.Tun.RouteAddress) != 2 || !(*p.Tun.RouteAddress)[0].IsValid() || !(*p.Tun.RouteAddress)[1].IsValid() || p.AllowLan == nil || *p.AllowLan || p.MixedPort == nil || *p.MixedPort != 0 || p.Interface == nil || *p.Interface != "" || p.FindProcessMode == nil || p.Mode == nil || p.LogLevel == nil {
		t.Fatalf("lost explicit values/custom scalars: %+v", p)
	}
	for _, data := range []string{
		`{"tun":null,"allow-lan":null,"mixed-port":null,"find-process-mode":null,"mode":null,"log-level":null,"ipv6":null,"sniffing":null,"interface-name":null,"tcp-concurrent":null,"external-controller":null,"unified-delay":null}`,
		`{"tun":{"device":null,"stack":null,"dns-hijack":null,"auto-route":null,"route-address":null}}`,
	} {
		v, r := legacyTestDecode(t, "updateConfig", data)
		if r != nil {
			t.Fatal(r)
		}
		var p UpdateParams
		if err := v.Call().decodeArguments(&p); err != nil {
			t.Fatal(err)
		}
		if p.AllowLan != nil || p.MixedPort != nil || p.FindProcessMode != nil || p.Mode != nil || p.LogLevel != nil || p.IPv6 != nil || p.Sniffing != nil || p.Interface != nil || p.TCPConcurrent != nil || p.ExternalController != nil || p.UnifiedDelay != nil {
			t.Fatalf("null update became a value: %+v", p)
		}
		if p.Tun != nil && (p.Tun.Enable || p.Tun.Device != nil || p.Tun.Stack != nil || p.Tun.DNSHijack != nil || p.Tun.AutoRoute != nil || p.Tun.RouteAddress != nil) {
			t.Fatalf("null tun update became a value: %+v", p.Tun)
		}
	}
}

func TestLegacyWireUnicodeAndPrecision(t *testing.T) {
	text := "配置🦞\nname: \"日本\"\n\\path"
	nested, _ := json.Marshal(legacySideLoadParams{ProviderName: "供应商🦞", Data: text})
	v, r := legacyTestDecode(t, "sideLoadExternalProvider", string(nested))
	if r != nil {
		t.Fatal(r)
	}
	var p legacySideLoadParams
	if err := v.Call().decodeArguments(&p); err != nil || p.Data != text || p.ProviderName != "供应商🦞" {
		t.Fatalf("provider text changed: %+v %v", p, err)
	}
	tests := []struct {
		method string
		result any
		want   string
	}{
		{"getTraffic", Traffic{Up: 9223372036854775807, Down: -9223372036854775808}, `{"down":-9223372036854775808,"up":9223372036854775807}`},
		{"getMemory", uint64(18446744073709551615), "18446744073709551615"},
		{"getExternalProviders", []*ExternalProvider(nil), "[]"},
		{"getExternalProvider", (*ExternalProvider)(nil), ""},
		{"getConnections", json.RawMessage(`{"uploadTotal":9007199254740993,"connections":[]}`), `{"uploadTotal":9007199254740993,"connections":[]}`},
	}
	for _, test := range tests {
		t.Run(test.method, func(t *testing.T) {
			data := any(nil)
			if test.method == "getTraffic" {
				data = false
			}
			if test.method == "getExternalProvider" {
				data = "p"
			}
			v, r := legacyTestDecode(t, test.method, data)
			if r != nil {
				t.Fatal(r)
			}
			b, err := v.Marshal(test.result, nil)
			if err != nil {
				t.Fatal(err)
			}
			var got LegacyWireResponse
			json.Unmarshal(b, &got)
			if got.Code != 0 || got.Data != test.want {
				t.Fatalf("got %s, want nested %s", b, test.want)
			}
		})
	}
	v, r = legacyTestDecode(t, "getExternalProvider", "p")
	if r != nil {
		t.Fatal(r)
	}
	b, err := v.Marshal(map[string]any{"name": "供应商🦞", "text": text}, nil)
	if err != nil {
		t.Fatal(err)
	}
	var envelope LegacyWireResponse
	json.Unmarshal(b, &envelope)
	var provider map[string]string
	if err := json.Unmarshal([]byte(envelope.Data.(string)), &provider); err != nil || provider["text"] != text {
		t.Fatalf("nested text corruption: %s", b)
	}
}

func TestLegacyWireErrorAndMarshalPolicy(t *testing.T) {
	tests := []struct {
		method, code, want string
		status             int
	}{
		{"getConfig", "core_error", "config unavailable", -1},
		{"updateExternalProvider", "provider_not_found", "external provider is not exist", 0},
		{"sideLoadExternalProvider", "provider_update_error", "external provider operation failed", 0},
		{"updateExternalProvider", "internal_error", "internal core error", -1},
		{"getMemory", "cancelled", "core method failed", -1},
	}
	for _, test := range tests {
		t.Run(test.method+test.code, func(t *testing.T) {
			data := any(nil)
			if legacyInputKinds[test.method] == "string" {
				data = "p"
			}
			if test.method == "sideLoadExternalProvider" {
				data = `{"providerName":"p","data":"text"}`
			}
			v, r := legacyTestDecode(t, test.method, data)
			if r != nil {
				t.Fatal(r)
			}
			b, err := v.Marshal(nil, &MethodError{Code: test.code, Message: "SECRET/path stack trace", Details: "SECRET"})
			if err != nil {
				t.Fatal(err)
			}
			var got LegacyWireResponse
			json.Unmarshal(b, &got)
			if got.Code != test.status || got.Data != test.want || strings.Contains(string(b), "SECRET") {
				t.Fatalf("bad safe error: %s", b)
			}
		})
	}
	for _, test := range []struct {
		method string
		result any
	}{
		{"getMemory", float64(18446744073709551615)}, {"getMemory", json.Number("18446744073709551615")},
		{"getTraffic", `{"up":1,"down":2}`}, {"getConnections", `{}`}, {"getExternalProviders", make(chan int)},
		{"getConfig", func() {}},
	} {
		data := any(nil)
		if test.method == "getTraffic" {
			data = false
		}
		if test.method == "getConfig" {
			data = "path"
		}
		v, r := legacyTestDecode(t, test.method, data)
		if r != nil {
			t.Fatal(r)
		}
		b, err := v.Marshal(test.result, nil)
		if err != nil {
			t.Fatal(err)
		}
		var got LegacyWireResponse
		json.Unmarshal(b, &got)
		if got.Code != -1 || got.Data != "internal core error" {
			t.Fatalf("marshal fallback failed: %s", b)
		}
	}
}

// User-defined marshaling is still serialization, not a core handler.
type legacyPanicMarshaler struct{}

func (legacyPanicMarshaler) MarshalJSON() ([]byte, error) { panic("private panic") }

type legacyObservedMarshaler struct{ calls *int }

func (m legacyObservedMarshaler) MarshalJSON() ([]byte, error) {
	*m.calls++
	panic("result must not be serialized on an error path")
}

func TestLegacyWireMethodErrorDoesNotSerializeResult(t *testing.T) {
	for _, test := range []struct {
		method, code, want string
		data               any
		status             int
	}{
		{"getConfig", "core_error", "config unavailable", "path", -1},
		{"getMemory", "internal_error", "internal core error", nil, -1},
		{"getConnections", "cancelled", "core method failed", nil, -1},
		{"updateExternalProvider", "provider_updating", "external provider is updating", "p", 0},
	} {
		t.Run(test.method, func(t *testing.T) {
			v, rejection := legacyTestDecode(t, test.method, test.data)
			if rejection != nil {
				t.Fatal(rejection)
			}
			calls := 0
			encoded, err := v.Marshal(legacyObservedMarshaler{calls: &calls}, &MethodError{
				Code: test.code, Message: "private error detail", Details: "private stack",
			})
			if err != nil {
				t.Fatal(err)
			}
			if calls != 0 {
				t.Fatalf("error response serialized the discarded result %d times", calls)
			}
			var got LegacyWireResponse
			if err := json.Unmarshal(encoded, &got); err != nil {
				t.Fatal(err)
			}
			if got.ID != "test" || got.Method != test.method || got.Code != test.status || got.Data != test.want {
				t.Fatalf("incorrect error envelope: %s", encoded)
			}
			if strings.Contains(string(encoded), "private") {
				t.Fatalf("error envelope exposed discarded details: %s", encoded)
			}
		})
	}
}

func TestLegacyWireMarshalPanicAndShape(t *testing.T) {
	for _, test := range []struct {
		method string
		result any
	}{
		{"getConfig", legacyPanicMarshaler{}},
		{"getConnections", nil}, {"getConnections", []any{}},
		{"getExternalProviders", map[string]any{}}, {"getExternalProvider", true},
		{"asyncTestDelay", json.RawMessage(`{"value":1,"value":2}`)},
	} {
		data := any(nil)
		if legacyInputKinds[test.method] == "string" {
			data = "p"
		}
		if test.method == "asyncTestDelay" {
			data = `{"proxy-name":"p","test-url":"","timeout":10000}`
		}
		v, r := legacyTestDecode(t, test.method, data)
		if r != nil {
			t.Fatal(r)
		}
		b, err := v.Marshal(test.result, nil)
		if err != nil {
			t.Fatal(err)
		}
		var got LegacyWireResponse
		json.Unmarshal(b, &got)
		if got.Code != -1 || got.Data != "internal core error" {
			t.Fatalf("unsafe marshaling: %s", b)
		}
	}
}

// A user marshaler can fail before or during encoding. Recovery must be
// invocation-local, invoke it once, and leave the invocation reusable.
type legacyFailingMarshaler struct {
	mode  string
	calls *int
}

func (m legacyFailingMarshaler) MarshalJSON() ([]byte, error) {
	*m.calls++
	switch m.mode {
	case "panic":
		panic("private marshaler panic")
	case "nil panic":
		panic(nil)
	case "error":
		return nil, &json.UnsupportedValueError{Value: reflect.ValueOf(0), Str: "private marshaler error"}
	default:
		return []byte(`{"private":`), nil
	}
}

func TestLegacyWireCustomMarshalerFailureRecovery(t *testing.T) {
	for _, method := range []string{"getConfig", "getConnections", "getExternalProviders", "getExternalProvider", "asyncTestDelay"} {
		t.Run(method, func(t *testing.T) {
			var data any
			if legacyInputKinds[method] == "string" {
				data = "provider"
			} else if method == "asyncTestDelay" {
				data = `{"proxy-name":"p","test-url":"","timeout":0}`
			}
			v, rejection := legacyTestDecode(t, method, data)
			if rejection != nil {
				t.Fatal(rejection)
			}
			var good any = json.RawMessage(`{"ok":true}`)
			if method == "getConfig" {
				good = "valid config"
			} else if method == "getExternalProviders" {
				good = json.RawMessage(`[{"ok":true}]`)
			}
			baseline, err := v.Marshal(good, nil)
			if err != nil {
				t.Fatal(err)
			}
			var valid LegacyWireResponse
			if err := json.Unmarshal(baseline, &valid); err != nil || valid.Code != 0 {
				t.Fatalf("invalid success baseline: %s (%v)", baseline, err)
			}
			for _, mode := range []string{"panic", "nil panic", "error", "malformed JSON"} {
				t.Run(mode, func(t *testing.T) {
					calls := 0
					encoded, err := v.Marshal(legacyFailingMarshaler{mode: mode, calls: &calls}, nil)
					if err != nil {
						t.Fatal(err)
					}
					var response LegacyWireResponse
					if err := json.Unmarshal(encoded, &response); err != nil {
						t.Fatal(err)
					}
					if calls != 1 || response.ID != "test" || response.Method != method || response.Code != -1 || response.Data != "internal core error" {
						t.Fatalf("unsafe failure recovery (calls=%d): %s", calls, encoded)
					}
					retry, err := v.Marshal(good, nil)
					if err != nil || !bytes.Equal(retry, baseline) {
						t.Fatalf("failure poisoned invocation: %s (%v)", retry, err)
					}
				})
			}
		})
	}
}

func TestLegacyWireTypedRemainsUnchanged(t *testing.T) {
	call := MethodCall{ID: "t", Method: CoreMethod("getTraffic"), Arguments: json.RawMessage(`false`)}
	b, err := json.Marshal(call)
	if err != nil {
		t.Fatal(err)
	}
	if !reflect.DeepEqual(legacyTestJSON(t, b), legacyTestJSON(t, []byte(`{"id":"t","method":"getTraffic","arguments":false}`))) {
		t.Fatal(string(b))
	}
	response := MethodResponse{ID: "t", Result: Traffic{Up: 0, Down: 0}}
	b, err = response.JSON()
	if err != nil {
		t.Fatal(err)
	}
	if !reflect.DeepEqual(legacyTestJSON(t, b), legacyTestJSON(t, []byte(`{"id":"t","result":{"up":0,"down":0}}`))) {
		t.Fatal(string(b))
	}
	_, r := (LegacyWireCodec{Mode: LegacyActionV1}).Decode([]byte(`{"id":"t","method":"getTraffic","arguments":false}`))
	if r == nil {
		t.Fatal("typed envelope admitted to legacy codec")
	}
}

func TestLegacyWireTypedNilProviderResults(t *testing.T) {
	// These are local codec sentinels, not independent historical fixtures.
	for _, result := range []struct {
		name  string
		value any
	}{
		{"interface", nil},
		{"pointer", (*struct{})(nil)},
		{"map", (map[string]any)(nil)},
		{"slice", ([]any)(nil)},
	} {
		for _, method := range []string{"getExternalProvider", "getExternalProviders", "getConnections"} {
			t.Run(method+"/"+result.name, func(t *testing.T) {
				var data any
				if method == "getExternalProvider" {
					data = "provider"
				}
				v, rejection := legacyTestDecode(t, method, data)
				if rejection != nil {
					t.Fatal(rejection)
				}
				encoded, err := v.Marshal(result.value, nil)
				if err != nil {
					t.Fatal(err)
				}
				var got LegacyWireResponse
				if err := json.Unmarshal(encoded, &got); err != nil {
					t.Fatal(err)
				}
				want, code := "", 0
				if method == "getExternalProviders" {
					want = "[]"
				} else if method == "getConnections" {
					want, code = "internal core error", -1
				}
				if got.ID != "test" || got.Method != method || got.Data != want || got.Code != code {
					t.Fatalf("wrong nil-result envelope: %s", encoded)
				}
			})
		}
	}
}

// Future parameter types must not silently acquire encoding/json field promotion
// or colliding tags: the standalone validator deliberately fails closed.
func TestLegacyWireSchemaRejectsAmbiguousFutureStructs(t *testing.T) {
	type Embedded struct {
		Value string `json:"value"`
	}
	type promoted struct {
		Embedded
	}
	type colliding struct {
		First  string `json:"value"`
		Second string `json:"value,omitempty"`
	}
	type explicit struct {
		Value   string `json:"value,omitempty"`
		Ignored string `json:"-"`
		private string
	}
	for _, tc := range []struct {
		name   string
		schema reflect.Type
		input  string
		valid  bool
	}{
		{"embedded empty", reflect.TypeOf(promoted{}), `{}`, false},
		{"embedded promoted key", reflect.TypeOf(promoted{}), `{"value":"x"}`, false},
		{"colliding empty", reflect.TypeOf(colliding{}), `{}`, false},
		{"colliding tagged key", reflect.TypeOf(colliding{}), `{"value":"x"}`, false},
		{"tag option is not a wire key", reflect.TypeOf(explicit{}), `{"value,omitempty":"x"}`, false},
		{"ignored field", reflect.TypeOf(explicit{}), `{"Ignored":"x"}`, false},
		{"private field", reflect.TypeOf(explicit{}), `{"private":"x"}`, false},
		{"explicit empty", reflect.TypeOf(explicit{}), `{}`, true},
		{"explicit tag", reflect.TypeOf(explicit{}), `{"value":"x"}`, true},
	} {
		t.Run(tc.name, func(t *testing.T) {
			err := legacyValidateSchema(json.RawMessage(tc.input), tc.schema, false)
			if (err == nil) != tc.valid {
				t.Fatalf("schema validation error=%v, want valid=%v", err, tc.valid)
			}
		})
	}
}

func TestLegacyWireNestedResponseKeyScopes(t *testing.T) {
	// Repeated keys in separate objects are valid; escaped aliases within one
	// object are ambiguous even when buried inside an otherwise valid result.
	for _, method := range []string{"asyncTestDelay", "getConnections", "getExternalProviders", "getExternalProvider"} {
		t.Run(method, func(t *testing.T) {
			data := any(nil)
			if method == "asyncTestDelay" {
				data = `{"proxy-name":"p","test-url":"","timeout":0}`
			} else if method == "getExternalProvider" {
				data = "p"
			}
			v, rejection := legacyTestDecode(t, method, data)
			if rejection != nil {
				t.Fatal(rejection)
			}
			for _, ambiguous := range []bool{false, true} {
				name := "separate-object-scopes"
				payload := `{"items":[{"name":"a"},{"name":"b"}]}`
				if ambiguous {
					name = "nested-escaped-duplicate"
					payload = `{"items":[{"name":"a","\u006eame":"b"}]}`
				}
				if method == "getExternalProviders" {
					payload = "[" + payload + "]"
				}
				t.Run(name, func(t *testing.T) {
					encoded, err := v.Marshal(json.RawMessage(payload), nil)
					if err != nil {
						t.Fatal(err)
					}
					var got LegacyWireResponse
					if err := json.Unmarshal(encoded, &got); err != nil {
						t.Fatal(err)
					}
					if got.ID != "test" || got.Method != method {
						t.Fatalf("lost correlation: %s", encoded)
					}
					if ambiguous {
						if got.Code != -1 || got.Data != "internal core error" {
							t.Fatalf("ambiguous nested result escaped validation: %s", encoded)
						}
					} else if got.Code != 0 || got.Data != payload {
						t.Fatalf("valid independent key scopes changed: %s", encoded)
					}
				})
			}
		})
	}
}

// Exercise the public response path, not only the strict-JSON helper: an
// over-budget result must become a correlated safe error before delivery.
func TestLegacyWireNestedResponseDepthBoundary(t *testing.T) {
	for _, method := range []string{"asyncTestDelay", "getConnections", "getExternalProviders", "getExternalProvider"} {
		t.Run(method, func(t *testing.T) {
			var data any
			if method == "asyncTestDelay" {
				data = `{"proxy-name":"p","test-url":"","timeout":0}`
			} else if method == "getExternalProvider" {
				data = "p"
			}
			invocation, rejection := legacyTestDecode(t, method, data)
			if rejection != nil {
				t.Fatal(rejection)
			}
			for _, depth := range []int{legacyWireMaxDepth, legacyWireMaxDepth + 1} {
				t.Run(strconv.Itoa(depth), func(t *testing.T) {
					payload := "0"
					for level := 1; level < depth; level++ {
						payload = `{"child":` + payload + "}"
					}
					if method == "getExternalProviders" {
						payload = "[" + payload + "]"
					} else {
						payload = `{"child":` + payload + "}"
					}
					if !json.Valid([]byte(payload)) {
						t.Fatal("depth fixture is not valid JSON")
					}
					encoded, err := invocation.Marshal(json.RawMessage(payload), nil)
					if err != nil {
						t.Fatal(err)
					}
					var response LegacyWireResponse
					if err := json.Unmarshal(encoded, &response); err != nil {
						t.Fatal(err)
					}
					if response.ID != "test" || response.Method != method {
						t.Fatalf("lost correlation: %s", encoded)
					}
					if depth == legacyWireMaxDepth {
						if response.Code != 0 || response.Data != payload {
							t.Fatalf("at-limit result changed: %s", encoded)
						}
					} else if response.Code != -1 || response.Data != "internal core error" {
						t.Fatalf("over-budget result escaped validation: %s", encoded)
					}
				})
			}
		})
	}
}

// RawMessage can carry syntactically valid JSON with invalid UTF-8 through
// json.Marshal unchanged. Verify the response boundary rejects it rather than
// embedding lossy text in the stringified result sent to the client.
func TestLegacyWireNestedResponseUTF8Validation(t *testing.T) {
	for _, method := range []string{"asyncTestDelay", "getConnections", "getExternalProviders", "getExternalProvider"} {
		t.Run(method, func(t *testing.T) {
			var data any
			if method == "asyncTestDelay" {
				data = `{"proxy-name":"p","test-url":"","timeout":0}`
			} else if method == "getExternalProvider" {
				data = "p"
			}
			invocation, rejection := legacyTestDecode(t, method, data)
			if rejection != nil {
				t.Fatal(rejection)
			}
			for _, test := range []struct {
				name  string
				text  string
				valid bool
			}{
				{"isolated continuation", "\x80", false},
				{"truncated sequence", "\xe2\x82", false},
				{"overlong encoding", "\xc0\xaf", false},
				{"encoded surrogate", "\xed\xa0\x80", false},
				{"above Unicode maximum", "\xf4\x90\x80\x80", false},
				{"replacement character", "\ufffd", true},
				{"Unicode maximum", "\U0010ffff", true},
				{"multilingual", "配置🦞", true},
			} {
				t.Run(test.name, func(t *testing.T) {
					payload := `{"items":[{"name":"` + test.text + `"}]}`
					if method == "getExternalProviders" {
						payload = "[" + payload + "]"
					}
					if !json.Valid([]byte(payload)) {
						t.Fatal("fixture must pass JSON syntax validation")
					}
					// Confirm the marshaler itself has not repaired the input.
					marshaled, err := json.Marshal(json.RawMessage(payload))
					if err != nil || string(marshaled) != payload {
						t.Fatalf("fixture changed before wire guard: %q (%v)", marshaled, err)
					}
					encoded, err := invocation.Marshal(json.RawMessage(payload), nil)
					if err != nil {
						t.Fatal(err)
					}
					var response LegacyWireResponse
					if err := json.Unmarshal(encoded, &response); err != nil {
						t.Fatal(err)
					}
					if response.ID != "test" || response.Method != method {
						t.Fatalf("lost correlation: %s", encoded)
					}
					if test.valid {
						if response.Code != 0 || response.Data != payload {
							t.Fatalf("valid Unicode changed: %s", encoded)
						}
					} else if response.Code != -1 || response.Data != "internal core error" {
						t.Fatalf("malformed UTF-8 escaped response guard: %s", encoded)
					}
				})
			}
		})
	}
}

func TestLegacyWireSchemaCollectionElementValidation(t *testing.T) {
	type element struct {
		Value string `json:"value"`
	}
	// Map keys are intentionally unrestricted, but map values and sequence
	// elements must still obey the exact nested schema and nonnull policy.
	for _, tc := range []struct {
		name   string
		schema reflect.Type
		input  string
		valid  bool
	}{
		{"map arbitrary keys", reflect.TypeOf(map[string]*element{}), `{"Value":{"value":"a"},"配置":{"value":"b"}}`, true},
		{"map empty", reflect.TypeOf(map[string]*element{}), `{}`, true},
		{"map nested case alias", reflect.TypeOf(map[string]*element{}), `{"key":{"Value":"a"}}`, false},
		{"map null element", reflect.TypeOf(map[string]*element{}), `{"key":null}`, false},
		{"map wrong container", reflect.TypeOf(map[string]*element{}), `[]`, false},
		{"slice valid elements", reflect.TypeOf([]*element{}), `[{"value":"a"},{"value":"b"}]`, true},
		{"slice null element", reflect.TypeOf([]*element{}), `[{"value":"a"},null]`, false},
		{"slice unknown field", reflect.TypeOf([]*element{}), `[{"value":"a","extra":"b"}]`, false},
		{"array valid elements", reflect.TypeOf([1]*element{}), `[{"value":"a"}]`, true},
		{"array null element", reflect.TypeOf([1]*element{}), `[null]`, false},
		{"array wrong container", reflect.TypeOf([1]*element{}), `{}`, false},
	} {
		t.Run(tc.name, func(t *testing.T) {
			err := legacyValidateSchema(json.RawMessage(tc.input), tc.schema, false)
			if (err == nil) != tc.valid {
				t.Fatalf("collection validation error=%v, want valid=%v", err, tc.valid)
			}
		})
	}
}

// A failed result graph must not poison immutable invocation correlation or a
// later serialization attempt. No handler or transport is involved here.
func TestLegacyWireCyclicResultRecovery(t *testing.T) {
	object := map[string]any{}
	object["self"] = object
	array := make([]any, 1)
	array[0] = array
	for _, tc := range []struct {
		method string
		bad    any
		good   any
	}{
		{"getConfig", object, "valid config"},
		{"getConnections", object, map[string]any{"connections": []any{}}},
		{"getExternalProvider", object, map[string]any{"name": "provider"}},
		{"getExternalProviders", array, []any{}},
	} {
		t.Run(tc.method, func(t *testing.T) {
			var data any
			if legacyInputKinds[tc.method] == "string" {
				data = "provider"
			}
			v, rejection := legacyTestDecode(t, tc.method, data)
			if rejection != nil {
				t.Fatal(rejection)
			}
			for attempt, result := range []any{tc.bad, tc.good} {
				encoded, err := v.Marshal(result, nil)
				if err != nil {
					t.Fatal(err)
				}
				var response LegacyWireResponse
				if err := json.Unmarshal(encoded, &response); err != nil {
					t.Fatal(err)
				}
				if response.ID != v.Call().ID || response.Method != tc.method {
					t.Fatalf("attempt %d lost correlation: %s", attempt, encoded)
				}
				if attempt == 0 {
					if response.Code != -1 || response.Data != "internal core error" {
						t.Fatalf("cycle did not fail safely: %s", encoded)
					}
				} else {
					fresh, err := v.Marshal(tc.good, nil)
					if err != nil || response.Code != 0 || !bytes.Equal(encoded, fresh) {
						t.Fatalf("valid retry failed: %s, %v", encoded, err)
					}
				}
			}
		})
	}
}

// A shared immutable invocation must not share mutable Call buffers or response
// envelopes between concurrent callers. Results remain caller-owned here.
func TestLegacyWireConcurrentInvocationIsolation(t *testing.T) {
	v, rejection := legacyTestDecode(t, "getExternalProvider", "provider")
	if rejection != nil {
		t.Fatal(rejection)
	}
	const workers = 24
	type outcome struct {
		index   int
		encoded []byte
		err     error
	}
	start := make(chan struct{})
	results := make(chan outcome, workers)
	for i := 0; i < workers; i++ {
		go func(index int) {
			<-start
			call := v.Call()
			for j := range call.Arguments {
				call.Arguments[j] = 'x'
			}
			call.ID = "caller-local"
			var methodError *MethodError
			if index%2 != 0 {
				methodError = &MethodError{Code: "internal_error"}
			}
			encoded, err := v.Marshal(map[string]any{"worker": index}, methodError)
			results <- outcome{index, encoded, err}
		}(i)
	}
	close(start)
	for i := 0; i < workers; i++ {
		result := <-results
		if result.err != nil {
			t.Fatal(result.err)
		}
		var response LegacyWireResponse
		if err := json.Unmarshal(result.encoded, &response); err != nil {
			t.Fatal(err)
		}
		if response.ID != "test" || response.Method != "getExternalProvider" {
			t.Fatalf("worker %d lost correlation: %s", result.index, result.encoded)
		}
		if result.index%2 != 0 {
			if response.Code != -1 || response.Data != "internal core error" {
				t.Fatalf("worker %d lost failure isolation: %s", result.index, result.encoded)
			}
		} else {
			want := `{"worker":` + strconv.Itoa(result.index) + `}`
			if response.Code != 0 || response.Data != want {
				t.Fatalf("worker %d lost result isolation: %s", result.index, result.encoded)
			}
		}
	}
	if got := string(v.Call().Arguments); got != `"provider"` {
		t.Fatalf("concurrent callers mutated invocation arguments: %q", got)
	}
}
