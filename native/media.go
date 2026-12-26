// SPDX-License-Identifier: GPL-3.0
// Local-only byte transport for AVPlayer. One opaque path always refers to a
// single rendition so byte offsets remain consistent across seeks and retries.
package livingroom

import (
	"context"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/url"
	"regexp"
	"strings"
	"sync"
	"time"
)

type mediaFile struct {
	original string
	mu       sync.Mutex
	resolved string
	problem  string
}

type mediaServer struct {
	mu     sync.Mutex
	base   string
	files  map[string]*mediaFile
	order  []string
	client *http.Client
}

var singleRange = regexp.MustCompile(`^bytes=([0-9]+-[0-9]*|-[0-9]+)$`)
var playback = &mediaServer{client: newMediaClient()}

func mediaHost(u *url.URL) bool {
	if u == nil || u.Scheme != "https" || u.User != nil || (u.Port() != "" && u.Port() != "443") {
		return false
	}
	name := strings.ToLower(u.Hostname())
	for _, domain := range []string{"douyin.com", "douyinvod.com", "iesdouyin.com", "snssdk.com", "bytecdn.cn", "zjcdn.com", "amemv.com", "bdxiguavod.com", "ixiguavideo.com"} {
		if name == domain || strings.HasSuffix(name, "."+domain) {
			return true
		}
	}
	return false
}
func setMediaHeaders(r *http.Request) {
	r.Header.Set("User-Agent", ua)
	r.Header.Set("Accept", "*/*")
	r.Header.Set("Accept-Encoding", "identity")
	r.Header.Set("Referer", host+"/")
	r.Header.Set("Origin", host)
}
func newMediaClient() *http.Client {
	t := http.DefaultTransport.(*http.Transport).Clone()
	t.DialContext = (&net.Dialer{Timeout: 6 * time.Second, KeepAlive: 30 * time.Second}).DialContext
	t.ResponseHeaderTimeout = 9 * time.Second
	t.TLSHandshakeTimeout = 7 * time.Second
	t.MaxIdleConnsPerHost = 6
	t.DisableCompression = true
	return &http.Client{Transport: t, CheckRedirect: func(r *http.Request, via []*http.Request) error {
		if len(via) > 5 || !mediaHost(r.URL) {
			return http.ErrUseLastResponse
		}
		setMediaHeaders(r)
		return nil
	}}
}
func (m *mediaServer) attach(clips []*Clip) {
	if len(clips) == 0 {
		return
	}
	m.mu.Lock()
	defer m.mu.Unlock()
	if m.base == "" {
		l, err := net.Listen("tcp4", "127.0.0.1:0")
		if err != nil {
			return
		}
		m.base = "http://" + l.Addr().String()
		m.files = make(map[string]*mediaFile)
		srv := http.Server{Handler: m, ReadHeaderTimeout: 4 * time.Second, IdleTimeout: 30 * time.Second, MaxHeaderBytes: 16 << 10}
		go func() {
			_ = srv.Serve(l)
			m.mu.Lock()
			m.base = ""
			m.order = nil
			m.mu.Unlock()
		}()
	}
	for _, c := range clips {
		var local []string
		for _, raw := range c.URLs {
			u, err := url.Parse(raw)
			if err != nil || !mediaHost(u) {
				continue
			}
			key := "/" + randomHex(20) + ".mp4"
			m.files[key] = &mediaFile{original: raw}
			m.order = append(m.order, key)
			local = append(local, m.base+key)
			if len(local) == 2 {
				break
			}
		}
		c.URLs = append(local, c.URLs...)
	}
	for len(m.order) > 640 {
		delete(m.files, m.order[0])
		m.order = m.order[1:]
	}
}
func (m *mediaServer) lookup(key string) *mediaFile {
	m.mu.Lock()
	defer m.mu.Unlock()
	return m.files[key]
}
func (m *mediaServer) clear() {
	m.mu.Lock()
	defer m.mu.Unlock()
	clear(m.files)
	m.order = nil
}
func PlaybackStatus(key string) string {
	f := playback.lookup(key)
	if f == nil {
		return ""
	}
	f.mu.Lock()
	defer f.mu.Unlock()
	return f.problem
}
func (f *mediaFile) report(problem string) {
	f.mu.Lock()
	f.problem = problem
	f.mu.Unlock()
}
func (m *mediaServer) open(ctx context.Context, addr, region string) (*http.Response, error) {
	req, err := http.NewRequestWithContext(ctx, "GET", addr, nil)
	if err != nil || !mediaHost(req.URL) {
		return nil, errors.New("invalid media URL")
	}
	setMediaHeaders(req)
	if region != "" {
		req.Header.Set("Range", region)
	}
	return m.client.Do(req)
}
func (m *mediaServer) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	if r.Method != "GET" && r.Method != "HEAD" {
		w.WriteHeader(405)
		return
	}
	f := m.lookup(r.URL.Path)
	if f == nil || r.URL.RawQuery != "" {
		w.WriteHeader(404)
		return
	}
	region := r.Header.Get("Range")
	if region != "" && !singleRange.MatchString(region) {
		w.WriteHeader(416)
		return
	}
	probe := r.Method == "HEAD" && region == ""
	if probe {
		region = "bytes=0-1"
	}
	f.mu.Lock()
	addr := f.resolved
	f.mu.Unlock()
	if addr == "" {
		addr = f.original
	}
	upstream, err := m.open(r.Context(), addr, region)
	// Re-resolve an expired CDN URL through the same feed-provided play URL.
	if addr != f.original && r.Context().Err() == nil && (err != nil || upstream.StatusCode == 403 || upstream.StatusCode == 410) {
		if upstream != nil {
			upstream.Body.Close()
		}
		upstream, err = m.open(r.Context(), f.original, region)
	}
	if err != nil {
		if r.Context().Err() != nil {
			return
		}
		var n net.Error
		var dns *net.DNSError
		switch {
		case errors.As(err, &dns):
			f.report("DNS")
		case errors.As(err, &n) && n.Timeout():
			f.report("超时")
		default:
			f.report("网络连接失败")
		}
		w.WriteHeader(502)
		return
	}
	defer upstream.Body.Close()
	status := upstream.StatusCode
	if status != 200 && status != 206 {
		f.report(fmt.Sprintf("HTTP %d", status))
		w.WriteHeader(502)
		return
	}
	contentType := strings.ToLower(upstream.Header.Get("Content-Type"))
	if strings.HasPrefix(contentType, "text/") || strings.Contains(contentType, "json") {
		f.report("非视频响应")
		w.WriteHeader(502)
		return
	}
	cr := upstream.Header.Get("Content-Range")
	if (status == 206 && !strings.HasPrefix(cr, "bytes ")) || (status == 200 && region != "" && !strings.HasPrefix(region, "bytes=0-")) {
		f.report("分段无效")
		w.WriteHeader(502)
		return
	}
	f.mu.Lock()
	f.resolved = upstream.Request.URL.String()
	f.problem = ""
	f.mu.Unlock()
	h := w.Header()
	h.Set("Content-Type", "video/mp4")
	h.Set("Accept-Ranges", "bytes")
	h.Set("Cache-Control", "no-store")
	if probe && status == 206 {
		_, total, ok := strings.Cut(cr, "/")
		if ok && total != "*" {
			h.Set("Content-Length", total)
		}
		w.WriteHeader(200)
		return
	}
	for _, key := range []string{"Content-Length", "Content-Range", "Last-Modified", "ETag"} {
		if v := upstream.Header.Get(key); v != "" {
			h.Set(key, v)
		}
	}
	w.WriteHeader(status)
	if r.Method == "HEAD" {
		return
	}
	if flush, ok := w.(http.Flusher); ok {
		flush.Flush()
	}
	_, err = io.Copy(w, upstream.Body)
	if err != nil && r.Context().Err() == nil {
		f.report("视频传输中断")
	}
}
