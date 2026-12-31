package livingroom

import (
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
			return `{"status_code":2154}`
		}
		return `{"status_code":0,"search_nil_info":{"search_nil_type":"verify_check"}}`
	})
	for _, op := range []string{"following", "search"} {
		if _, err := c.route(Request{Op: op, Query: "test"}); err != errVerification {
			t.Fatal("missing verification prompt")
		}
	}
}
