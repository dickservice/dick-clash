package main

import (
	"encoding/json"
	"testing"

	"github.com/metacubex/mihomo/component/dialer"
	"github.com/metacubex/mihomo/component/sniffer"
	"github.com/metacubex/mihomo/config"
	"github.com/metacubex/mihomo/tunnel"
)

// Tests are deliberately serial: updateConfig and mihomo runtime state are global.
func withUpdateFieldRuntime(t *testing.T, enabled bool) {
	t.Helper()
	previousInterface, previousSniffing := dialer.DefaultInterface.Load(), tunnel.IsSniffing()
	var previousDispatcher *sniffer.Dispatcher
	if currentConfig != nil && currentConfig.Sniffer != nil {
		var err error
		previousDispatcher, err = sniffer.NewDispatcher(currentConfig.Sniffer)
		if err != nil {
			t.Fatalf("restore dispatcher: %v", err)
		}
	}
	dispatcher, err := sniffer.NewDispatcher(&sniffer.Config{Enable: enabled})
	if err != nil {
		t.Fatal(err)
	}
	tunnel.UpdateSniffer(dispatcher)
	dialer.DefaultInterface.Store("before-test")
	t.Cleanup(func() {
		dialer.DefaultInterface.Store(previousInterface)
		tunnel.UpdateSniffer(previousDispatcher)
		tunnel.SetSniffing(previousSniffing)
	})
}

func TestUpdateConfigSniffingAndInterfaceFields(t *testing.T) {
	for _, tc := range []struct {
		name, payload, wantInterface string
		wantSniffing                 bool
	}{
		{"omitted", `{}`, "before-test", true},
		{"null", `{"sniffing":null,"interface-name":null}`, "before-test", true},
		{"disable and clear", `{"sniffing":false,"interface-name":""}`, "", false},
		{"enable and set", `{"sniffing":true,"interface-name":"test-iface"}`, "test-iface", true},
		{"sniffing only", `{"sniffing":false}`, "before-test", false},
		{"interface only", `{"interface-name":"test-iface"}`, "test-iface", true},
	} {
		t.Run(tc.name, func(t *testing.T) {
			withUpdateFieldRuntime(t, true)
			withCurrentConfig(t, &config.Config{
				General:    &config.General{Sniffing: true, Interface: "before-test"},
				Controller: &config.Controller{},
			})
			var params UpdateParams
			if err := json.Unmarshal([]byte(tc.payload), &params); err != nil {
				t.Fatal(err)
			}
			if message := handleUpdateConfig(&params); message != "" {
				t.Fatalf("handleUpdateConfig: %s", message)
			}
			if got := currentConfig.General.Sniffing; got != tc.wantSniffing {
				t.Errorf("General.Sniffing = %v, want %v", got, tc.wantSniffing)
			}
			if got := tunnel.IsSniffing(); got != tc.wantSniffing {
				t.Errorf("runtime sniffing = %v, want %v", got, tc.wantSniffing)
			}
			if got := currentConfig.General.Interface; got != tc.wantInterface {
				t.Errorf("General.Interface = %q, want %q", got, tc.wantInterface)
			}
			if got := dialer.DefaultInterface.Load(); got != tc.wantInterface {
				t.Errorf("runtime interface = %q, want %q", got, tc.wantInterface)
			}
		})
	}
}

func TestUpdateConfigSniffingDoesNotEnableDisabledDispatcher(t *testing.T) {
	withUpdateFieldRuntime(t, false)
	withCurrentConfig(t, &config.Config{General: &config.General{}, Controller: &config.Controller{}})
	enabled := true
	if err := updateConfig(&UpdateParams{Sniffing: &enabled}); err != nil {
		t.Fatal(err)
	}
	if !currentConfig.General.Sniffing {
		t.Error("requested General.Sniffing was not stored")
	}
	if tunnel.IsSniffing() {
		t.Error("runtime toggle enabled a disabled profile dispatcher")
	}
}

func TestUpdateConfigNewFieldsRejectUnappliedConfigWithoutRuntimeEffects(t *testing.T) {
	withUpdateFieldRuntime(t, true)
	withCurrentConfig(t, nil)
	disabled, iface := false, "must-not-apply"
	if err := updateConfig(&UpdateParams{Sniffing: &disabled, Interface: &iface}); err != errConfigNotApplied {
		t.Fatalf("error = %v, want errConfigNotApplied", err)
	}
	if !tunnel.IsSniffing() || dialer.DefaultInterface.Load() != "before-test" {
		t.Error("rejected update changed runtime state")
	}
}

func TestUpdateParamsNewFieldsRejectWrongJSONTypes(t *testing.T) {
	for _, payload := range []string{
		`{"sniffing":"true"}`, `{"sniffing":1}`, `{"sniffing":{}}`,
		`{"interface-name":false}`, `{"interface-name":42}`, `{"interface-name":[]}`,
	} {
		t.Run(payload, func(t *testing.T) {
			var params UpdateParams
			if err := json.Unmarshal([]byte(payload), &params); err == nil {
				t.Error("wrong-typed update field was silently accepted")
			}
		})
	}
}

func TestUpdateConfigNewFieldsRoundTrip(t *testing.T) {
	withUpdateFieldRuntime(t, true)
	withCurrentConfig(t, &config.Config{General: &config.General{Sniffing: true, Interface: "before-test"}, Controller: &config.Controller{}})
	for _, payload := range []string{
		`{"sniffing":false,"interface-name":"test-iface"}`,
		`{"sniffing":true,"interface-name":""}`,
	} {
		var params UpdateParams
		if err := json.Unmarshal([]byte(payload), &params); err != nil {
			t.Fatal(err)
		}
		if err := updateConfig(&params); err != nil {
			t.Fatal(err)
		}
		if tunnel.IsSniffing() != *params.Sniffing || currentConfig.General.Sniffing != *params.Sniffing ||
			dialer.DefaultInterface.Load() != *params.Interface || currentConfig.General.Interface != *params.Interface {
			t.Fatalf("round-trip update %s failed", payload)
		}
	}
}
