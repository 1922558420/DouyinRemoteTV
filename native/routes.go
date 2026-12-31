package livingroom

import (
	"encoding/json"
	"errors"
	"fmt"
	"net/url"
	"strings"
	"sync"
)

type Request struct {
	IncludeAvatar                                    bool
	Exclude                                          []string
	RequireAccount                                   bool
	Op, Query, ID, Sec, UID, Cursor, Recent, Session string
	Page, Attempt                                    int
	Enable                                           bool
}

var session = New()

// Guest recommendations have their own cookie jar. QR errors, logout and
// expired account sessions cannot poison an ongoing public feed.
var publicFeed = New()
var lock sync.Mutex

func Handle(raw string) (out string) {
	lock.Lock()
	defer lock.Unlock()
	defer func() {
		if recover() != nil {
			out = `{"error":"数据格式异常，请重试"}`
		}
	}()
	var r Request
	if json.Unmarshal([]byte(raw), &r) != nil {
		return `{"error":"请求无效"}`
	}
	if r.Op == "restore" || r.Op == "logout" {
		session = New()
		playback.clear()
	}
	client := session
	if r.Op == "feed" && !r.RequireAccount {
		client = publicFeed
	}
	x, e := client.route(r)
	// A verification challenge ends this request. Only use videos already
	// supplied to this session. Do not retry the protected operation here.
	restricted := errors.Is(e, errVerification) || errors.Is(e, errRestricted)
	if (r.Op == "following" || r.Op == "followingPosts") && restricted {
		if client.logged() && (r.Cursor == "" || r.Cursor == "0") {
			if rows := client.localFollows(); len(rows) > 0 {
				x, e = obj{"status": "recentFollows", "reason": e.Error(), "more": false, "clips": rows}, nil
			}
		}
		if e != nil && r.Op == "following" {
			e = fmt.Errorf("%w。可返回首页选择「关注作者作品」", e)
		}
	}
	if r.Op == "account" && x["status"] == "verified" {
		ids, _ := x["accountIDs"].([]string)
		for _, id := range ids {
			if uid, ok := strings.CutPrefix(id, "uid:"); ok && client.ownerUID == "" {
				client.ownerUID = uid
			}
			if sec, ok := strings.CutPrefix(id, "sec:"); ok && client.ownerSec == "" {
				client.ownerSec = sec
			}
		}
	}
	if r.Op == "account" && x["status"] == "expired" {
		session = New()
	}
	if e == nil {
		if items, ok := x["clips"].([]*Clip); ok {
			if client == session && client.logged() && x["status"] != "recentFollows" {
				client.rememberFollows(items)
			}
			playback.attach(items)
		}
	}
	if e != nil {
		x = obj{"error": e.Error()}
		if restricted {
			x["status"] = "verification"
		}
	}
	if x == nil {
		x = obj{}
	}
	x["logged"] = client != publicFeed && session.logged()
	if x["logged"] == true {
		x["session"] = session.session()
	}
	bytes, _ := json.Marshal(x)
	return string(bytes)
}
func (c *Client) route(r Request) (obj, error) {
	if r.Op == "restore" {
		var saved map[string]string
		if json.Unmarshal([]byte(r.Session), &saved) == nil {
			for k, v := range saved {
				c.set(k, v)
			}
		}
		return nil, nil
	}
	if r.Op == "account" {
		if r.IncludeAvatar {
			return c.accountWithAvatar(), nil
		}
		return c.account(), nil
	}
	if r.Op == "logout" || r.Op == "state" {
		return nil, nil
	}
	if r.Op == "feed" && r.RequireAccount && !c.logged() {
		return nil, errors.New("登录已失效，请重新扫码")
	}
	if r.Op != "poll" {
		c.start()
	}
	if r.Op == "qr" || r.Op == "poll" {
		return c.login(r.Op == "poll")
	}
	if r.Cursor == "" {
		r.Cursor = "0"
	}
	var o obj
	var e error
	var next string
	p := map[string]string{}
	switch r.Op {
	case "feed":
		if r.RequireAccount && !c.logged() {
			return nil, errors.New("登录已失效，请重新扫码")
		}
		o, e = c.feedAttempt(r.Page, r.Recent, r.Attempt)
		if r.RequireAccount && !c.logged() {
			return nil, errors.New("登录已失效，请重新扫码")
		}
		if errors.Is(e, errNetwork) || errors.Is(e, errEmptyData) || errors.Is(e, errBadData) {
			return obj{"status": "retry", "reason": e.Error()}, nil
		}
		if e != nil {
			return nil, e
		}
		rows := clips(o)
		if len(rows) == 0 {
			reason := "抖音暂未返回推荐视频"
			if len(array(o["aweme_list"])) > 0 {
				reason = "本批没有可播放的视频"
			}
			return obj{"status": "retry", "reason": reason}, nil
		}
		// Discard duplicates before allocating loopback media URLs. Repeated
		// pages must not evict the links of videos still queued for playback.
		exclude := make(map[string]bool, len(r.Exclude))
		for _, id := range r.Exclude {
			exclude[id] = true
		}
		recent := make([]string, 0, len(rows))
		fresh := rows[:0]
		for _, item := range rows {
			recent = append(recent, item.ID)
			if !exclude[item.ID] {
				fresh = append(fresh, item)
			}
		}
		return obj{"clips": fresh, "recentIDs": recent, "more": true, "cursor": str(r.Page + 1)}, nil
	case "profile":
		o, e = c.api("user/profile/other", "/user/"+url.PathEscape(r.Sec), map[string]string{"sec_user_id": r.Sec, "publish_video_strategy_type": "2", "personal_center_strategy": "1"}, nil)
		if e != nil {
			return nil, e
		}
		user := object(o["user"])
		if user == nil {
			return nil, errors.New("作者暂未开放更多资料")
		}
		return obj{"profile": obj{"description": str(user["signature"]), "followers": num(user["follower_count"]), "works": num(user["aweme_count"]), "likes": num(user["total_favorited"])}}, nil
	case "author":
		p["sec_user_id"] = r.Sec
		p["count"] = "18"
		p["max_cursor"] = r.Cursor
		p["locate_query"] = "false"
		p["publish_video_strategy_type"] = "2"
		o, e = c.api("aweme/post", "/user/"+url.PathEscape(r.Sec), p, nil)
		next = str(o["max_cursor"])
	case "comments":
		p = map[string]string{"aweme_id": r.ID, "cursor": r.Cursor, "count": "20", "item_type": "0", "cut_version": "1"}
		o, e = c.api("comment/list", "/video/"+r.ID, p, nil)
		if e != nil {
			return nil, e
		}
		rows := []obj{}
		for _, row := range array(o["comments"]) {
			a := object(row)
			if text := str(a["text"]); text != "" {
				rows = append(rows, obj{"name": str(object(a["user"])["nickname"]), "text": text, "likes": num(a["digg_count"])})
			}
		}
		return obj{"comments": rows, "cursor": str(o["cursor"]), "more": yes(o["has_more"])}, nil
	case "search":
		return c.search(r)
	case "following":
		return c.following(r)
	case "followingPosts":
		if r.Cursor == "0" {
			r.Cursor = "posts:0"
		}
		return c.followingPosts(r.Cursor)
	case "like", "save", "follow":
		if !c.logged() {
			return nil, errors.New("请先扫码登录")
		}
		action := "0"
		if r.Enable {
			action = "1"
		}
		path, ref := "commit/item/digg", "/?recommend=1"
		form := url.Values{"aweme_id": {r.ID}, "item_type": {"0"}, "type": {action}}
		if r.Op == "save" {
			path = "aweme/collect"
			form = url.Values{"aweme_id": {r.ID}, "aweme_type": {"0"}, "action": {action}}
		}
		if r.Op == "follow" {
			path = "commit/follow/user"
			ref = "/user/" + url.PathEscape(r.Sec)
			form = url.Values{"user_id": {r.UID}, "sec_user_id": {r.Sec}, "type": {action}, "from": {"19"}, "from_pre": {"0"}, "channel_id": {"0"}}
		}
		o, e = c.api(path, ref, nil, form)
		if e != nil {
			return nil, e
		}
		if str(o["status_code"]) != "0" {
			return nil, errors.New("操作未获确认")
		}
		if r.Op == "follow" && !r.Enable {
			c.forgetAuthor(r.Sec)
		}
		return nil, nil
	default:
		return nil, errors.New("未知请求")
	}
	if e != nil {
		return nil, e
	}
	return obj{"clips": clips(o), "cursor": next, "more": yes(o["has_more"]) && next != "" && next != r.Cursor}, nil
}
