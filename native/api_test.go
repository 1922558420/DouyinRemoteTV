package livingroom

import (
	"os"
	"strings"
	"testing"
	"time"
)

func TestLive(t *testing.T) {
	if os.Getenv("LIVE") == "" {
		t.Skip()
	}
	c := New()
	start := time.Now()
	c.start()
	t.Log("bootstrap", time.Since(start))
	var ids []string
	for page := 1; page <= 3; page++ {
		o, e := c.feed(page, strings.Join(ids[max(0, len(ids)-20):], ","))
		if e != nil {
			t.Fatal(e)
		}
		rows := clips(o)
		t.Log("page", page, "raw", len(array(o["aweme_list"])), "clips", len(rows), "elapsed", time.Since(start))
		for _, x := range rows {
			ids = append(ids, x.ID)
		}
		if page == 1 && len(rows) > 0 {
			t.Log("first routes", len(rows[0].URLs), strings.HasPrefix(rows[0].URLs[0], host))
			a, e := c.api("comment/list", "/video/"+ids[0], map[string]string{"aweme_id": ids[0], "cursor": "0", "count": "20", "item_type": "0", "cut_version": "1"}, nil)
			t.Log("comments", len(array(a["comments"])), e)
		}
		time.Sleep(time.Second)
	}
	if len(ids) == 0 {
		t.Fatal("no playable videos")
	}
}
func TestParser(t *testing.T) {
	a, e := decode([]byte(`{"aweme_list":[{"aweme_id":"1","video":{"bit_rate":[{"format":"dash","play_addr":{"url_list":["https://www.douyin.com/dash"]}},{"format":"mp4","play_addr":{"url_list":["https://v1.douyinvod.com/video","https://www.douyin.com/play/"]}}]}},{"aweme_id":"2","is_ads":true,"video":{"play_addr":{"url_list":["https://www.douyin.com/ad"]}}}]}`))
	v := clips(a)
	if e != nil || len(v) != 1 || len(v[0].URLs) != 2 || v[0].URLs[0] != "https://www.douyin.com/play/" {
		t.Fatal(v, e)
	}
}
func TestQR(t *testing.T) {
	if os.Getenv("LIVE") == "" {
		t.Skip()
	}
	c := New()
	c.start()
	o, e := c.login(false)
	if e != nil {
		t.Fatal(e)
	}
	t.Log("QR payload length", len(str(o["qr"])))
	_, e = c.login(true)
	if e != nil {
		t.Fatal(e)
	}
}

func TestLiveRoutes(t *testing.T) {
	if os.Getenv("LIVE") == "" {
		t.Skip()
	}
	c := New()
	o, err := c.route(Request{Op: "feed", Page: 1})
	if err != nil {
		t.Fatal(err)
	}
	v, _ := o["clips"].([]*Clip)
	if len(v) == 0 {
		t.Fatal("empty feed")
	}
	x := v[0]
	a, err := c.route(Request{Op: "author", Sec: x.Sec})
	if err != nil {
		t.Log("author", err)
	} else {
		t.Log("author video count", len(a["clips"].([]*Clip)))
	}
	r, err := c.route(Request{Op: "search", Query: "风景"})
	if err != nil {
		t.Log("guest search", err)
	} else {
		t.Log("search video count", len(r["clips"].([]*Clip)))
	}
}
func TestAccount(t *testing.T) {
	if session.logged() {
		t.Fatal("unexpected login")
	}
	for _, op := range []string{"like", "save", "follow", "following"} {
		c := New()
		c.started = time.Now()
		if _, err := c.route(Request{Op: op}); err == nil {
			t.Fatal("missing login guard")
		}
	}
	s, _ := decode([]byte(Handle(`{"Op":"restore","Session":"{\"sessionid\":\"mock\"}"}`)))
	if s["logged"] != true {
		t.Fatal("missing restored session")
	}
	s, _ = decode([]byte(Handle(`{"Op":"logout"}`)))
	if s["logged"] != false || s["session"] != nil {
		t.Fatal("session after logout")
	}
}
func TestOpeningCampaign(t *testing.T) {
	a := obj{"aweme_id": "1", "is_ads": false, "ad_aweme_source": 1, "video": obj{"play_addr": obj{"url_list": []any{"https://www.douyin.com/normal"}}}}
	if parseClip(a) != nil {
		t.Fatal("opening ad")
	}
	a["ad_aweme_source"] = "0"
	if parseClip(a) == nil {
		t.Fatal("ordinary post")
	}
	for _, field := range []string{"raw_ad_data", "adv_promotion", "ad_info"} {
		a[field] = obj{}
		if parseClip(a) != nil {
			t.Fatal(field)
		}
		delete(a, field)
	}
}
func TestRecordedPage(t *testing.T) {
	name := os.Getenv("RECORDED_PAGE")
	if name == "" {
		t.Skip()
	}
	b, e := os.ReadFile(name)
	if e != nil {
		t.Fatal(e)
	}
	o, e := decode(b)
	if e != nil {
		t.Fatal(e)
	}
	rows := clips(o)
	t.Log("raw", len(array(o["aweme_list"])), "filtered", len(rows))
	if len(rows) != 6 {
		t.Fatal("incorrect filtering")
	}
	for _, x := range rows {
		if x.ID == "7720861201596452137" {
			t.Fatal("launch campaign was not filtered")
		}
	}
}
