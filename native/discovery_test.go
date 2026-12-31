package livingroom

import (
	"errors"
	"net/http"
	"os"
	"strings"
	"testing"
	"time"
)

func TestLiveGuestSearch(t *testing.T) {
	if os.Getenv("LIVE") == "" {
		t.Skip()
	}
	c := New()
	result, err := c.route(Request{Op: "search", Query: "风景", Cursor: "0"})
	if err != nil {
		if strings.Contains(err.Error(), "2483") {
			t.Skip("平台要求已登录账号搜索")
		}
		t.Fatal(err)
	}
	rows, _ := result["clips"].([]*Clip)
	t.Log("guest search count", len(rows))
	if len(rows) == 0 {
		t.Fail()
	}
}

const testVideo = `{"aweme_id":"421","author":{"sec_uid":"author1"},"video":{"play_addr":{"url_list":["https://v.douyinvod.com/sample"]}}}`

func discoveryClient(t *testing.T, response func(*http.Request) string) *Client {
	t.Helper()
	c := New()
	c.started = time.Now()
	c.set("sessionid", "test-account")
	c.h.Transport = mediaTransport(func(r *http.Request) (*http.Response, error) {
		k, err := r.Cookie("sessionid")
		if err != nil || k.Value != "test-account" {
			t.Fatal("lost selected session")
		}
		return loginReply(r, response(r)), nil
	})
	return c
}

func TestNestedSearchAndPagination(t *testing.T) {
	c := discoveryClient(t, func(r *http.Request) string {
		q := r.URL.Query()
		if !strings.HasSuffix(r.URL.Path, "/general/search/single/") || q.Get("keyword") != "风景" {
			t.Fatal("wrong search request")
		}
		if q.Get("offset") == "0" {
			return `{"status_code":0,"business_config":{"has_more":true,"next_page":{"cursor":0,"offset":20,"search_id":"s1","backtrace":"bt"}},"data":[{"aweme_list":[` + testVideo + `]}],"search_item_list":[{"aweme_info":` + testVideo + `}]}`
		}
		if q.Get("offset") != "20" || q.Get("search_id") != "s1" || q.Get("backtrace") != "bt" || q.Get("need_filter_settings") != "0" {
			t.Fatal("incorrect search continuation")
		}
		return `{"search_item_list":[{"aweme_info":` + testVideo + `}]}`
	})
	for _, cursor := range []string{"0", "20"} {
		page, err := c.route(Request{Op: "search", Query: "风景", Cursor: cursor})
		if err != nil || len(page["clips"].([]*Clip)) != 1 || page["more"] != (cursor == "0") {
			t.Fatal("missing search results", err)
		}
	}
}
func TestFollowFeedAndAuthorFallback(t *testing.T) {
	for _, empty := range []bool{false, true} {
		c := discoveryClient(t, func(r *http.Request) string {
			switch r.URL.Path {
			case "/aweme/v1/web/follow/feed/":
				if empty {
					return `{"status_code":0,"data":[]}`
				}
				return `{"data":[{"aweme":` + testVideo + `}],"has_more":1,"cursor":0,"min_time":1234}`
			case "/aweme/v1/web/user/profile/self/":
				return `{"user":{"sec_uid":"me","uid":"12"}}`
			case "/aweme/v1/web/user/following/list/":
				if r.URL.Query().Get("sec_user_id") != "me" {
					t.Fatal("incorrect account")
				}
				return `{"followings":[{"sec_uid":"author1"}]}`
			case "/aweme/v1/web/aweme/post/":
				if r.URL.Query().Get("sec_user_id") != "author1" {
					t.Fatal("not following author")
				}
				return `{"aweme_list":[` + testVideo + `]}`
			default:
				t.Fatal("unexpected source")
			}
			return ""
		})
		page, err := c.route(Request{Op: "following"})
		if err != nil || len(page["clips"].([]*Clip)) != 1 || !page["clips"].([]*Clip)[0].Followed {
			t.Fatal("missing follow posts", err)
		}
		if !empty && (page["cursor"] != "1234" || page["more"] != true) {
			t.Fatal("did not advance cursor")
		}
		if empty && page["status"] != "followingPosts" {
			t.Fatal("missing author label")
		}
	}
}
func TestDiscoveryNoSwitchOnChallenge(t *testing.T) {
	c := discoveryClient(t, func(r *http.Request) string {
		if strings.Contains(r.URL.Path, "/follow/feed/") {
			return `{"status_code":2154,"status_msg":"安全验证"}`
		}
		return `{"status_code":0,"search_nil_info":{"search_nil_type":"verify_check"}}`
	})
	for _, op := range []string{"following", "search"} {
		if _, err := c.route(Request{Op: op, Query: "test"}); !errors.Is(err, errVerification) {
			t.Fatal("missing verification prompt")
		}
	}
}

func TestFollowingRestrictedWithLocalSelection(t *testing.T) {
	old := session
	defer func() { session = old }()
	n := 0
	session = discoveryClient(t, func(r *http.Request) string {
		n++
		switch r.URL.Path {
		case "/aweme/v1/web/tab/feed/":
			return `{"aweme_list":[` + strings.Replace(testVideo, `"author":{`, `"author":{"follow_status":2,`, 1) + "," + strings.Replace(testVideo, "421", "422", 1) + `]}`
		case "/aweme/v1/web/follow/feed/":
			return `{"status_code":8}`
		case "/aweme/v1/web/commit/follow/user/":
			return `{"status_code":0}`
		default:
			t.Fatal("unexpected alternate request")
		}
		return ""
	})
	call := func(raw string) obj {
		o, err := decode([]byte(Handle(raw)))
		if err != nil {
			t.Fatal(err)
		}
		return o
	}
	const feed = `{"Op":"following"}`
	if o := call(feed); o["status"] != "verification" || !strings.Contains(str(o["error"]), "（8）") || strings.Contains(str(o["error"]), "安全验证") {
		t.Fatal("ambiguous code should be reported without inventing a captcha")
	}
	call(`{"Op":"feed","RequireAccount":true}`)
	o := call(feed)
	rows := array(o["clips"])
	if len(rows) != 1 || str(object(rows[0])["id"]) != "421" || o["status"] != "recentFollows" || o["more"] != false || n != 3 {
		t.Fatal("only the known followed author should be returned")
	}
	if o := call(`{"Op":"following","Cursor":"42"}`); o["status"] != "verification" || len(array(o["clips"])) > 0 {
		t.Fatal("replayed first page for pagination")
	}
	call(`{"Op":"follow","Sec":"author1","UID":"1","Enable":false}`)
	if len(session.localFollows()) != 0 {
		t.Fatal("did not forget unfollowed author")
	}
	call(`{"Op":"feed","RequireAccount":true}`)
	if len(session.localFollows()) != 1 {
		t.Fatal("missing fixture")
	}
	call(`{"Op":"restore"}`)
	if len(session.localFollows()) != 0 {
		t.Fatal("cross-account data leak")
	}
}

func TestFollowingPostsDirectAndPagination(t *testing.T) {
	times := 0
	c := discoveryClient(t, func(r *http.Request) string {
		switch r.URL.Path {
		case "/aweme/v1/web/user/following/list/":
			times++
			if times == 1 {
				return `{"data":{"followings":[{"sec_uid":"author1"}],"has_more":true,"min_time":128}}`
			}
			if r.URL.Query().Get("max_time") != "128" {
				t.Fatal("wrong author cursor")
			}
			return `{"followings":[{"sec_uid":"author1"},{"sec_uid":"author2"}]}`
		case "/aweme/v1/web/aweme/post/":
			item2 := strings.Replace(strings.Replace(testVideo, "421", "422", 1), "author1", "author2", 1)
			return `{"aweme_list":[` + testVideo + "," + item2 + `]}`
		default:
			t.Fatal("unnecessary request for author browsing")
		}
		return ""
	})
	c.ownerUID, c.ownerSec = "1", "me"
	cursor := "0"
	for i, id := range []string{"421", "422"} {
		o, err := c.route(Request{Op: "followingPosts", Cursor: cursor})
		rows, _ := o["clips"].([]*Clip)
		if err != nil || len(rows) != 1 || rows[0].ID != id || o["more"] != (i == 0) {
			t.Fatal("authors or pagination incorrect", err)
		}
		cursor = str(o["cursor"])
	}
}

func TestFollowChallengeHeaderStopsImmediately(t *testing.T) {
	c := New()
	c.set("sessionid", "test")
	c.started = time.Now()
	n := 0
	c.h.Transport = mediaTransport(func(r *http.Request) (*http.Response, error) {
		n++
		res := loginReply(r, "")
		res.Header.Set("X-Vc-Bdturing-Parameters", "required")
		return res, nil
	})
	if _, err := c.route(Request{Op: "following"}); !errors.Is(err, errVerification) || n != 1 {
		t.Fatal("did not stop at verification")
	}
}
