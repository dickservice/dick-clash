package core

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"github.com/metacubex/mihomo/log"
	"io"
	"os"
	"path/filepath"
	"strings"
	"time"

	"github.com/metacubex/mihomo/common/utils"
	"github.com/metacubex/mihomo/component/geodata"
	"github.com/metacubex/mihomo/component/geodata/router"
	"github.com/metacubex/mihomo/component/mmdb"
	"github.com/metacubex/mihomo/component/resource"
	"github.com/metacubex/mihomo/component/updater"
	C "github.com/metacubex/mihomo/constant"
	"github.com/oschwald/maxminddb-golang"
	"google.golang.org/protobuf/proto"
)

// GeoUpdateRequest adds an explicit named-resource form without removing the
// existing string argument. A structured request must supply both fields.
type GeoUpdateRequest struct {
	GeoType string `json:"geo-type"`
	GeoName string `json:"geo-name"`
}

func decodeGeoUpdateRequest(raw json.RawMessage) (GeoUpdateRequest, error) {
	var req GeoUpdateRequest
	raw = bytes.TrimSpace(raw)
	if len(raw) == 0 || string(raw) == "null" {
		return req, fmt.Errorf("missing arguments")
	}
	if raw[0] == '"' {
		return req, json.Unmarshal(raw, &req.GeoType)
	}
	decoder := json.NewDecoder(strings.NewReader(string(raw)))
	decoder.DisallowUnknownFields()
	if err := decoder.Decode(&req); err != nil {
		return req, err
	}
	if err := decoder.Decode(new(any)); err != io.EOF {
		return req, fmt.Errorf("unexpected trailing geo arguments")
	}
	if req.GeoType == "" || req.GeoName == "" {
		return req, fmt.Errorf("named geo request requires geo-type and geo-name")
	}
	return req, nil
}

func handleGeoMethod(call *MethodCall, response MethodResponse) {
	req, err := decodeGeoUpdateRequest(call.Arguments)
	if err != nil {
		response.failure("invalid_arguments", err.Error(), nil)
		return
	}
	safeGoResponse(response, func() { response.success(handleGeoUpdate(req)) })
}

// Kept for existing internal typed callers; success now means completion.
func handleLegacyUpdateGeoData(geoType string) string {
	return handleGeoUpdate(GeoUpdateRequest{GeoType: geoType})
}

var namedGeoUpdater = updateNamedGeoResource

func handleGeoUpdate(req GeoUpdateRequest) string {
	resourceEntry, exists := geoResources[req.GeoType]
	update := resourceEntry.update
	if !exists {
		return "unknown geo resource: " + req.GeoType
	}
	var target string
	if req.GeoName != "" {
		var err error
		target, err = geoResourcePath(req.GeoType, req.GeoName)
		if err != nil {
			return err.Error()
		}
	}
	if !claimGeoUpdate(req.GeoType) {
		return "geo update already in progress: " + req.GeoType
	}
	defer releaseGeoUpdate(req.GeoType)
	if target != "" {
		// Also serialize aliases that would otherwise write the same file.
		key := geoUpdateScope + "path:" + strings.ToLower(target)
		if !claimUpdate(key) {
			return "geo target already in progress"
		}
		defer releaseUpdate(key)
		if err := namedGeoUpdater(req.GeoType, target); err != nil {
			return err.Error()
		}
	} else if err := update(); err != nil {
		return err.Error()
	}
	return ""
}

func geoResourcePath(geoType, name string) (string, error) {
	// Cross-platform separators, drive syntax and controls are rejected even on
	// Unix. Only a single filename in the core home is accepted, never a path.
	if name == "" || name == "." || name == ".." || strings.TrimSpace(name) != name ||
		strings.ContainsAny(name, "/\\:") || strings.Contains(name, "\x00") || strings.HasPrefix(name, ".") {
		return "", fmt.Errorf("invalid geo filename")
	}
	for _, r := range name {
		if r < 32 || r == 127 {
			return "", fmt.Errorf("invalid geo filename")
		}
	}
	ext := strings.ToLower(filepath.Ext(name))
	valid := (geoType == "MMDB" && (ext == ".mmdb" || ext == ".db" || ext == ".metadb")) ||
		(geoType == "ASN" && ext == ".mmdb") || ((geoType == "GEOIP" || geoType == "GEOSITE") && ext == ".dat")
	if !valid {
		return "", fmt.Errorf("invalid filename extension for geo resource: %s", geoType)
	}
	// Do not overwrite another known format's canonical resource.
	lower := strings.ToLower(name)
	reserved := map[string]string{"country.mmdb": "MMDB", "geoip.db": "MMDB", "geoip.metadb": "MMDB", "asn.mmdb": "ASN", "geoip.dat": "GEOIP", "geosite.dat": "GEOSITE", "cache.db": "INTERNAL"}
	if owner, ok := reserved[lower]; ok && owner != geoType {
		return "", fmt.Errorf("geo filename belongs to another resource")
	}
	home, err := filepath.EvalSymlinks(C.Path.HomeDir())
	if err != nil {
		return "", fmt.Errorf("resolve geo home: %w", err)
	}
	home, err = filepath.Abs(home)
	if err != nil {
		return "", err
	}
	target := filepath.Join(home, name)
	info, err := os.Lstat(target)
	if err == nil && !info.Mode().IsRegular() {
		return "", fmt.Errorf("geo target is not a regular file")
	}
	if err != nil && !os.IsNotExist(err) {
		return "", err
	}
	return target, nil
}

// The current updater has no WithPath API. Reuse its HTTP vehicle and existing
// database validators rather than changing global Path or duplicating downloads.
// Named files are atomically replaced, so existing mmap readers keep their inode.
func updateNamedGeoResource(geoType, target string) (err error) {
	if updater.GeoUpdateHook != nil {
		updater.GeoUpdateHook(geoType, true, false, nil)
	}
	skipped := false
	defer func() {
		if updater.GeoUpdateHook != nil {
			updater.GeoUpdateHook(geoType, false, skipped, err)
		}
	}()
	urls := map[string]string{"MMDB": geodata.MmdbUrl(), "ASN": geodata.ASNUrl(), "GEOIP": geodata.GeoIpUrl(), "GEOSITE": geodata.GeoSiteUrl()}
	vehicle := resource.NewHTTPVehicle(urls[geoType], target, "", nil, 90*time.Second, 0)
	var oldHash utils.HashType
	if old, readErr := os.ReadFile(target); readErr == nil {
		oldHash = utils.MakeHash(old)
	}
	data, hash, err := vehicle.Read(context.Background(), oldHash)
	if err != nil {
		return err
	}
	if oldHash.Equal(hash) {
		skipped = true
		return nil
	}
	if err = validateGeoResource(geoType, data); err != nil {
		return err
	}
	if err = replaceGeoResource(target, data); err != nil {
		return err
	}
	switch geoType {
	case "MMDB":
		if sameGeoPath(target, C.Path.MMDB()) {
			mmdb.ReloadIP()
		}
	case "ASN":
		if sameGeoPath(target, C.Path.ASN()) {
			mmdb.ReloadASN()
		}
	case "GEOIP":
		geodata.ClearGeoIPCache()
	case "GEOSITE":
		geodata.ClearGeoSiteCache()
	}
	return nil
}

func sameGeoPath(a, b string) bool {
	// EvalSymlinks preserves relative paths. Normalize both sides so a relative
	// core home or a symlinked home still resets the selected reader.
	resolve := func(path string) (string, error) {
		if path == "" {
			return "", fmt.Errorf("empty geo path")
		}
		absolute, err := filepath.Abs(path)
		if err != nil {
			return "", err
		}
		return filepath.EvalSymlinks(absolute)
	}
	left, err := resolve(a)
	if err != nil {
		return false
	}
	right, err := resolve(b)
	return err == nil && left == right
}

func validateGeoResource(geoType string, data []byte) error {
	if len(data) == 0 {
		return fmt.Errorf("empty geo resource")
	}
	switch geoType {
	case "MMDB", "ASN":
		instance, err := maxminddb.FromBytes(data)
		if err != nil {
			return err
		}
		return instance.Close()
	case "GEOIP":
		// The standard loader fully unmarshals this protobuf before looking up
		// a tag. Named resources need not contain its updater's hardcoded "cn".
		var list router.GeoIPList
		if err := proto.Unmarshal(data, &list); err != nil {
			return err
		}
		if len(list.Entry) == 0 {
			return fmt.Errorf("geo resource has no entries")
		}
		return nil
	case "GEOSITE":
		var list router.GeoSiteList
		if err := proto.Unmarshal(data, &list); err != nil {
			return err
		}
		if len(list.Entry) == 0 {
			return fmt.Errorf("geo resource has no entries")
		}
		return nil
	default:
		return fmt.Errorf("unknown geo resource: %s", geoType)
	}
}

func replaceGeoResource(target string, data []byte) error {
	file, err := os.CreateTemp(filepath.Dir(target), ".geo-update-*")
	if err != nil {
		return err
	}
	temp := file.Name()
	defer os.Remove(temp)
	if _, err = file.Write(data); err != nil {
		file.Close()
		return err
	}
	if err = file.Sync(); err != nil {
		file.Close()
		return err
	}
	if err = file.Close(); err != nil {
		return err
	}
	// Repeat the destination check after downloading; Rename does not follow a
	// last-component symlink, but reject it rather than silently replacing it.
	if info, statErr := os.Lstat(target); statErr == nil && !info.Mode().IsRegular() {
		return fmt.Errorf("geo target is not a regular file")
	} else if statErr != nil && !os.IsNotExist(statErr) {
		return statErr
	}
	return os.Rename(temp, target)
}

type geoResource struct {
	update func() error
	url    func() string
	setUrl func(string)
}

var geoResources = map[string]geoResource{
	"MMDB":    {update: updater.UpdateMMDB, url: geodata.MmdbUrl, setUrl: geodata.SetMmdbUrl},
	"ASN":     {update: updater.UpdateASN, url: geodata.ASNUrl, setUrl: geodata.SetASNUrl},
	"GEOIP":   {update: updater.UpdateGeoIp, url: geodata.GeoIpUrl, setUrl: geodata.SetGeoIpUrl},
	"GEOSITE": {update: updater.UpdateGeoSite, url: geodata.GeoSiteUrl, setUrl: geodata.SetGeoSiteUrl},
}

// mihomo's updaters read these links without a lock, so an unchanged one is never rewritten.
func setGeoResourceUrl(geoType string, link string) {
	resource, exist := geoResources[strings.ToUpper(geoType)]
	if !exist {
		log.Warnln("geox-url: unknown geo resource %q", geoType)
		return
	}
	if link != "" && link != resource.url() {
		resource.setUrl(link)
	}
}

func claimGeoUpdate(geoType string) bool {
	return claimUpdate(geoUpdateScope + geoType)
}

func releaseGeoUpdate(geoType string) {
	releaseUpdate(geoUpdateScope + geoType)
}

func handleUpdateGeoData(params GeoUpdateParams) error {
	geoType := params.Type
	resource, exist := geoResources[geoType]
	if !exist {
		logError("updateGeoData: unknown geo resource %q", geoType)
		return fmt.Errorf("unknown geo resource: %s", geoType)
	}
	if !claimGeoUpdate(geoType) {
		return fmt.Errorf("geo update already in progress: %s", geoType)
	}
	safeGo("updateGeoData("+geoType+")", func() {
		defer releaseGeoUpdate(geoType)
		if err := resource.update(); err != nil {
			logError("updateGeoData(%s) error: %v", geoType, err)
		}
	})
	return nil
}

func onGeoUpdate(geoType string, updating bool, skipped bool, updateErr error) {
	if updating {
		claimUpdateAs(geoUpdateScope+geoType, true)
	} else {
		releaseHookUpdate(geoUpdateScope + geoType)
		scheduleReclaimOwnership()
		if !skipped && updateErr == nil {
			changeRoute(routeMoved)
		}
	}
	status := GeoUpdateStatus{Type: geoType, Updating: updating, Skipped: skipped}
	if updateErr != nil {
		status.Error = updateErr.Error()
	}
	sendMessage(GeoUpdateMessage, status)
}

var (
	registerGeoUpdater = updater.RegisterGeoUpdaterWithCancel
	stopGeoUpdater     = updater.StopGeoUpdater
)

func syncGeoUpdater(autoUpdate *bool, interval *int) {
	changed := false
	if autoUpdate != nil && *autoUpdate != updater.GeoAutoUpdate() {
		updater.SetGeoAutoUpdate(*autoUpdate)
		changed = true
	}
	if interval != nil && *interval != updater.GeoUpdateInterval() {
		updater.SetGeoUpdateInterval(*interval)
		changed = true
	}
	if changed {
		reconcileGeoUpdater()
	}
}

func reconcileGeoUpdater() {
	if updater.GeoAutoUpdate() {
		registerGeoUpdater()
		return
	}
	stopGeoUpdater()
}
