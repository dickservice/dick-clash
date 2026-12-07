package core

import (
	"context"
	"encoding/json"
	"strings"
	"testing"

	"github.com/metacubex/mihomo/adapter"
	"github.com/metacubex/mihomo/config"
	"github.com/metacubex/mihomo/constant"
)

func preserveSetupTestURL(t *testing.T) {
	t.Helper()
	previousDefault, previousStored := constant.DefaultTestURL, testURL.Load()
	t.Cleanup(func() {
		constant.DefaultTestURL = previousDefault
		testURL.Store(previousStored)
	})
}

func TestSetupSemanticsDecodedTestURL(t *testing.T) {
	preserveSetupTestURL(t)
	const custom = "https://example.test/probe"
	for _, tc := range []struct {
		name, payload, decoded, effective string
	}{
		{"omitted", `{"selected-map":{"GLOBAL":"DIRECT"}}`, defaultTestURL, defaultTestURL},
		{"null", `{"test-url":null}`, defaultTestURL, defaultTestURL},
		{"empty", `{"test-url":""}`, "", custom},
		{"custom", `{"test-url":"https://example.test/other"}`, "https://example.test/other", "https://example.test/other"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			setTestURL(custom)
			params := &legacySetupParams{TestURL: defaultTestURL}
			if err := json.Unmarshal([]byte(tc.payload), params); err != nil {
				t.Fatal(err)
			}
			if params.TestURL != tc.decoded {
				t.Fatalf("decoded URL = %q, want %q", params.TestURL, tc.decoded)
			}
			setTestURL(params.TestURL)
			if got := currentTestURL(); got != tc.effective {
				t.Errorf("effective URL = %q, want %q", got, tc.effective)
			}
			if constant.DefaultTestURL != tc.effective {
				t.Errorf("native URL = %q, want %q", constant.DefaultTestURL, tc.effective)
			}
		})
	}
}

func TestSetupSemanticsEmptyBeforeFirstSetup(t *testing.T) {
	preserveSetupTestURL(t)
	testURL.Store(nil)
	constant.DefaultTestURL = defaultTestURL
	setTestURL("")
	if got := currentTestURL(); got != defaultTestURL {
		t.Fatalf("effective URL = %q, want %q", got, defaultTestURL)
	}
	if constant.DefaultTestURL != defaultTestURL {
		t.Fatal("empty setup cleared the native startup URL")
	}
}

func TestSetupSemanticsEmptyPreservesInheritedHealthCheckURL(t *testing.T) {
	preserveSetupTestURL(t)
	const custom = "https://example.test/probe"
	const explicit = "https://example.test/group"
	setTestURL(custom)
	setTestURL("")
	raw := config.DefaultRawConfig()
	raw.ProxyGroup = []map[string]any{
		{"name": "inherited", "type": "url-test", "proxies": []string{"DIRECT"}},
		{"name": "explicit", "type": "url-test", "proxies": []string{"DIRECT"}, "url": explicit},
	}
	cfg, err := config.ParseRawConfig(raw)
	if err != nil {
		t.Fatal(err)
	}
	for _, provider := range cfg.Providers {
		if closer, ok := provider.(interface{ Close() error }); ok {
			t.Cleanup(func() { _ = closer.Close() })
		}
	}
	for name, want := range map[string]string{"inherited": custom, "explicit": explicit} {
		provider := cfg.Providers[name]
		if provider == nil {
			t.Fatalf("missing compatible provider %q", name)
		}
		if got := provider.HealthCheckURL(); got != want {
			t.Errorf("%s health-check URL = %q, want %q", name, got, want)
		}
	}
}

func TestSetupSemanticsNativeEmptyProbeIsNotAFallback(t *testing.T) {
	previousHook := adapter.UrlTestHook
	adapter.UrlTestHook = nil
	t.Cleanup(func() { adapter.UrlTestHook = previousHook })
	proxy := namedProxy("empty-probe")
	_, err := proxy.URLTest(context.Background(), "", anyDelayTestStatus)
	if err == nil || !strings.Contains(err.Error(), "scheme not Support") {
		t.Fatalf("empty native probe error = %v, want unsupported scheme before dialing", err)
	}
	if proxy.AliveForTestUrl("") {
		t.Fatal("empty native probe left proxy alive despite invalid probe input")
	}
}
