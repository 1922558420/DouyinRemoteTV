package livingroom

import (
	"io"
	"net/http"
	"strings"
	"testing"
	"time"
)

func TestBootstrapRecovers(t *testing.T) {
	c := New()
	visits := 0
	c.h.Transport = mediaTransport(func(r *http.Request) (*http.Response, error) {
		if r.URL.Path == "/" {
			visits++
			if visits == 1 {
				return nil, io.ErrUnexpectedEOF
			}
			res := loginReply(r, "home")
			res.Header.Add("Set-Cookie", "ttwid=mock; Secure; Path=/")
			return res, nil
		}
		return nil, io.ErrUnexpectedEOF
	})
	c.start()
	if !c.started.IsZero() {
		t.Fatal("cached failed initialization")
	}
	c.start()
	c.start()
	if visits != 2 || c.started.IsZero() {
		t.Fatal("initialization did not recover")
	}
}

func TestFeedRecovery(t *testing.T) {
	c := New()
	c.started = time.Now()
	bodies := []string{"", "not json", `{"aweme_list":[]}`, `{"aweme_list":[{"aweme_id":"1","is_ads":true}]}`, `{"aweme_list":[{"aweme_id":"2","video":{"play_addr":{"url_list":["https://www.douyin.com/video"]}}}]}`}
	calls := 0
	c.h.Transport = mediaTransport(func(r *http.Request) (*http.Response, error) {
		i := calls
		calls++
		if r.URL.Query().Get("refresh_index") != str(calls) {
			t.Error("repeated refresh index")
		}
		if i == 1 && (r.Referer() != host+"/" || r.URL.Query().Get("pull_type") != "2") {
			t.Error("missing home fallback")
		}
		return loginReply(r, bodies[i]), nil
	})
	for i := range bodies {
		res, err := c.route(Request{Op: "feed", Page: 1, Attempt: i % 3})
		if err != nil {
			t.Fatal(err)
		}
		if i < len(bodies)-1 {
			if res["status"] != "retry" || res["reason"] == nil {
				t.Fatal("missing retry signal")
			}
		} else if rows := res["clips"].([]*Clip); len(rows) != 1 || rows[0].ID != "2" {
			t.Fatal("no recovery")
		}
	}
}

func TestGuestIsolation(t *testing.T) {
	original, guest := session, publicFeed
	defer func() { session, publicFeed = original, guest }()
	session, publicFeed = New(), New()
	session.started = time.Now()
	publicFeed.started = time.Now()
	session.set("sessionid", "demo")
	session.h.Transport = mediaTransport(func(*http.Request) (*http.Response, error) { t.Fatal("guest used account client"); return nil, nil })
	publicFeed.h.Transport = mediaTransport(func(r *http.Request) (*http.Response, error) {
		if _, e := r.Cookie("sessionid"); e == nil {
			t.Fatal("guest leaked account info")
		}
		return loginReply(r, `{"aweme_list":[]}`), nil
	})
	o, _ := decode([]byte(Handle(`{"Op":"guest"}`)))
	if o["logged"] != true || o["status"] != "retry" {
		t.Fatal("guest request changed account state")
	}
}

func TestFeedExplicitFailure(t *testing.T) {
	c := New()
	c.started = time.Now()
	c.h.Transport = mediaTransport(func(r *http.Request) (*http.Response, error) {
		return loginReply(r, `{"status_code":42,"status_msg":"请稍后再试"}`), nil
	})
	if _, err := c.route(Request{Op: "feed", Page: 1}); err == nil {
		t.Fatal("application error must not trigger automatic retries")
	}
}

func TestLogin2156Expired(t *testing.T) {
	c := New()
	c.token = "pending"
	_, err := c.loginResponse(obj{"data": obj{"error_code": 2156, "description": "二维码已过期"}}, "", true)
	if err == nil || !strings.Contains(err.Error(), "2156") || c.token != "" || c.logged() {
		t.Fatal("login state not cleared")
	}
}
