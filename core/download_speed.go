package core

import (
	"context"
	"io"
	"math"
	"net"
	"net/http"
	"net/url"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"github.com/metacubex/mihomo/constant"
)

const defaultDownloadTestURL = "https://speed.cloudflare.com/__down?bytes=1000000"

func testDownloadSpeed(proxyName, testURL string, timeout int64) *DownloadSpeed {
	if testURL == "" {
		testURL = defaultDownloadTestURL
	}
	duration := 30 * time.Second
	if timeout > 0 {
		if timeout > math.MaxInt64/int64(time.Millisecond) {
			duration = math.MaxInt64
		} else {
			duration = time.Duration(timeout) * time.Millisecond
		}
	}
	result := &DownloadSpeed{Name: proxyName, Url: testURL, Value: -1}
	proxy := lookupProxy(proxyName)
	if proxy == nil {
		return result
	}

	ctx, cancel := context.WithTimeout(context.Background(), duration)
	defer cancel()
	requestURL, err := url.Parse(testURL)
	if err != nil {
		return result
	}
	rangeValue := requestURL.Fragment
	requestURL.Fragment = ""
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, requestURL.String(), nil)
	if err != nil || req.URL.Hostname() == "" || (req.URL.Scheme != "http" && req.URL.Scheme != "https") {
		return result
	}
	req.Header.Set("Cache-Control", "no-cache")
	var byteLimit int64
	if strings.HasPrefix(rangeValue, "range=") {
		if !strings.HasPrefix(rangeValue, "range=bytes=0-") {
			return result
		}
		last, parseErr := strconv.ParseInt(strings.TrimPrefix(rangeValue, "range=bytes=0-"), 10, 64)
		if parseErr != nil || last < 0 || last >= 100000000 {
			return result
		}
		byteLimit = last + 1
		req.Header.Set("Range", "bytes=0-"+strconv.FormatInt(last, 10))
		req.Header.Set("Accept-Encoding", "identity")
	}
	transport := &http.Transport{
		DialContext: func(ctx context.Context, network, addr string) (net.Conn, error) {
			metadata := &constant.Metadata{NetWork: constant.TCP, Type: constant.INNER}
			if err := metadata.SetRemoteAddress(addr); err != nil {
				return nil, err
			}
			return proxy.DialContext(ctx, metadata)
		},
	}
	defer transport.CloseIdleConnections()
	client := &http.Client{Transport: transport, Timeout: duration}
	start := time.Now()
	resp, err := client.Do(req)
	if err != nil {
		return result
	}
	defer resp.Body.Close()
	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		return result
	}
	var n int64
	if byteLimit > 0 {
		n, err = io.CopyN(io.Discard, resp.Body, byteLimit)
	} else {
		n, err = io.Copy(io.Discard, resp.Body)
	}
	if err != nil || n <= 0 {
		return result
	}
	elapsed := time.Since(start).Seconds()
	if elapsed <= 0 {
		elapsed = 0.001
	}
	result.DownloadedBytes = n
	result.Value = int64(float64(n) / elapsed)
	return result
}

func handleTestDownloadSpeedBatch(params *TestDownloadSpeedBatchParams, publish func(*DownloadSpeed)) []*DownloadSpeed {
	concurrency := params.Concurrency
	if concurrency <= 0 {
		concurrency = 1
	}
	if concurrency > 16 {
		concurrency = 16
	}
	if concurrency > len(params.ProxyNames) {
		concurrency = len(params.ProxyNames)
	}
	results := make([]*DownloadSpeed, len(params.ProxyNames))
	if concurrency == 0 {
		return results
	}
	var next atomic.Int64
	var workers sync.WaitGroup
	workers.Add(concurrency)
	for i := 0; i < concurrency; i++ {
		safeGoDetached("download speed worker", func() {
			defer workers.Done()
			for {
				index := int(next.Add(1) - 1)
				if index >= len(params.ProxyNames) {
					return
				}
				result := testDownloadSpeed(params.ProxyNames[index], params.TestUrl, params.Timeout)
				result.RequestID = params.RequestID
				results[index] = result
				publish(result)
			}
		})
	}
	workers.Wait()
	return results
}
