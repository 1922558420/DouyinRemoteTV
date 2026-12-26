package livingroom

import (
	"io"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"strings"
	"testing"
	"time"
)

type mediaTransport func(*http.Request) (*http.Response, error)

func (f mediaTransport) RoundTrip(r *http.Request) (*http.Response, error) { return f(r) }

func TestLocalRange(t *testing.T) {
	file := &mediaFile{original: host + "/video.mp4"}
	client := newMediaClient()
	m := mediaServer{files: map[string]*mediaFile{"/item.mp4": file}, client: client}
	client.Transport = mediaTransport(func(r *http.Request) (*http.Response, error) {
		if r.Header.Get("Range") != "bytes=0-1" || r.Header.Get("Referer") != host+"/" || r.Header.Get("Cookie") != "" {
			t.Fatal("media header mismatch")
		}
		if r.URL.Host == "www.douyin.com" {
			return &http.Response{Request: r, StatusCode: 302, Header: http.Header{"Location": {"https://video.douyinvod.com/sample.mp4"}}, Body: http.NoBody}, nil
		}
		return &http.Response{Request: r, StatusCode: 206, Header: http.Header{"Content-Range": {"bytes 0-1/12345"}, "Content-Length": {"2"}}, Body: io.NopCloser(strings.NewReader("ab"))}, nil
	})
	for _, method := range []string{"HEAD", "GET"} {
		req := httptest.NewRequest(method, "/item.mp4", nil)
		if method == "GET" {
			req.Header.Set("Range", "bytes=0-1")
		}
		req.Header.Set("Cookie", "test=local")
		w := httptest.NewRecorder()
		m.ServeHTTP(w, req)
		if method == "HEAD" && (w.Code != 200 || w.Header().Get("Content-Length") != "12345" || w.Body.Len() != 0) {
			t.Fatal("HEAD")
		}
		if method == "GET" && (w.Code != 206 || w.Body.String() != "ab" || w.Header().Get("Content-Range") != "bytes 0-1/12345") {
			t.Fatal("range GET")
		}
	}
	m.clear()
	w := httptest.NewRecorder()
	m.ServeHTTP(w, httptest.NewRequest("GET", "/item.mp4", nil))
	if w.Code != 404 {
		t.Fatal("old stream still available")
	}
}
func TestMediaOrigins(t *testing.T) {
	for _, raw := range []string{"http://v1.douyinvod.com", "https://douyin.com.invalid", "https://127.0.0.1/", "https://www.douyin.com:1234", "https://abc@www.douyin.com"} {
		u, _ := url.Parse(raw)
		if mediaHost(u) {
			t.Fatal("unexpected origin", raw)
		}
	}
}
func TestLiveRanges(t *testing.T) {
	if os.Getenv("LIVE") == "" {
		t.Skip()
	}
	c := New()
	c.start()
	o, e := c.feed(1, "")
	if e != nil {
		t.Fatal(e)
	}
	items := clips(o)
	if len(items) == 0 {
		t.Fatal("empty")
	}
	playback.attach(items)
	defer playback.clear()
	src := items[0].URLs[0]
	if !strings.HasPrefix(src, "http://127.0.0.1:") {
		t.Fatal("missing local stream")
	}
	h := http.Client{Timeout: 15 * time.Second}
	for _, region := range []string{"bytes=0-1", "bytes=0-1023", "bytes=4096-5119"} {
		r, _ := http.NewRequest("GET", src, nil)
		r.Header.Set("Range", region)
		resp, e := h.Do(r)
		if e != nil {
			t.Fatal("local request failed")
		}
		b, err := io.ReadAll(io.LimitReader(resp.Body, 1025))
		resp.Body.Close()
		want := 1024
		if region == "bytes=0-1" {
			want = 2
		}
		if err != nil || resp.StatusCode != 206 || len(b) != want || !strings.HasPrefix(resp.Header.Get("Content-Range"), "bytes "+region[6:]+"/") {
			t.Fatal(region, resp.StatusCode, len(b), PlaybackStatus(r.URL.Path))
		}
		t.Log(region, resp.StatusCode, len(b))
	}
}
