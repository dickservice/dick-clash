//go:build !cgo

package core

import (
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/metacubex/mihomo/component/geodata"
	"github.com/metacubex/mihomo/component/geodata/router"
	C "github.com/metacubex/mihomo/constant"
	"google.golang.org/protobuf/proto"
)

func geoTestHome(t *testing.T) string {
	t.Helper()
	old := C.Path.HomeDir()
	home := t.TempDir()
	C.SetHomeDir(home)
	t.Cleanup(func() { C.SetHomeDir(old) })
	return home
}

func TestGeoDecodeRequest(t *testing.T) {
	for _, raw := range []string{`"MMDB"`, `  "MMDB"  `, `{"geo-type":"MMDB","geo-name":"custom.mmdb"}`} {
		req, err := decodeGeoUpdateRequest(json.RawMessage(raw))
		if err != nil || req.GeoType != "MMDB" {
			t.Fatalf("%s: %+v %v", raw, req, err)
		}
	}
	for _, raw := range []string{"", "null", "false", "3", "[]", `{}`, `{"geo-type":"MMDB"}`, `{"geo-type":"MMDB","geo-name":""}`, `{"geo-type":3,"geo-name":"x.mmdb"}`, `{"geo-type":"MMDB","geo-name":"x.mmdb","path":"x"}`, `{"geo-type":"MMDB","geo-name":"x.mmdb"} {}`} {
		if _, err := decodeGeoUpdateRequest(json.RawMessage(raw)); err == nil {
			t.Errorf("accepted %q", raw)
		}
	}
}

func TestGeoTargetValidation(t *testing.T) {
	home := geoTestHome(t)
	for _, tc := range []GeoUpdateRequest{{"MMDB", "custom.mmdb"}, {"MMDB", "GeoIP.metadb"}, {"ASN", "custom.mmdb"}, {"GEOIP", "GeoIP.dat"}, {"GEOSITE", "custom.DAT"}} {
		path, err := geoResourcePath(tc.GeoType, tc.GeoName)
		if err != nil || path != filepath.Join(home, tc.GeoName) {
			t.Errorf("%+v: %q %v", tc, path, err)
		}
	}
	for _, name := range []string{"", ".", "..", "../x.mmdb", "/x.mmdb", `x\y.mmdb`, "C:x.mmdb", " x.mmdb", "x.mmdb ", ".x.mmdb", "x\x00.mmdb", "x\n.mmdb", "x.yaml", "ASN.mmdb", "cache.db"} {
		if _, err := geoResourcePath("MMDB", name); err == nil {
			t.Errorf("accepted %q", name)
		}
	}
	if _, err := geoResourcePath("GEOIP", "GeoSite.dat"); err == nil {
		t.Error("cross-format target accepted")
	}
	outside := filepath.Join(t.TempDir(), "outside.mmdb")
	if err := os.WriteFile(outside, []byte("untouched"), 0600); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(outside, filepath.Join(home, "link.mmdb")); err != nil {
		t.Fatal(err)
	}
	if _, err := geoResourcePath("MMDB", "link.mmdb"); err == nil {
		t.Error("symlink accepted")
	}
	if err := os.Mkdir(filepath.Join(home, "dir.mmdb"), 0700); err != nil {
		t.Fatal(err)
	}
	if _, err := geoResourcePath("MMDB", "dir.mmdb"); err == nil {
		t.Error("directory accepted")
	}
}

func TestGeoCompletionAndConcurrency(t *testing.T) {
	home := geoTestHome(t)
	oldNamed, oldUpdates := namedGeoUpdater, geoResources
	defer func() { namedGeoUpdater, geoResources = oldNamed, oldUpdates }()
	for _, named := range []bool{false, true} {
		for _, updateErr := range []error{nil, errors.New("fake update failed")} {
			entered, finish, done := make(chan struct{}), make(chan struct{}), make(chan string, 1)
			fake := func() error { close(entered); <-finish; return updateErr }
			geoResources = map[string]geoResource{"MMDB": {update: fake}}
			namedGeoUpdater = func(typ, path string) error {
				if typ != "MMDB" || path != filepath.Join(home, "custom.mmdb") {
					t.Errorf("unexpected named target %s %s", typ, path)
				}
				return fake()
			}
			req := GeoUpdateRequest{GeoType: "MMDB"}
			if named {
				req.GeoName = "custom.mmdb"
			}
			go func() { done <- handleGeoUpdate(req) }()
			select {
			case <-entered:
			case <-time.After(time.Second):
				t.Fatal("updater did not start")
			}
			select {
			case result := <-done:
				t.Fatalf("completed early: %q", result)
			default:
			}
			if result := handleLegacyUpdateGeoData("MMDB"); !strings.Contains(result, "already in progress") {
				t.Errorf("duplicate: %q", result)
			}
			// The hook must not release a claim owned by this manual request.
			claimUpdateAs(geoUpdateScope+"MMDB", true)
			releaseHookUpdate(geoUpdateScope + "MMDB")
			if claimGeoUpdate("MMDB") {
				releaseGeoUpdate("MMDB")
				t.Error("hook released manual claim")
			}
			close(finish)
			select {
			case result := <-done:
				want := ""
				if updateErr != nil {
					want = updateErr.Error()
				}
				if result != want {
					t.Errorf("completion = %q, want %q", result, want)
				}
			case <-time.After(time.Second):
				t.Fatal("completion not returned")
			}
			if !claimGeoUpdate("MMDB") {
				t.Error("claim not released")
			} else {
				releaseGeoUpdate("MMDB")
			}
		}
	}
	if result := handleLegacyUpdateGeoData("unknown"); !strings.Contains(result, "unknown geo resource") {
		t.Errorf("unknown: %q", result)
	}
	if result := handleGeoUpdate(GeoUpdateRequest{"MMDB", "../x.mmdb"}); !strings.Contains(result, "invalid geo filename") {
		t.Errorf("invalid target: %q", result)
	}
}

func TestGeoMethodWaitsForCompletion(t *testing.T) {
	for _, arguments := range []string{`"MMDB"`, `{"geo-type":"MMDB","geo-name":"custom.mmdb"}`} {
		t.Run(arguments, func(t *testing.T) {
			geoTestHome(t)
			oldNamed := namedGeoUpdater
			defer func() { namedGeoUpdater = oldNamed }()
			old := geoResources
			defer func() { geoResources = old }()
			entered, finish := make(chan struct{}), make(chan struct{})
			geoResources = map[string]geoResource{"MMDB": {update: func() error { close(entered); <-finish; return errors.New("download failed") }}}
			namedGeoUpdater = func(string, string) error { return geoResources["MMDB"].update() }
			frames := captureFrames(t, func() {
				response := newMethodResponse("geo-request", nil)
				handleGeoMethod(&MethodCall{Arguments: json.RawMessage(arguments)}, response)
				select {
				case <-entered:
				case <-time.After(time.Second):
					t.Fatal("handler never entered updater")
				}
				if response.sent.Load() {
					t.Error("response sent before updater completion")
				}
				close(finish)
				// Taking the same guard after completion also synchronizes fake updater cleanup.
				deadline := time.Now().Add(time.Second)
				for time.Now().Before(deadline) {
					updateClaims.Lock()
					_, active := updateClaims.fromHook[geoUpdateScope+"MMDB"]
					updateClaims.Unlock()
					if !active && response.sent.Load() {
						time.Sleep(10 * time.Millisecond)
						return
					}
					time.Sleep(time.Millisecond)
				}
				t.Fatal("response never completed")
			})
			if len(frames) != 1 {
				t.Fatalf("got %d frames, want one", len(frames))
			}
			var response MethodResponse
			if err := json.Unmarshal(frames[0], &response); err != nil {
				t.Fatal(err)
			}
			if response.ID != "geo-request" || response.Error != nil || response.Result != "download failed" {
				t.Fatalf("response: %+v", response)
			}
		})
	}
}

func TestGeoAtomicReplacementAndValidation(t *testing.T) {
	home := geoTestHome(t)
	target := filepath.Join(home, "custom.dat")
	if err := os.WriteFile(target, []byte("old"), 0600); err != nil {
		t.Fatal(err)
	}
	if err := replaceGeoResource(target, []byte("new")); err != nil {
		t.Fatal(err)
	}
	data, err := os.ReadFile(target)
	if err != nil || string(data) != "new" {
		t.Fatalf("replacement: %q %v", data, err)
	}
	for _, typ := range []string{"MMDB", "ASN", "GEOIP", "GEOSITE"} {
		if validateGeoResource(typ, nil) == nil || validateGeoResource(typ, []byte("invalid")) == nil {
			t.Errorf("invalid %s accepted", typ)
		}
	}
	outside := filepath.Join(t.TempDir(), "untouched.dat")
	if err := os.WriteFile(outside, []byte("safe"), 0600); err != nil {
		t.Fatal(err)
	}
	link := filepath.Join(home, "link.dat")
	if err := os.Symlink(outside, link); err != nil {
		t.Fatal(err)
	}
	if replaceGeoResource(link, []byte("bad")) == nil {
		t.Error("replacement accepted symlink")
	}
	data, _ = os.ReadFile(outside)
	if string(data) != "safe" {
		t.Error("outside file changed")
	}
	entries, _ := filepath.Glob(filepath.Join(home, ".geo-update-*"))
	if len(entries) != 0 {
		t.Errorf("temporary files leaked: %v", entries)
	}
}

func TestGeoNamedDATFullParseWithoutCN(t *testing.T) {
	loader, err := geodata.GetGeoDataLoader("standard")
	if err != nil {
		t.Fatal(err)
	}
	fixtures := []struct {
		typ  string
		list proto.Message
	}{
		{"GEOIP", &router.GeoIPList{Entry: []*router.GeoIP{{CountryCode: "private", Cidr: []*router.CIDR{{Ip: []byte{10, 0, 0, 0}, Prefix: 8}}}}}},
		{"GEOSITE", &router.GeoSiteList{Entry: []*router.GeoSite{{CountryCode: "private", Domain: []*router.Domain{{Type: router.Domain_Domain, Value: "example.test"}}}}}},
	}
	for _, fixture := range fixtures {
		t.Run(fixture.typ, func(t *testing.T) {
			data, err := proto.Marshal(fixture.list)
			if err != nil {
				t.Fatal(err)
			}
			if fixture.typ == "GEOIP" {
				entries, err := loader.LoadIPByBytes(data, "private")
				if err != nil || len(entries) != 1 {
					t.Fatalf("standard loader fixture: %v %v", entries, err)
				}
				if _, err := loader.LoadIPByBytes(data, "cn"); err == nil {
					t.Fatal("fixture unexpectedly contains cn")
				}
			} else {
				entries, err := loader.LoadSiteByBytes(data, "private")
				if err != nil || len(entries) != 1 {
					t.Fatalf("standard loader fixture: %v %v", entries, err)
				}
				if _, err := loader.LoadSiteByBytes(data, "cn"); err == nil {
					t.Fatal("fixture unexpectedly contains cn")
				}
			}
			if err := validateGeoResource(fixture.typ, data); err != nil {
				t.Fatalf("valid named DAT without cn rejected: %v", err)
			}
			// A valid first entry must not hide a truncated later entry.
			corrupt := append(append([]byte(nil), data...), 0x0a, 0x02, 0x0a)
			if err := validateGeoResource(fixture.typ, corrupt); err == nil {
				t.Fatal("truncated later entry accepted")
			}
			// Protobuf unknown-field-only input parses but is not a DAT list.
			if err := validateGeoResource(fixture.typ, []byte{0x10, 0x01}); err == nil {
				t.Fatal("resource with no entries accepted")
			}
		})
	}
}

func TestGeoSamePathAndSelectedMMDB(t *testing.T) {
	home := geoTestHome(t)
	oldGeoipName, oldASNName := C.GeoipName, C.ASNName
	t.Cleanup(func() { C.GeoipName, C.ASNName = oldGeoipName, oldASNName })
	selected := filepath.Join(home, "geoip.metadb")
	for _, name := range []string{"geoip.metadb", "custom.mmdb", "ASN.mmdb"} {
		if err := os.WriteFile(filepath.Join(home, name), []byte("path fixture"), 0600); err != nil {
			t.Fatal(err)
		}
	}
	if !sameGeoPath(selected, C.Path.MMDB()) || sameGeoPath(filepath.Join(home, "custom.mmdb"), C.Path.MMDB()) {
		t.Fatal("MMDB selection incorrectly includes a noncanonical named file")
	}
	if !sameGeoPath(filepath.Join(home, "ASN.mmdb"), C.Path.ASN()) {
		t.Fatal("ASN selection mismatch")
	}
	symlinkHome := filepath.Join(t.TempDir(), "home")
	if err := os.Symlink(home, symlinkHome); err != nil {
		t.Fatal(err)
	}
	C.SetHomeDir(symlinkHome)
	if !sameGeoPath(selected, C.Path.MMDB()) {
		t.Fatal("symlinked core home mismatch")
	}
	cwd, err := os.Getwd()
	if err != nil {
		t.Fatal(err)
	}
	relativeHome, err := filepath.Rel(cwd, home)
	if err != nil {
		t.Fatal(err)
	}
	C.SetHomeDir(relativeHome)
	if !sameGeoPath(selected, C.Path.MMDB()) {
		t.Fatal("relative core home mismatch")
	}
	if sameGeoPath(selected, "") || sameGeoPath(selected, filepath.Join(home, "missing.mmdb")) {
		t.Fatal("unresolved selection accepted")
	}
}

func TestGeoMethodRejectsMalformedArguments(t *testing.T) {
	frame := captureSingleFrame(t, func() {
		handleGeoMethod(&MethodCall{Arguments: json.RawMessage(`{"geo-type":"MMDB"}`)}, newMethodResponse("bad-geo", nil))
	})
	var response MethodResponse
	if err := json.Unmarshal(frame, &response); err != nil {
		t.Fatal(err)
	}
	if response.Error == nil || response.Error.Code != "invalid_arguments" {
		t.Fatalf("response: %+v", response)
	}
}

func TestGeoHookOwnedClaimBlocksManualUpdate(t *testing.T) {
	claimUpdateAs(geoUpdateScope+"MMDB", true)
	defer releaseHookUpdate(geoUpdateScope + "MMDB")
	if result := handleLegacyUpdateGeoData("MMDB"); !strings.Contains(result, "already in progress") {
		t.Fatalf("hook claim did not block manual update: %q", result)
	}
	releaseHookUpdate(geoUpdateScope + "MMDB")
	if !claimGeoUpdate("MMDB") {
		t.Fatal("hook-owned claim leaked")
	}
	releaseGeoUpdate("MMDB")
}

func TestGeoNamedTargetClaimAndPanicCleanup(t *testing.T) {
	home := geoTestHome(t)
	key := geoUpdateScope + "path:" + strings.ToLower(filepath.Join(home, "shared.mmdb"))
	if !claimUpdate(key) {
		t.Fatal("target already claimed")
	}
	if result := handleGeoUpdate(GeoUpdateRequest{"MMDB", "shared.mmdb"}); result != "geo target already in progress" {
		t.Fatalf("target claim: %q", result)
	}
	releaseUpdate(key)
	old := namedGeoUpdater
	defer func() { namedGeoUpdater = old }()
	namedGeoUpdater = func(string, string) error { panic("fake panic") }
	func() {
		defer func() {
			if recover() == nil {
				t.Error("expected panic")
			}
		}()
		handleGeoUpdate(GeoUpdateRequest{"MMDB", "shared.mmdb"})
	}()
	if !claimGeoUpdate("MMDB") {
		t.Error("panic leaked type claim")
	} else {
		releaseGeoUpdate("MMDB")
	}
	if !claimUpdate(key) {
		t.Error("panic leaked path claim")
	} else {
		releaseUpdate(key)
	}
}
