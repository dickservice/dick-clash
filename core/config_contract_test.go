package core

import (
	"encoding/json"
	"fmt"
	"net/netip"
	"os"
	"reflect"
	"sort"
	"strings"
	"testing"
	"time"

	"github.com/metacubex/mihomo/adapter/provider"
	"github.com/metacubex/mihomo/component/geodata"
	"github.com/metacubex/mihomo/component/resource"
	"github.com/metacubex/mihomo/config"
	C "github.com/metacubex/mihomo/constant"
)

// Source-derived historical candidate, not an original APK runtime golden.
// The compact fixture stores one complete default and raw-case leaf patches,
// rather than eight redundant full snapshots. See reports/core-config-contract-20261008.md.
type configContractFixture struct {
	Defaults map[string]any `json:"defaults"`
	RawCases map[string]struct {
		Input string         `json:"input"`
		Error string         `json:"error"`
		Patch map[string]any `json:"patch"`
	} `json:"rawCases"`
	Subscriptions map[string]any `json:"subscriptions"`
	StackEnums    map[string]any `json:"stackEnums"`
	Metadata      map[string]any `json:"metadata"`
}

func configContractLoad(t *testing.T) configContractFixture {
	t.Helper()
	b, err := os.ReadFile("testdata/config-historical-contract.json")
	if err != nil {
		t.Fatal(err)
	}
	var f configContractFixture
	if err := json.Unmarshal(b, &f); err != nil {
		t.Fatal(err)
	}
	return f
}
func configContractJSON(t *testing.T, v any) any {
	t.Helper()
	b, err := json.Marshal(v)
	if err != nil {
		t.Fatal(err)
	}
	var got any
	if err := json.Unmarshal(b, &got); err != nil {
		t.Fatal(err)
	}

	return got
}
func configContractEqual(t *testing.T, got, want any) {
	t.Helper()
	if !reflect.DeepEqual(got, want) {
		g, _ := json.MarshalIndent(got, "", "  ")
		w, _ := json.MarshalIndent(want, "", "  ")
		t.Errorf("contract mismatch\ngot: %s\nwant: %s", g, w)
	}
}
func configContractClone(t *testing.T, m map[string]any) map[string]any {
	return configContractJSON(t, m).(map[string]any)
}
func configContractPatch(m map[string]any, path string, value any) {
	parts := strings.Split(strings.TrimPrefix(path, "/"), "/")
	for _, p := range parts[:len(parts)-1] {
		m = m[p].(map[string]any)
	}
	m[parts[len(parts)-1]] = value
}

// These are the ENTIRE raw schema allowlists. Renames must preserve the value,
// remove the old key, and introduce exactly the new key. Additions must have the
// recorded value before removal; arbitrary extra fields still fail the comparison.
func configContractHistoricalView(t *testing.T, got map[string]any, routes bool) map[string]any {
	t.Helper()
	renames := map[string]string{
		"/tun/auto-detect-interface":        "AutoDetectInterface",
		"/experimental/fingerprints":        "Fingerprints",
		"/experimental/quic-go-disable-gso": "QUICGoDisableGSO",
		"/experimental/quic-go-disable-ecn": "QUICGoDisableECN",
		"/experimental/dialer-ip4p-convert": "IP4PEnable",
	}
	for path, old := range renames {
		parts := strings.Split(strings.TrimPrefix(path, "/"), "/")
		parent := got[parts[0]].(map[string]any)
		key := parts[1]
		v, ok := parent[key]
		if !ok {
			t.Fatalf("missing canonical key %s", path)
		}
		if _, ok := parent[old]; ok {
			t.Fatalf("legacy key unexpectedly emitted: %s", old)
		}
		delete(parent, key)
		parent[old] = v
	}
	additions := map[string]any{"/external-controller-routing-mark": float64(0), "/dns/fallback-lazy-query": false, "/dns/listen-routing-mark": float64(0), "/tun/processors-per-channel": float64(1), "/tun/dns-mode": ""}
	if routes {
		additions["/tun/icmp-timeout"] = float64(17)
	}
	for path, want := range additions {
		parts := strings.Split(strings.TrimPrefix(path, "/"), "/")
		parent := got
		for _, p := range parts[:len(parts)-1] {
			parent = parent[p].(map[string]any)
		}
		key := parts[len(parts)-1]
		v, ok := parent[key]
		if !ok {
			t.Fatalf("missing allowed addition %s", path)
		}
		configContractEqual(t, v, want)
		delete(parent, key)
	}
	if tun := got["tun"].(map[string]any); tun["stack"] == "Mips" {
		tun["stack"] = "gVisor"
	}
	dns := got["dns"].(map[string]any)
	if filter, ok := dns["fake-ip-filter"].([]any); ok {
		for i, v := range filter {
			if name, ok := v.(string); ok {
				filter[i] = strings.ReplaceAll(name, "msftncsi", "msftnsci")
			}
		}
	}
	return got
}
func configContractRuntimeDefaults(want map[string]any) {
	// These two defaults depend on process/linker state, not the historical APK.
	// Do not erase their keys: assert today's actual constructor contract instead.
	want["global-ua"] = "clash.meta/" + C.Version
	want["geodata-mode"] = geodata.GeodataMode()
}
func TestConfigContractConstructor(t *testing.T) {
	f := configContractLoad(t)
	want := configContractClone(t, f.Defaults)
	configContractRuntimeDefaults(want)
	got := configContractJSON(t, config.DefaultRawConfig()).(map[string]any)
	configContractEqual(t, configContractHistoricalView(t, got, false), want)
}
func TestConfigContractRawDecode(t *testing.T) {
	f := configContractLoad(t)
	names := make([]string, 0, len(f.RawCases))
	for n := range f.RawCases {
		names = append(names, n)
	}
	sort.Strings(names)
	for _, name := range names {
		tc := f.RawCases[name]
		t.Run(name, func(t *testing.T) {
			// UnmarshalRawConfig is constructor + plaintext AGE pass-through + YAML only.
			// NEVER call ParseRawConfig here: it can load GEO/provider resources.
			raw, err := config.UnmarshalRawConfig([]byte(tc.Input))
			if tc.Error != "" {
				if err == nil {
					t.Fatal("expected raw decode error")
				}
				configContractEqual(t, err.Error(), tc.Error)
				return
			}
			if err != nil {
				t.Fatal(err)
			}
			want := configContractClone(t, f.Defaults)
			for path, v := range tc.Patch {
				configContractPatch(want, path, v)
			}
			configContractRuntimeDefaults(want)
			got := configContractJSON(t, raw).(map[string]any)
			configContractEqual(t, configContractHistoricalView(t, got, name == "routes"), want)
		})
	}
}
func TestConfigContractSubscriptions(t *testing.T) {
	f := configContractLoad(t)
	for header, want := range f.Subscriptions {
		t.Run(header, func(t *testing.T) {
			got := provider.NewSubscriptionInfo(header)
			if got == nil {
				t.Fatal("even an empty header must return nonnil SubscriptionInfo")
			}
			configContractEqual(t, configContractJSON(t, got), want)
		})
	}
}
func TestConfigContractStackEnums(t *testing.T) {
	f := configContractLoad(t)
	for input, want := range f.StackEnums {
		t.Run(input, func(t *testing.T) {
			var stack C.TUNStack
			err := stack.UnmarshalText([]byte(input))
			configContractEqual(t, configContractJSON(t, map[string]any{"value": stack, "error": fmt.Sprint(err)}), want)
		})
	}
}
func TestConfigContractMetadata(t *testing.T) {
	f := configContractLoad(t)
	t.Run("zero", func(t *testing.T) {
		want := configContractClone(t, f.Metadata)
		want["rematchName"] = ""
		configContractEqual(t, configContractJSON(t, C.Metadata{}), want)
	})
	t.Run("populated", func(t *testing.T) {
		m := C.Metadata{NetWork: C.UDP, Type: C.VMESS, SrcIP: netip.MustParseAddr("192.0.2.1"), DstIP: netip.MustParseAddr("2001:db8::1"), SrcPort: 12345, DstPort: 443, InPort: 7890, SrcGeoIP: []string{}, DstGeoIP: []string{"ZZ"}, Host: "example.test", RematchName: "fixture"}
		want := configContractClone(t, f.Metadata)
		for k, v := range map[string]any{"network": "udp", "type": "Vmess", "sourceIP": "192.0.2.1", "destinationIP": "2001:db8::1", "sourcePort": "12345", "destinationPort": "443", "inboundPort": "7890", "sourceGeoIP": []any{}, "destinationGeoIP": []any{"ZZ"}, "host": "example.test", "rematchName": "fixture"} {
			want[k] = v
		}
		configContractEqual(t, configContractJSON(t, m), want)
	})
	// Existing type wire names stay stable despite numeric enum insertions.
	for typ, name := range map[C.Type]string{C.HTTP: "HTTP", C.HTTPS: "HTTPS", C.SOCKS4: "Socks4", C.SOCKS5: "Socks5", C.SHADOWSOCKS: "ShadowSocks", C.VMESS: "Vmess", C.VLESS: "Vless", C.REDIR: "Redir", C.TPROXY: "TProxy", C.TROJAN: "Trojan", C.TUNNEL: "Tunnel", C.TUN: "Tun", C.TUIC: "Tuic", C.HYSTERIA2: "Hysteria2", C.ANYTLS: "AnyTLS", C.MIERU: "Mieru", C.SUDOKU: "Sudoku", C.TRUSTTUNNEL: "TrustTunnel", C.INNER: "Inner"} {
		t.Run("type-"+name, func(t *testing.T) { configContractEqual(t, configContractJSON(t, typ), name) })
	}
}

func configContractTime(t *testing.T, s string) {
	t.Helper()
	if _, err := time.Parse(time.RFC3339Nano, s); err != nil {
		t.Fatalf("provider time %q: %v", s, err)
	}
}

func TestConfigContractProviderRealEnvelope(t *testing.T) {
	// Public constructors and real MarshalJSON, not a copied providerForApi.
	// No Initial/Update/HealthCheck calls. FileVehicle is never read or written.
	t.Run("proxy-set-zero-time", func(t *testing.T) {
		hc := provider.NewHealthCheck(nil, "", 0, 0, true, nil)
		parser := func([]byte) ([]C.Proxy, error) {
			t.Fatal("parser must not run without payload or Initial")
			return nil, nil
		}
		p, err := provider.NewProxySetProvider("fixture", 0, nil, parser, resource.NewFileVehicle("config-contract-never-read"), hc)
		if err != nil {
			t.Fatal(err)
		}
		t.Cleanup(func() { _ = p.Close() })
		configContractEqual(t, configContractJSON(t, p), map[string]any{"name": "fixture", "type": "Proxy", "vehicleType": "File", "proxies": []any{}, "testUrl": "", "expectedStatus": "*", "updatedAt": "0001-01-01T00:00:00Z"})
	})
	for _, empty := range []bool{false, true} {
		t.Run(fmt.Sprintf("inline-empty-%t", empty), func(t *testing.T) {
			var proxies []C.Proxy
			if empty {
				proxies = []C.Proxy{}
			}
			hc := provider.NewHealthCheck(nil, "", 0, 0, true, nil)
			p, err := provider.NewInlineProvider("fixture", nil, func([]byte) ([]C.Proxy, error) { return proxies, nil }, hc)
			if err != nil {
				t.Fatal(err)
			}
			t.Cleanup(func() { _ = p.Close() })
			got := configContractJSON(t, p).(map[string]any)
			// Inline constructor time is not deterministic; compare the actual public time
			// encoding grammar separately, and lock every other envelope field.
			s, ok := got["updatedAt"].(string)
			if !ok {
				t.Fatal("updatedAt missing/string drift")
			}
			if s == "0001-01-01T00:00:00Z" {
				t.Fatal("inline constructor did not set time")
			}
			configContractTime(t, s)
			delete(got, "updatedAt")
			var wantProxies any
			if empty {
				wantProxies = []any{}
			}
			configContractEqual(t, got, map[string]any{"name": "fixture", "type": "Proxy", "vehicleType": "Inline", "proxies": wantProxies, "testUrl": "", "expectedStatus": "*"})
		})
	}
}
