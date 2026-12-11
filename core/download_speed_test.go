package core

import (
	"context"
	"encoding/json"
	"errors"
	"net"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/metacubex/mihomo/adapter"
	"github.com/metacubex/mihomo/adapter/outbound"
	"github.com/metacubex/mihomo/constant"
	"github.com/metacubex/mihomo/tunnel"
)

type downloadTestAdapter struct {
	constant.ProxyAdapter
	dial func(context.Context, *constant.Metadata) (constant.Conn, error)
}

func (a *downloadTestAdapter) DialContext(ctx context.Context, metadata *constant.Metadata) (constant.Conn, error) {
	return a.dial(ctx, metadata)
}

func installDownloadTestProxy(t *testing.T, name string, dial func(context.Context, *constant.Metadata) (constant.Conn, error)) {
	t.Helper()
	base := outbound.NewDirectWithOption(outbound.DirectOption{Name: name})
	proxy := adapter.NewProxy(&downloadTestAdapter{ProxyAdapter: base, dial: dial})
	tunnel.UpdateProxies(map[string]constant.Proxy{name: proxy}, nil)
	t.Cleanup(func() { tunnel.UpdateProxies(nil, nil) })
}

func directDownloadDial(ctx context.Context, metadata *constant.Metadata) (constant.Conn, error) {
	connection, err := (&net.Dialer{}).DialContext(ctx, "tcp", metadata.RemoteAddress())
	if err != nil {
		return nil, err
	}
	return outbound.NewConn(connection, outbound.NewDirectWithOption(outbound.DirectOption{Name: "test"})), nil
}

func TestTestDownloadSpeedUsesNamedProxyAndCountsBytes(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method != http.MethodGet {
			t.Errorf("method = %q, want GET", r.Method)
		}
		_, _ = w.Write([]byte("download-payload"))
	}))
	defer server.Close()
	var dialed atomic.Int32
	installDownloadTestProxy(t, "selected", func(ctx context.Context, metadata *constant.Metadata) (constant.Conn, error) {
		dialed.Add(1)
		if metadata.RemoteAddress() != strings.TrimPrefix(server.URL, "http://") {
			t.Errorf("proxy dial target = %q, want %q", metadata.RemoteAddress(), strings.TrimPrefix(server.URL, "http://"))
		}
		return directDownloadDial(ctx, metadata)
	})

	got := testDownloadSpeed("selected", server.URL, 2_000)
	if got.Name != "selected" || got.Url != server.URL || got.Value <= 0 || got.DownloadedBytes != int64(len("download-payload")) {
		t.Fatalf("speed result = %+v", got)
	}
	if dialed.Load() != 1 {
		t.Fatalf("selected proxy dial count = %d, want 1", dialed.Load())
	}
}

func TestTestDownloadSpeedAppliesRangeFromURLFragment(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if strings.Contains(r.URL.String(), "#range=") {
			t.Errorf("request URL contains fragment: %q", r.URL.String())
		}
		if got := r.Header.Get("Range"); got != "bytes=0-3" {
			t.Errorf("Range header = %q, want bytes=0-3", got)
		}
		w.Header().Set("Content-Range", "bytes 0-3/16")
		w.WriteHeader(http.StatusPartialContent)
		_, _ = w.Write([]byte("four"))
	}))
	defer server.Close()
	installDownloadTestProxy(t, "range", directDownloadDial)

	got := testDownloadSpeed("range", server.URL+"#range=bytes%3D0-3", 2_000)
	if got.Value <= 0 || got.DownloadedBytes != 4 {
		t.Fatalf("range speed result = %+v", got)
	}
}

func TestDownloadRangeCapsIgnoredRangeResponse(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { _, _ = w.Write([]byte("0123456789abcdef")) }))
	defer server.Close()
	installDownloadTestProxy(t, "bounded", directDownloadDial)
	got := testDownloadSpeed("bounded", server.URL+"#range=bytes%3D0-3", 2000)
	if got.DownloadedBytes != 4 || got.Value <= 0 {
		t.Fatalf("not bounded: %+v", got)
	}
	for _, fragment := range []string{"#range=bytes%3D0-100000000", "#range=bytes%3D0--1", "#range=garbage"} {
		got = testDownloadSpeed("bounded", server.URL+fragment, 2000)
		if got.Value != -1 {
			t.Fatalf("invalid range accepted: %s", fragment)
		}
	}
}

func TestTestDownloadSpeedFailures(t *testing.T) {
	for _, tc := range []struct {
		name, proxy, url string
	}{
		{name: "unknown proxy", proxy: "missing", url: "http://127.0.0.1"},
		{name: "invalid URL", proxy: "present", url: "://bad"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			installDownloadTestProxy(t, "present", directDownloadDial)
			got := testDownloadSpeed(tc.proxy, tc.url, 500)
			if got.Value != -1 {
				t.Fatalf("failure result value = %d, want -1", got.Value)
			}
		})
	}

	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) { w.WriteHeader(http.StatusServiceUnavailable) }))
	defer server.Close()
	installDownloadTestProxy(t, "status", directDownloadDial)
	if got := testDownloadSpeed("status", server.URL, 500); got.Value != -1 {
		t.Fatalf("non-success status value = %d, want -1", got.Value)
	}

	installDownloadTestProxy(t, "dial-error", func(context.Context, *constant.Metadata) (constant.Conn, error) {
		return nil, errors.New("dial failed")
	})
	if got := testDownloadSpeed("dial-error", server.URL, 500); got.Value != -1 {
		t.Fatalf("dial error value = %d, want -1", got.Value)
	}
}

func TestHandleTestDownloadSpeedBatchBoundsAndRequestID(t *testing.T) {
	var active, maximum atomic.Int32
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		count := active.Add(1)
		defer active.Add(-1)
		for previous := maximum.Load(); count > previous && !maximum.CompareAndSwap(previous, count); previous = maximum.Load() {
		}
		time.Sleep(15 * time.Millisecond)
		_, _ = w.Write([]byte("ok"))
	}))
	defer server.Close()
	installDownloadTestProxy(t, "parallel", directDownloadDial)

	const count = 32
	names := make([]string, count)
	for i := range names {
		names[i] = "parallel"
	}
	var mu sync.Mutex
	var events []*DownloadSpeed
	params := &TestDownloadSpeedBatchParams{
		ProxyNames: names, TestUrl: server.URL, Timeout: 2_000, Concurrency: 100, RequestID: "batch-123",
	}
	results := handleTestDownloadSpeedBatch(params, func(result *DownloadSpeed) {
		mu.Lock()
		events = append(events, result)
		mu.Unlock()
	})
	if len(results) != count || len(events) != count {
		t.Fatalf("results/events count = %d/%d, want %d", len(results), len(events), count)
	}
	if got := maximum.Load(); got > 16 || got < 2 {
		t.Fatalf("observed concurrent requests = %d, want between 2 and 16", got)
	}
	for i, result := range results {
		if result == nil || result.RequestID != params.RequestID || result.Name != names[i] || result.Value <= 0 {
			t.Errorf("result[%d] = %+v", i, result)
		}
	}
}

func TestDownloadSpeedWireContracts(t *testing.T) {
	var params TestDownloadSpeedBatchParams
	if err := json.Unmarshal([]byte(`{"proxy-names":["a"],"test-url":"http://test","concurrency":7,"request-id":"r"}`), &params); err != nil {
		t.Fatal(err)
	}
	if params.Concurrency != 7 || params.RequestID != "r" || len(params.ProxyNames) != 1 {
		t.Fatalf("decoded batch parameters = %+v", params)
	}
	message, err := json.Marshal(Message{Type: SpeedMessage, Data: &DownloadSpeed{Url: "u", Name: "p", Value: 123, DownloadedBytes: 456, RequestID: "r"}})
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(string(message), `"type":"speed"`) || !strings.Contains(string(message), `"data":{"url":"u","name":"p","value":123,"downloaded-bytes":456,"request-id":"r"}`) {
		t.Fatalf("event JSON = %s", message)
	}
}

func TestDownloadSpeedMethodsUseTypedResults(t *testing.T) {
	for _, tc := range []struct {
		name      string
		method    CoreMethod
		arguments string
		want      string
	}{
		{
			name:      "single result object",
			method:    asyncTestDownloadSpeedMethod,
			arguments: `{"proxy-name":"missing","test-url":"http://example.test"}`,
			want:      `{"url":"http://example.test","name":"missing","value":-1,"downloaded-bytes":0}`,
		},
		{
			name:      "batch result list",
			method:    asyncTestDownloadSpeedBatchMethod,
			arguments: `{"proxy-names":[],"concurrency":5,"request-id":"batch"}`,
			want:      `[]`,
		},
	} {
		t.Run(tc.name, func(t *testing.T) {
			result := make(chan []byte, 1)
			dispatchMethodCall(&MethodCall{ID: "speed-test", Method: tc.method, Arguments: []byte(tc.arguments)}, func(data []byte) { result <- data })
			select {
			case data := <-result:
				var envelope struct {
					Result json.RawMessage `json:"result"`
					Error  *MethodError    `json:"error"`
				}
				if err := json.Unmarshal(data, &envelope); err != nil {
					t.Fatal(err)
				}
				if envelope.Error != nil {
					t.Fatalf("method error = %+v", envelope.Error)
				}
				if string(envelope.Result) != tc.want {
					t.Fatalf("typed result = %s, want %s", envelope.Result, tc.want)
				}
			case <-time.After(2 * time.Second):
				t.Fatal("download speed method did not complete")
			}
		})
	}
}
