//go:build setup_apply_concurrency_fixture

// Fixture-only: enable only in verification/restoration-refill-20261028/go-concurrency, never the real core package.
package main

import (
	"errors"
	"fmt"
	"path/filepath"
	"reflect"
	"runtime"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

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

const concurrencyDeadline = 3 * time.Second

type concurrencyGate struct {
	once sync.Once
	ch   chan struct{}
}

func newConcurrencyGate() *concurrencyGate { return &concurrencyGate{ch: make(chan struct{})} }
func (g *concurrencyGate) open()           { g.once.Do(func() { close(g.ch) }) }

type concurrencyBoundary struct {
	caller, stage       string
	cfg, published      *config.Config
	native, stored, url string
	path                string
	selected            map[string]string
	lockAvailable       bool
	release             *concurrencyGate
}

type concurrencyStart struct {
	caller string
	gid    string
	resume *concurrencyGate
}

type concurrencyResult struct {
	caller   string
	err      error
	panicked bool
	value    any
}

type concurrencyPlan struct {
	name, panicAt string
	stages        []string
	primaryErr    bool
	fallbackErr   bool
}

func concurrencyPlans() []concurrencyPlan {
	plans := []concurrencyPlan{
		{name: "success", stages: []string{"load", "apply", "select", "listeners", "updater"}},
		{name: "fallback-success", primaryErr: true, stages: []string{"load", "log", "default", "parse-default", "apply", "select", "listeners", "updater"}},
		{name: "double-parse-failure", primaryErr: true, fallbackErr: true, stages: []string{"load", "log", "default", "parse-default"}},
	}
	for _, stage := range []string{"load", "log", "default", "parse-default", "apply", "select", "listeners", "updater"} {
		all := plans[0].stages
		fallback := stage == "log" || stage == "default" || stage == "parse-default"
		if fallback {
			all = plans[1].stages
		}
		for i, at := range all {
			if at == stage {
				plans = append(plans, concurrencyPlan{name: "panic-" + stage, primaryErr: fallback, panicAt: stage, stages: append([]string(nil), all[:i+1]...)})
				break
			}
		}
	}
	return plans
}

type concurrencyFixture struct {
	t                                   *testing.T
	plan                                concurrencyPlan
	previous, first, fallback, second   *config.Config
	raw                                 *config.RawConfig
	primaryErr, fallbackErr             error
	panicValue                          *struct{ label string }
	paramsA, paramsB                    *SetupParams
	home                                string
	boundaries                          chan concurrencyBoundary
	starts                              chan concurrencyStart
	results                             chan concurrencyResult
	abort                               *concurrencyGate
	gcCount, loadCount, active, maxLive atomic.Int32
	finished                            atomic.Int32
	parkChecks                          int
	gatesMu                             sync.Mutex
	gates                               []*concurrencyGate
}

func newConcurrencyFixture(t *testing.T, plan concurrencyPlan) *concurrencyFixture {
	t.Helper()
	if !configMu.TryLock() {
		t.Fatal("FIXTURE_PRECONDITION: configMu is held")
	}
	configMu.Unlock()
	oldCurrent, oldNative, oldStored := currentConfig, constant.DefaultTestURL, testURL.Load()
	oldHome := constant.Path.HomeDir()
	oldLoad, oldSelect, oldListeners := loadConfig, patchSelectGroup, updateListeners
	oldUpdater, oldLog, oldGC := reconcileGeoUpdater, logError, gcBoundary.GC
	oldDefault, oldParse, oldApply := config.DefaultRawConfig, config.ParseRawConfig, hub.ApplyConfig
	f := &concurrencyFixture{
		t: t, plan: plan,
		previous: &config.Config{FixtureID: "previous"}, first: &config.Config{FixtureID: "A-primary"},
		fallback: &config.Config{FixtureID: "A-fallback"}, second: &config.Config{FixtureID: "B-primary"},
		raw:        &config.RawConfig{FixtureID: "default-token"},
		primaryErr: errors.New("A primary parser failed"), fallbackErr: errors.New("A fallback parser failed"),
		panicValue: &struct{ label string }{"A boundary panic"},
		paramsA:    &SetupParams{TestURL: "https://fixture.invalid/A", SelectedMap: map[string]string{"caller": "A"}},
		paramsB:    &SetupParams{TestURL: "https://fixture.invalid/B", SelectedMap: map[string]string{"caller": "B"}},
		home:       filepath.Join(oldHome, "concurrent space %s"),
		boundaries: make(chan concurrencyBoundary, 32), starts: make(chan concurrencyStart, 2),
		results: make(chan concurrencyResult, 2), abort: newConcurrencyGate(),
	}
	currentConfig = f.previous
	constant.SetHomeDir(f.home)
	setTestURL("https://fixture.invalid/before")
	t.Cleanup(func() {
		f.abort.open()
		f.gatesMu.Lock()
		for _, gate := range f.gates {
			gate.open()
		}
		f.gatesMu.Unlock()
		deadline := time.Now().Add(concurrencyDeadline)
		for f.finished.Load() < 2 && time.Now().Before(deadline) {
			runtime.Gosched()
		}
		if f.finished.Load() != 2 {
			t.Error("LIVENESS_TIMEOUT: caller did not terminate during cleanup; globals not restored while a call remains live")
			return
		}
		if !configMu.TryLock() {
			t.Error("MUTEX_RELEASE_ASSERTION: configMu remains held after both calls returned")
			return
		}
		currentConfig, constant.DefaultTestURL = oldCurrent, oldNative
		testURL.Store(oldStored)
		constant.SetHomeDir(oldHome)
		configMu.Unlock()
		loadConfig, patchSelectGroup, updateListeners = oldLoad, oldSelect, oldListeners
		reconcileGeoUpdater, logError, gcBoundary.GC = oldUpdater, oldLog, oldGC
		config.DefaultRawConfig, config.ParseRawConfig, hub.ApplyConfig = oldDefault, oldParse, oldApply
	})
	gcBoundary.GC = func() {
		n := f.gcCount.Add(1)
		caller := "A"
		if n == 2 {
			caller = "B"
		}
		buf := make([]byte, 4096)
		header := strings.Fields(string(buf[:runtime.Stack(buf, false)]))
		gate := f.gate()
		f.starts <- concurrencyStart{caller: caller, gid: header[1], resume: gate}
		f.wait(gate)
	}
	loadConfig = func(path string) (*config.Config, error) {
		caller := "A"
		cfg := f.first
		if f.loadCount.Add(1) == 2 {
			caller, cfg = "B", f.second
		}
		f.boundary(caller, "load", nil, path, nil)
		if caller == "A" && plan.primaryErr {
			return cfg, f.primaryErr
		}
		return cfg, nil
	}
	logError = func(format string, args ...any) {
		f.boundary("A", "log", nil, fmt.Sprintf(format, args...), nil)
	}
	config.DefaultRawConfig = func() *config.RawConfig {
		f.boundary("A", "default", nil, "", nil)
		return f.raw
	}
	config.ParseRawConfig = func(raw *config.RawConfig) (*config.Config, error) {
		if raw != f.raw {
			panic("FIXTURE_TOKEN: fallback did not receive the default token")
		}
		f.boundary("A", "parse-default", nil, "", nil)
		if plan.fallbackErr {
			return f.fallback, f.fallbackErr
		}
		return f.fallback, nil
	}
	hub.ApplyConfig = func(cfg *config.Config) { f.boundary(f.caller(cfg), "apply", cfg, "", nil) }
	patchSelectGroup = func(mapping map[string]string) { f.boundary(mapping["caller"], "select", nil, "", mapping) }
	updateListeners = func(cfg *config.Config) { f.boundary(f.caller(cfg), "listeners", cfg, "", nil) }
	reconcileGeoUpdater = func() { f.boundary(f.caller(currentConfig), "updater", nil, "", nil) }
	return f
}

func (f *concurrencyFixture) gate() *concurrencyGate {
	g := newConcurrencyGate()
	f.gatesMu.Lock()
	f.gates = append(f.gates, g)
	f.gatesMu.Unlock()
	return g
}

func (f *concurrencyFixture) wait(g *concurrencyGate) {
	select {
	case <-g.ch:
	case <-f.abort.ch:
	}
}

func (f *concurrencyFixture) caller(cfg *config.Config) string {
	if cfg == f.second {
		return "B"
	}
	return "A"
}

func (f *concurrencyFixture) boundary(caller, stage string, cfg *config.Config, path string, mapping map[string]string) {
	n := f.active.Add(1)
	defer f.active.Add(-1)
	for old := f.maxLive.Load(); n > old && !f.maxLive.CompareAndSwap(old, n); old = f.maxLive.Load() {
	}
	available := configMu.TryLock()
	if available {
		configMu.Unlock()
	}
	stored := "<nil>"
	if p := testURL.Load(); p != nil {
		stored = *p
	}
	gate := f.gate()
	f.boundaries <- concurrencyBoundary{
		caller: caller, stage: stage, cfg: cfg, published: currentConfig,
		native: constant.DefaultTestURL, stored: stored, url: currentTestURL(), path: path,
		selected: mapping, lockAvailable: available, release: gate,
	}
	f.wait(gate)
	if caller == "A" && f.plan.panicAt == stage {
		panic(f.panicValue)
	}
}

func (f *concurrencyFixture) launch(caller string, params *SetupParams) {
	go func() {
		result := concurrencyResult{caller: caller, panicked: true}
		defer func() {
			result.value = recover()
			f.results <- result
			f.finished.Add(1)
		}()
		result.err = applyConfig(params)
		result.panicked = false
	}()
}

func (f *concurrencyFixture) start(want string) concurrencyStart {
	f.t.Helper()
	select {
	case start := <-f.starts:
		if start.caller != want {
			f.t.Fatalf("GC_START_ASSERTION: caller = %s, want %s", start.caller, want)
		}
		return start
	case <-time.After(concurrencyDeadline):
		f.t.Fatalf("LIVENESS_TIMEOUT: caller %s did not enter GC-before-lock", want)
		return concurrencyStart{}
	}
}

func (f *concurrencyFixture) next(wantCaller, wantStage string, prior *config.Config) concurrencyBoundary {
	f.t.Helper()
	select {
	case event := <-f.boundaries:
		if event.caller != wantCaller || event.stage != wantStage {
			f.t.Fatalf("TRANSACTION_ORDER_ASSERTION: got %s/%s, want %s/%s", event.caller, event.stage, wantCaller, wantStage)
		}
		if event.lockAvailable {
			f.t.Errorf("TRANSACTION_LOCK_ASSERTION: mutex available at %s/%s", event.caller, event.stage)
		}
		params, applied := f.paramsA, f.first
		if wantCaller == "B" {
			params, applied = f.paramsB, f.second
		} else if f.plan.primaryErr {
			applied = f.fallback
		}
		published := prior
		if wantStage == "apply" || wantStage == "select" || wantStage == "listeners" || wantStage == "updater" {
			published = applied
		}
		if event.native != params.TestURL || event.stored != params.TestURL || event.url != params.TestURL {
			f.t.Errorf("TRANSACTION_URL_ASSERTION: %s/%s native/stored/effective = %q/%q/%q, want %q", wantCaller, wantStage, event.native, event.stored, event.url, params.TestURL)
		}
		if event.published != published {
			f.t.Errorf("TRANSACTION_PUBLICATION_ASSERTION: %s/%s currentConfig = %p, want %p", wantCaller, wantStage, event.published, published)
		}
		if (wantStage == "apply" || wantStage == "listeners") && event.cfg != applied {
			f.t.Errorf("TRANSACTION_TOKEN_ASSERTION: %s/%s cfg = %p, want %p", wantCaller, wantStage, event.cfg, applied)
		}
		if wantStage == "load" && event.path != filepath.Join(f.home, "config.yaml") {
			f.t.Errorf("TRANSACTION_PATH_ASSERTION: %q", event.path)
		}
		if wantStage == "select" && !reflect.DeepEqual(event.selected, params.SelectedMap) {
			f.t.Errorf("TRANSACTION_SELECTION_ASSERTION: %v, want %v", event.selected, params.SelectedMap)
		}
		if wantStage == "log" && !strings.HasSuffix(event.path, f.primaryErr.Error()) {
			f.t.Errorf("TRANSACTION_ERROR_ASSERTION: log %q lost primary error", event.path)
		}
		return event
	case <-time.After(concurrencyDeadline):
		f.t.Fatalf("LIVENESS_TIMEOUT: missing %s/%s boundary", wantCaller, wantStage)
		return concurrencyBoundary{}
	}
}

func concurrencyMutexWait(stack []byte, gid string) bool {
	for _, block := range strings.Split(string(stack), "\n\n") {
		if !strings.HasPrefix(block, "goroutine "+gid+" [sync.Mutex.Lock") {
			continue
		}
		return strings.Contains(block, "sync.(*Mutex).Lock(") && strings.Contains(block, ".applyConfig(")
	}
	return false
}

func (f *concurrencyFixture) parked(start concurrencyStart, stage string) {
	f.t.Helper()
	deadline := time.Now().Add(concurrencyDeadline)
	buf := make([]byte, 128*1024)
	for {
		select {
		case event := <-f.boundaries:
			event.release.open()
			f.t.Fatalf("CONCURRENT_ENTRY_ASSERTION: %s/%s entered while A/%s boundary was held", event.caller, event.stage, stage)
		case result := <-f.results:
			f.t.Fatalf("CONCURRENT_EXIT_ASSERTION: %s returned while A/%s boundary was held: %+v", result.caller, stage, result)
		default:
		}
		if concurrencyMutexWait(buf[:runtime.Stack(buf, true)], start.gid) {
			f.parkChecks++
			return
		}
		if time.Now().After(deadline) {
			f.t.Fatalf("SCHEDULING_TIMEOUT: B was not observed parked at the real applyConfig mutex while A/%s held; not an assertion proof\n%s", stage, buf[:runtime.Stack(buf, true)])
		}
		runtime.Gosched()
	}
}

func (f *concurrencyFixture) result(want string) concurrencyResult {
	f.t.Helper()
	select {
	case result := <-f.results:
		if result.caller != want {
			f.t.Fatalf("RESULT_ASSERTION: caller = %s, want %s", result.caller, want)
		}
		return result
	case <-time.After(concurrencyDeadline):
		f.t.Fatalf("LIVENESS_TIMEOUT: caller %s did not return; not an assertion proof", want)
		return concurrencyResult{}
	}
}

func (f *concurrencyFixture) assertHeldState(cfg *config.Config) {
	f.t.Helper()
	if constant.DefaultTestURL != f.paramsA.TestURL || currentTestURL() != f.paramsA.TestURL || currentConfig != cfg {
		f.t.Errorf("CONCURRENT_STATE_ASSERTION: B changed A's URL/publication while A was held")
	}
	if f.maxLive.Load() != 1 {
		f.t.Errorf("CONCURRENT_OVERLAP_ASSERTION: %d resource callbacks simultaneously active", f.maxLive.Load())
	}
}

func runConcurrencyPlan(t *testing.T, plan concurrencyPlan) {
	t.Helper()
	f := newConcurrencyFixture(t, plan)
	f.launch("A", f.paramsA)
	a := f.start("A")
	a.resume.open()
	held := f.next("A", "load", f.previous)
	f.launch("B", f.paramsB)
	b := f.start("B")
	f.assertHeldState(f.previous)
	b.resume.open()
	for i, stage := range plan.stages {
		if i > 0 {
			held = f.next("A", stage, f.previous)
		}
		f.parked(b, stage)
		f.assertHeldState(held.published)
		held.release.open()
	}
	aResult := f.result("A")
	if plan.panicAt != "" {
		if !aResult.panicked || aResult.value != f.panicValue {
			t.Errorf("PANIC_ASSERTION: first call = %+v, want exact injected sentinel", aResult)
		}
	} else {
		var want error
		if plan.primaryErr {
			want = f.primaryErr
		}
		if aResult.panicked || aResult.err != want {
			t.Errorf("PRIMARY_ERROR_ASSERTION: first call = %+v, want same error %v", aResult, want)
		}
	}
	prior := f.previous
	for _, stage := range plan.stages {
		if stage == "apply" {
			prior = f.first
			if plan.primaryErr {
				prior = f.fallback
			}
		}
	}
	for _, stage := range []string{"load", "apply", "select", "listeners", "updater"} {
		event := f.next("B", stage, prior)
		event.release.open()
	}
	if result := f.result("B"); result.panicked || result.err != nil {
		t.Errorf("SECOND_PROGRESS_ASSERTION: second call = %+v, want success", result)
	}
	if !configMu.TryLock() {
		t.Error("MUTEX_RELEASE_ASSERTION: mutex not reusable after both concurrent calls")
	} else {
		if currentConfig != f.second || constant.DefaultTestURL != f.paramsB.TestURL || currentTestURL() != f.paramsB.TestURL {
			t.Error("FINAL_STATE_ASSERTION: second call did not publish its own URL/config")
		}
		configMu.Unlock()
	}
	if f.gcCount.Load() != 2 || f.loadCount.Load() != 2 || f.maxLive.Load() != 1 || f.active.Load() != 0 || f.parkChecks != len(plan.stages) {
		t.Errorf("CALL_COUNT_ASSERTION: GC=%d load=%d maximum-active=%d active=%d parked-observations=%d", f.gcCount.Load(), f.loadCount.Load(), f.maxLive.Load(), f.active.Load(), f.parkChecks)
	}
	t.Logf("synchronized: B GC ran during A/load; B parked at real mutex for A stages=%v; first panic=%t error=%v; B completed five stages; mutex reusable", plan.stages, aResult.panicked, aResult.err)
}

func TestSetupApplyConcurrencyTransaction(t *testing.T) {
	for _, plan := range concurrencyPlans() {
		t.Run(plan.name, func(t *testing.T) { runConcurrencyPlan(t, plan) })
	}
}

func TestSetupApplyConcurrencyBoundedStress(t *testing.T) {
	for round := 0; round < 4; round++ {
		for _, plan := range concurrencyPlans()[:3] {
			t.Run(strconv.Itoa(round)+"/"+plan.name, func(t *testing.T) { runConcurrencyPlan(t, plan) })
		}
	}
}
