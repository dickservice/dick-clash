package main

import (
	"encoding/json"
	"os"
	"reflect"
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
	nested, _ := json.Marshal(SideLoadParams{ProviderName: "供应商🦞", Data: text})
	v, r := legacyTestDecode(t, "sideLoadExternalProvider", string(nested))
	if r != nil {
		t.Fatal(r)
	}
	var p SideLoadParams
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
func TestLegacyWireTypedRemainsUnchanged(t *testing.T) {
	call := MethodCall{ID: "t", Method: getTrafficMethod, Arguments: json.RawMessage(`false`)}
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
