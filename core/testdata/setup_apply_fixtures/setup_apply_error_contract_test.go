//go:build setup_apply_contract_fixture

// Fixture-only: AST extraction and the bounded runner live in verification/restoration-refill-20261028/go-setup.
package core

import (
	"encoding/json"
	"errors"
	"fmt"
	"path/filepath"
	"reflect"
	"strings"
	"testing"

	"setupfixture.invalid/contract/boundaries/config"
	"setupfixture.invalid/contract/boundaries/constant"
	gcBoundary "setupfixture.invalid/contract/boundaries/gc"
	"setupfixture.invalid/contract/boundaries/hub"
)

var (
	loadConfig          func(string) (*config.Config, error)
	patchSelectGroup    func(map[string]string)
	updateListeners     func(*config.Config)
	reconcileGeoUpdater func()
	logError            func(string, ...any)
)

type applyContractEvent struct {
	boundary  string
	current   *config.Config
	nativeURL string
	storedURL string
	effective string
	locked    bool
}

type applyContractFixture struct {
	t           *testing.T
	previous    *config.Config
	primary     *config.Config
	fallback    *config.Config
	raw         *config.RawConfig
	primaryErr  error
	fallbackErr error
	events      []applyContractEvent
	applied     []*config.Config
	listened    []*config.Config
	selected    []map[string]string
	logs        []string
	logArgs     [][]any
	panicAt     string
	panicValue  any
	home        string
	priorURL    string
}

func newApplyContractFixture(t *testing.T) *applyContractFixture {
	t.Helper()
	if !configMu.TryLock() {
		t.Fatal("configMu was already held before the fixture")
	}
	configMu.Unlock()
	oldCurrent, oldURL, oldNative := currentConfig, testURL.Load(), constant.DefaultTestURL
	oldHome := constant.Path.HomeDir()
	oldLoad, oldSelect, oldListeners := loadConfig, patchSelectGroup, updateListeners
	oldUpdater, oldLog, oldGC := reconcileGeoUpdater, logError, gcBoundary.GC
	oldDefault, oldParse, oldApply := config.DefaultRawConfig, config.ParseRawConfig, hub.ApplyConfig
	f := &applyContractFixture{
		t: t, previous: &config.Config{FixtureID: "previous"},
		primary: &config.Config{FixtureID: "loaded"}, fallback: &config.Config{FixtureID: "fallback"},
		raw:      &config.RawConfig{FixtureID: "built-in-defaults"},
		home:     filepath.Join(oldHome, "space %s", "nested"),
		priorURL: "https://fixture.invalid/prior",
	}
	t.Cleanup(func() {
		currentConfig, constant.DefaultTestURL = oldCurrent, oldNative
		testURL.Store(oldURL)
		constant.SetHomeDir(oldHome)
		loadConfig, patchSelectGroup, updateListeners = oldLoad, oldSelect, oldListeners
		reconcileGeoUpdater, logError, gcBoundary.GC = oldUpdater, oldLog, oldGC
		config.DefaultRawConfig, config.ParseRawConfig, hub.ApplyConfig = oldDefault, oldParse, oldApply
	})
	currentConfig = f.previous
	constant.SetHomeDir(f.home)
	setTestURL(f.priorURL)
	gcBoundary.GC = func() { f.record("gc") }
	loadConfig = func(path string) (*config.Config, error) {
		f.record("load")
		if want := filepath.Join(f.home, "config.yaml"); path != want {
			t.Errorf("load path = %q, want %q", path, want)
		}
		return f.primary, f.primaryErr
	}
	logError = func(format string, args ...any) {
		f.record("log")
		f.logs = append(f.logs, fmt.Sprintf(format, args...))
		f.logArgs = append(f.logArgs, append([]any(nil), args...))
	}
	config.DefaultRawConfig = func() *config.RawConfig {
		f.record("default")
		return f.raw
	}
	config.ParseRawConfig = func(raw *config.RawConfig) (*config.Config, error) {
		f.record("parse-default")
		if raw != f.raw {
			t.Errorf("fallback raw = %p, want exact default token %p", raw, f.raw)
		}
		return f.fallback, f.fallbackErr
	}
	hub.ApplyConfig = func(cfg *config.Config) {
		f.record("apply")
		if currentConfig != cfg {
			t.Errorf("currentConfig = %p at apply, want incoming %p already published", currentConfig, cfg)
		}
		f.applied = append(f.applied, cfg)
	}
	patchSelectGroup = func(mapping map[string]string) {
		f.record("select")
		f.selected = append(f.selected, mapping)
	}
	updateListeners = func(cfg *config.Config) {
		f.record("listeners")
		f.listened = append(f.listened, cfg)
	}
	reconcileGeoUpdater = func() { f.record("updater") }
	return f
}

func (f *applyContractFixture) record(boundary string) {
	f.t.Helper()
	locked := !configMu.TryLock()
	if !locked {
		configMu.Unlock()
	}
	if want := boundary != "gc"; locked != want {
		f.t.Errorf("%s: configMu locked = %v, want %v", boundary, locked, want)
	}
	stored := "<nil>"
	if p := testURL.Load(); p != nil {
		stored = *p
	}
	f.events = append(f.events, applyContractEvent{
		boundary: boundary, current: currentConfig, nativeURL: constant.DefaultTestURL,
		storedURL: stored, effective: currentTestURL(), locked: locked,
	})
	if f.panicAt == boundary {
		panic(f.panicValue)
	}
}

func (f *applyContractFixture) assertOrder(want ...string) {
	f.t.Helper()
	got := make([]string, len(f.events))
	for i, event := range f.events {
		got[i] = event.boundary
	}
	if !reflect.DeepEqual(got, want) {
		f.t.Fatalf("boundary order = %v, want %v", got, want)
	}
}

func (f *applyContractFixture) assertUnlocked() {
	f.t.Helper()
	if !configMu.TryLock() {
		f.t.Fatal("configMu was not released on exit")
	}
	configMu.Unlock()
}

func (f *applyContractFixture) assertStateAtBoundaries(applied *config.Config, prior, effective string) {
	f.t.Helper()
	for _, event := range f.events {
		wantURL, wantCurrent := effective, f.previous
		if event.boundary == "gc" {
			wantURL = prior
		}
		switch event.boundary {
		case "apply", "select", "listeners", "updater":
			wantCurrent = applied
		}
		if event.nativeURL != wantURL || event.storedURL != wantURL || event.effective != wantURL {
			f.t.Errorf("%s URL native/stored/effective = %q/%q/%q, want %q", event.boundary,
				event.nativeURL, event.storedURL, event.effective, wantURL)
		}
		if event.current != wantCurrent {
			f.t.Errorf("%s currentConfig = %p, want %p", event.boundary, event.current, wantCurrent)
		}
	}
}

func (f *applyContractFixture) assertApplied(cfg *config.Config, selected map[string]string) {
	f.t.Helper()
	if currentConfig != cfg || len(f.applied) != 1 || f.applied[0] != cfg ||
		len(f.listened) != 1 || f.listened[0] != cfg {
		f.t.Fatalf("published/applied/listened = %p/%v/%v, want exact token %p once", currentConfig, f.applied, f.listened, cfg)
	}
	if len(f.selected) != 1 || !reflect.DeepEqual(f.selected[0], selected) {
		f.t.Fatalf("selected mappings = %v, want [%v]", f.selected, selected)
	}
	if selected != nil {
		f.selected[0]["fixture-alias-check"] = "same-map"
		if selected["fixture-alias-check"] != "same-map" {
			f.t.Error("selection received a copy rather than the caller's exact map")
		}
		delete(selected, "fixture-alias-check")
	}
}

func (f *applyContractFixture) assertPrimaryLog() {
	f.t.Helper()
	want := "config apply failed, falling back to the built-in default - no proxies will be available: " + f.primaryErr.Error()
	if len(f.logs) != 1 || f.logs[0] != want || len(f.logArgs) != 1 ||
		len(f.logArgs[0]) != 1 || f.logArgs[0][0] != f.primaryErr {
		f.t.Fatalf("fallback diagnostics = %q args=%v, want one exact original-error diagnostic %q", f.logs, f.logArgs, want)
	}
}

func TestSetupApplyContractSuccess(t *testing.T) {
	for _, nilMap := range []bool{false, true} {
		t.Run(fmt.Sprintf("nil-selected-map=%t", nilMap), func(t *testing.T) {
			f := newApplyContractFixture(t)
			selected := map[string]string{"GLOBAL": "DIRECT", "work": "node"}
			if nilMap {
				selected = nil
			}
			params := &SetupParams{TestURL: "https://fixture.invalid/success", SelectedMap: selected}
			if err := applyConfig(params); err != nil {
				t.Fatalf("applyConfig returned %v on successful load", err)
			}
			f.assertUnlocked()
			f.assertOrder("gc", "load", "apply", "select", "listeners", "updater")
			f.assertApplied(f.primary, selected)
			f.assertStateAtBoundaries(f.primary, f.priorURL, params.TestURL)
			if len(f.logs) != 0 {
				t.Fatalf("successful load logged fallback: %v", f.logs)
			}
		})
	}
}

func TestSetupApplyContractFallbackRetainsPrimaryError(t *testing.T) {
	for _, primaryToken := range []bool{false, true} {
		t.Run(fmt.Sprintf("partial-primary-token=%t", primaryToken), func(t *testing.T) {
			f := newApplyContractFixture(t)
			if !primaryToken {
				f.primary = nil
			}
			f.primaryErr = errors.New("configuration file " + filepath.Join(f.home, "config.yaml") + " is empty")
			params := &SetupParams{TestURL: "https://fixture.invalid/fallback", SelectedMap: map[string]string{"GLOBAL": "DIRECT"}}
			if got := applyConfig(params); got != f.primaryErr {
				t.Fatalf("fallback result = %v, want original error identity %v", got, f.primaryErr)
			}
			f.assertUnlocked()
			f.assertOrder("gc", "load", "log", "default", "parse-default", "apply", "select", "listeners", "updater")
			f.assertApplied(f.fallback, params.SelectedMap)
			f.assertStateAtBoundaries(f.fallback, f.priorURL, params.TestURL)
			f.assertPrimaryLog()
		})
	}
}

func TestSetupApplyContractBothParsersFail(t *testing.T) {
	for _, previousNil := range []bool{false, true} {
		for _, fallbackToken := range []bool{false, true} {
			t.Run(fmt.Sprintf("previous-nil=%t/partial-fallback-token=%t", previousNil, fallbackToken), func(t *testing.T) {
				f := newApplyContractFixture(t)
				if previousNil {
					f.previous, currentConfig = nil, nil
				}
				if !fallbackToken {
					f.fallback = nil
				}
				f.primaryErr, f.fallbackErr = errors.New("primary parser failed"), errors.New("default parser failed")
				params := &SetupParams{TestURL: "https://fixture.invalid/both-failed"}
				if got := applyConfig(params); got != f.primaryErr || errors.Is(got, f.fallbackErr) {
					t.Fatalf("both-fail result = %v, want original primary error, not fallback error", got)
				}
				f.assertUnlocked()
				f.assertOrder("gc", "load", "log", "default", "parse-default")
				f.assertStateAtBoundaries(nil, f.priorURL, params.TestURL)
				f.assertPrimaryLog()
				if currentConfig != f.previous || len(f.applied) != 0 || len(f.listened) != 0 || len(f.selected) != 0 {
					t.Fatalf("failed fallback replaced/applied state: current=%p previous=%p apply=%v listen=%v select=%v",
						currentConfig, f.previous, f.applied, f.listened, f.selected)
				}
			})
		}
	}
}

func TestSetupApplyContractDecodedURLBeforeParse(t *testing.T) {
	for _, outcome := range []string{"success", "fallback", "both-fail"} {
		for _, tc := range []struct {
			name, payload, decoded, effective string
		}{
			{"omitted", `{"selected-map":{"GLOBAL":"DIRECT"}}`, defaultTestURL, defaultTestURL},
			{"null", `{"test-url":null}`, defaultTestURL, defaultTestURL},
			{"empty", `{"test-url":""}`, "", "https://fixture.invalid/prior"},
			{"custom", `{"test-url":"https://fixture.invalid/custom"}`, "https://fixture.invalid/custom", "https://fixture.invalid/custom"},
			{"nonempty-exact", `{"test-url":" \tfixture://not-normalized\n"}`, " \tfixture://not-normalized\n", " \tfixture://not-normalized\n"},
		} {
			t.Run(outcome+"/"+tc.name, func(t *testing.T) {
				f := newApplyContractFixture(t)
				params := defaultSetupParams()
				if err := json.Unmarshal([]byte(tc.payload), params); err != nil {
					t.Fatal(err)
				}
				if params.TestURL != tc.decoded {
					t.Fatalf("decoded TestURL = %q, want %q", params.TestURL, tc.decoded)
				}
				wantCfg := f.primary
				if outcome != "success" {
					f.primaryErr = errors.New("decode fixture load failure")
					wantCfg = f.fallback
				}
				if outcome == "both-fail" {
					f.fallbackErr = errors.New("decode fixture fallback failure")
					wantCfg = f.previous
				}
				if got := applyConfig(params); got != f.primaryErr {
					t.Fatalf("result = %v, want %v", got, f.primaryErr)
				}
				f.assertUnlocked()
				f.assertStateAtBoundaries(wantCfg, f.priorURL, tc.effective)
				if currentConfig != wantCfg || constant.DefaultTestURL != tc.effective || currentTestURL() != tc.effective {
					t.Fatalf("final state current=%p/native=%q/effective=%q, want %p/%q", currentConfig, constant.DefaultTestURL, currentTestURL(), wantCfg, tc.effective)
				}
				if params.TestURL != tc.decoded {
					t.Fatal("apply changed decoded setup parameters")
				}
			})
		}
	}
}

func TestSetupApplyContractEmptyBeforeFirstSetup(t *testing.T) {
	f := newApplyContractFixture(t)
	testURL.Store(nil)
	constant.DefaultTestURL = defaultTestURL
	if err := applyConfig(&SetupParams{TestURL: ""}); err != nil {
		t.Fatal(err)
	}
	f.assertUnlocked()
	f.assertOrder("gc", "load", "apply", "select", "listeners", "updater")
	if testURL.Load() != nil || constant.DefaultTestURL != defaultTestURL || currentTestURL() != defaultTestURL {
		t.Fatal("empty first setup changed native startup URL or wrapper fallback storage")
	}
	for _, event := range f.events {
		if event.nativeURL != defaultTestURL || event.effective != defaultTestURL || event.storedURL != "<nil>" {
			t.Errorf("%s unexpectedly changed empty-first-setup URL state: %+v", event.boundary, event)
		}
	}
}

func TestSetupApplyContractLockCleanupOnBoundaryPanic(t *testing.T) {
	for _, stage := range []string{"gc", "load", "log", "default", "parse-default", "apply", "select", "listeners", "updater"} {
		t.Run(stage, func(t *testing.T) {
			f := newApplyContractFixture(t)
			f.primaryErr = errors.New("panic-fixture primary error")
			f.panicAt, f.panicValue = stage, &struct{ stage string }{stage}
			params := &SetupParams{TestURL: "https://fixture.invalid/panic"}
			var recovered any
			func() {
				defer func() { recovered = recover() }()
				_ = applyConfig(params)
			}()
			if recovered != f.panicValue {
				t.Fatalf("panic = %v, want exact boundary sentinel %v", recovered, f.panicValue)
			}
			f.assertUnlocked()
			all := []string{"gc", "load", "log", "default", "parse-default", "apply", "select", "listeners", "updater"}
			end := 0
			for all[end] != stage {
				end++
			}
			f.assertOrder(all[:end+1]...)
			wantCfg := f.previous
			if end >= 5 {
				wantCfg = f.fallback
			}
			if currentConfig != wantCfg {
				t.Fatalf("panic at %s published %p, want %p", stage, currentConfig, wantCfg)
			}
			wantURL := params.TestURL
			if stage == "gc" {
				wantURL = f.priorURL
			}
			if currentTestURL() != wantURL || constant.DefaultTestURL != wantURL {
				t.Fatalf("panic at %s URL = %q/%q, want %q", stage, currentTestURL(), constant.DefaultTestURL, wantURL)
			}
			f.panicAt, f.events, f.primaryErr, f.fallbackErr = "", nil, nil, nil
			if err := applyConfig(params); err != nil {
				t.Fatalf("second apply after panic returned %v", err)
			}
			f.assertUnlocked()
			f.assertOrder("gc", "load", "apply", "select", "listeners", "updater")
			if currentConfig != f.primary {
				t.Fatal("second apply after panic failed to replace the config")
			}
		})
	}
}

func TestSetupApplyContractNilParamsUnlocksWithoutParse(t *testing.T) {
	f := newApplyContractFixture(t)
	var recovered any
	func() {
		defer func() { recovered = recover() }()
		_ = applyConfig(nil)
	}()
	if recovered == nil || !strings.Contains(fmt.Sprint(recovered), "invalid memory address") {
		t.Fatalf("nil parameters panic = %v, want current-source nil dereference", recovered)
	}
	f.assertUnlocked()
	f.assertOrder("gc")
	if currentConfig != f.previous || currentTestURL() != f.priorURL {
		t.Fatal("nil parameters changed config or URL before panicking")
	}
}
