package livingroom

import "testing"

func TestWebVideoBridge(t *testing.T) {
	c := New()
	item := func(id, addr string) obj {
		return obj{"aweme_id": id, "video": obj{"play_addr": obj{"url_list": []any{addr}}}}
	}
	valid := item("123456789", "https://v.example.douyinvod.com/media")
	ad := item("987654321", "https://v.example.douyinvod.com/ad")
	ad["is_ads"] = true
	result, err := c.route(Request{Op: "web-recs", WebItems: []any{valid, valid, ad, item("456", "https://127.0.0.1/"), item("789", "https://douyinvod.com.invalid/"), item("910", "https://v.example.douyinvod.com:8080/test")}})
	if err != nil {
		t.Fatal(err)
	}
	rows := result["clips"].([]*Clip)
	if len(rows) != 1 || rows[0].ID != "123456789" || len(rows[0].URLs) != 1 || c.logged() {
		t.Fatal("unexpected web feed items or session")
	}
	if _, err = c.route(Request{Op: "web-recs", WebItems: make([]any, 41)}); err == nil {
		t.Fatal("accepted oversized web batch")
	}
}
