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
	session.set("unconfirmed", "demo")
	session.set("sessionid", "not-verified")
	session.h.Transport = mediaTransport(func(*http.Request) (*http.Response, error) { t.Fatal("guest used account client"); return nil, nil })
	publicFeed.h.Transport = mediaTransport(func(r *http.Request) (*http.Response, error) {
		if _, e := r.Cookie("unconfirmed"); e == nil {
			t.Fatal("guest leaked account info")
		}
		return loginReply(r, `{"aweme_list":[]}`), nil
	})
	o, _ := decode([]byte(Handle(`{"Op":"feed"}`)))
	if o["logged"] != false || o["session"] != nil || o["status"] != "retry" || session.cookie("unconfirmed") != "demo" {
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

// Account retries always use the verified session, including after an empty page.
func TestSignedInFeedNeverFallsBack(t *testing.T) {
	original, guest := session, publicFeed
	defer func() { session, publicFeed = original, guest }()
	session, publicFeed = New(), New()
	session.started, publicFeed.started = time.Now(), time.Now()
	publicFeed.h.Transport = mediaTransport(func(r *http.Request) (*http.Response, error) {
		t.Fatal("requested a public page during a member feed")
		return nil, nil
	})
	const request = `{"Op":"feed","RequireAccount":true}`
	if obj, _ := decode([]byte(Handle(request))); obj["error"] == nil {
		t.Fatal("missing session accepted")
	}
	session.set("sessionid", "fixture")
	requests := 0
	session.h.Transport = mediaTransport(func(r *http.Request) (*http.Response, error) {
		if v, e := r.Cookie("sessionid"); e != nil || v.Value != "fixture" {
			t.Fatal("lost active account")
		}
		switch r.URL.Path {
		case "/passport/account/info/v2/":
			return loginReply(r, `{"data":{"user_id":"100","nickname":"test"}}`), nil
		case "/aweme/v1/web/tab/feed/":
			requests++
			if requests < 3 {
				return loginReply(r, `{"status_code":0,"aweme_list":[]}`), nil
			}
			return loginReply(r, `{"aweme_list":[{"aweme_id":"88","video":{"play_addr":{"url_list":["https://test.douyinvod.com/a"]}}}]}`), nil
		default:
			t.Fatal("unexpected URL")
			return nil, nil
		}
	})
	if obj, _ := decode([]byte(Handle(`{"Op":"account"}`))); obj["status"] != "verified" {
		t.Fatal("account not verified")
	}
	for i := 0; i < 3; i++ {
		res, _ := decode([]byte(Handle(`{"Op":"feed","RequireAccount":true,"Attempt":` + str(i) + `}`)))
		if res["logged"] != true || i < 2 && res["status"] != "retry" || i == 2 && len(array(res["clips"])) != 1 {
			t.Fatal("failed to recover account feed")
		}
	}
	if requests != 3 {
		t.Fatal("wrong number of requests")
	}
}

func TestFeedFiltersWatchedAndQueuedBeforeAttachingMedia(t *testing.T) {
	c := New()
	c.started = time.Now()
	c.h.Transport = mediaTransport(func(r *http.Request) (*http.Response, error) {
		if r.URL.Query().Get("recent_gid") != "1,2" {
			t.Error("missing recent queue")
		}
		return loginReply(r, `{"aweme_list":[{"aweme_id":"1","video":{"play_addr":{"url_list":["https://v.douyinvod.com/1"]}}},{"aweme_id":"2","video":{"play_addr":{"url_list":["https://v.douyinvod.com/2"]}}},{"aweme_id":"3","video":{"play_addr":{"url_list":["https://v.douyinvod.com/3"]}}}]}`), nil
	})
	for _, exclude := range [][]string{{"1", "2"}, {"1", "2", "3"}} {
		res, err := c.route(Request{Op: "feed", Recent: "1,2", Exclude: exclude})
		if err != nil {
			t.Fatal(err)
		}
		rows := res["clips"].([]*Clip)
		if len(rows) != 3-len(exclude) || len(rows) > 0 && rows[0].ID != "3" {
			t.Fatal("wrong page")
		}
		if strings.Join(res["recentIDs"].([]string), ",") != "1,2,3" {
			t.Fatal("lost recent ids")
		}
	}
}
