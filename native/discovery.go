// Search pagination and the following feed use the active profile's client.
package livingroom

import (
	"errors"
	"net/url"
	"slices"
	"sort"
	"strconv"
	"strings"
	"time"
)

type searchPage struct {
	keyword, cursor, id, backtrace string
}

func (c *Client) search(r Request) (obj, error) {
	kw := strings.TrimSpace(r.Query)
	if kw == "" {
		return nil, errors.New("请输入搜索关键词")
	}
	p := map[string]string{"search_channel": "aweme_general", "enable_history": "1", "keyword": kw,
		"search_source": "normal_search", "query_correct_type": "1", "is_filter_search": "0",
		"from_group_id": "", "offset": r.Cursor, "count": "12", "need_filter_settings": "1", "list_type": "single",
		"disable_rs": "0", "sort_type": "0", "publish_time": "0", "pc_search_top_1_params": `{"enable_ai_search_top_1":1}`}
	if r.Cursor != "0" {
		p["need_filter_settings"] = "0"
		if c.searchNext.keyword == kw && c.searchNext.cursor == r.Cursor {
			if c.searchNext.id != "" {
				p["search_id"] = c.searchNext.id
			}
			if c.searchNext.backtrace != "" {
				p["backtrace"] = c.searchNext.backtrace
			}
		}
	}
	o, err := c.api("general/search/single", "/search/"+url.PathEscape(kw)+"?type=general", p, nil)
	if err != nil {
		return nil, err
	}
	switch str(object(o["search_nil_info"])["search_nil_type"]) {
	case "verify_check", "verify_code", "risk_control", "captcha":
		return nil, errVerification
	case "need_login", "login_limit":
		return nil, errors.New("搜索需要登录，请先选择抖音账号")
	}
	biz := object(o["business_config"])
	next := object(biz["next_page"])
	offset := num(r.Cursor)
	for _, v := range []any{next["cursor"], next["offset"], o["cursor"], o["offset"]} {
		if n := num(v); n > offset {
			offset = n
			break
		}
	}
	if offset == num(r.Cursor) {
		n := max(len(array(o["data"])), len(array(o["aweme_list"])), len(array(o["search_item_list"])))
		if n == 0 {
			n = 12
		}
		offset += n
	}
	sid := first(next, "search_id")
	if sid == "" {
		sid = first(object(o["log_pb"]), "impr_id")
	}
	if sid == "" {
		sid = first(object(o["extra"]), "logid")
	}
	c.searchNext = searchPage{kw, str(offset), sid, first(next, "backtrace")}
	more, ok := biz["has_more"]
	if !ok {
		more = o["has_more"]
	}
	return obj{"clips": clips(o), "cursor": str(offset), "more": yes(more)}, nil
}

func (c *Client) following(r Request) (obj, error) {
	if !c.logged() {
		return nil, errors.New("请先扫码登录")
	}
	if strings.HasPrefix(r.Cursor, "posts:") {
		return c.followingPosts(r.Cursor)
	}
	if r.Cursor == "0" {
		c.authors = nil
	}
	p := map[string]string{"cursor": r.Cursor, "level": "1", "count": "20", "pull_type": "1",
		"refresh_type": "1", "feed_style": "0", "filter_warn": "0"}
	if r.Cursor != "0" {
		p["pull_type"] = "2"
		p["refresh_type"] = "0"
	}
	o, err := c.api("follow/feed", "/follow", p, nil)
	if err != nil && !errors.Is(err, errEmptyData) {
		return nil, err
	}
	if !c.logged() {
		return nil, errors.New("关注动态需要重新登录")
	}
	rows := clips(o)
	next := ""
	for _, k := range []string{"cursor", "max_cursor", "min_time", "max_time"} {
		if v := str(o[k]); v != "" && v != "0" && v != "-1" && v != r.Cursor {
			next = v
			break
		}
	}
	more := yes(o["has_more"]) && next != ""
	if len(rows) == 0 && !more && r.Cursor == "0" {
		return c.followingPosts("posts:0")
	}
	if err != nil {
		return nil, err
	}
	for _, row := range rows {
		row.Followed = true
	}
	return obj{"clips": rows, "cursor": next, "more": more}, nil
}

// Only use authors returned by the signed-in user's following list. Friend
// recommendations can include strangers and are not a substitute for follows.
func (c *Client) followingPosts(cursor string) (obj, error) {
	if !c.logged() {
		return nil, errors.New("请先扫码登录")
	}
	index, ok := strings.CutPrefix(cursor, "posts:")
	offset, err := strconv.Atoi(index)
	if !ok || err != nil || offset < 0 || offset > len(c.authors) {
		return nil, errors.New("请重新打开关注作者作品")
	}
	if offset == 0 {
		c.authors = nil
		c.authorNext = str(time.Now().Unix())
	}
	if offset == len(c.authors) && c.authorNext != "" {
		if err := c.loadAuthors(); err != nil {
			return nil, err
		}
	}
	var result []*Clip
	// Bound page work even for private authors or image-only pages.
	for limit := min(offset+3, len(c.authors)); offset < limit && len(result) < 6; {
		sec := c.authors[offset]
		offset++
		page, err := c.route(Request{Op: "author", Sec: sec, Cursor: "0"})
		if err != nil {
			if errors.Is(err, errVerification) || errors.Is(err, errRestricted) {
				return nil, err
			}
			if errors.Is(err, errEmptyData) {
				continue
			}
			if len(result) == 0 {
				return nil, err
			}
			offset--
			break
		}
		posts, _ := page["clips"].([]*Clip)
		for _, post := range posts[:min(3, len(posts))] {
			if post.Sec != sec {
				continue
			}
			post.Followed = true
			result = append(result, post)
		}
	}
	sort.SliceStable(result, func(i, j int) bool { return result[i].ID > result[j].ID })
	return obj{"clips": result, "cursor": "posts:" + str(offset), "more": offset < len(c.authors) || c.authorNext != "", "status": "followingPosts"}, nil
}

func (c *Client) loadAuthors() error {
	if c.ownerSec == "" {
		o, err := c.api("user/profile/self", "/", nil, nil)
		if err != nil {
			return err
		}
		for _, layer := range []obj{o, object(o["data"])} {
			for _, key := range []string{"user", "user_info"} {
				u := object(layer[key])
				uid, sec := first(u, "uid", "uid_str", "user_id_str", "user_id"), first(u, "sec_uid", "sec_user_id")
				if sec == "" || c.ownerUID != "" && uid != "" && uid != c.ownerUID {
					continue
				}
				if uid != "" {
					c.ownerUID = uid
				}
				c.ownerSec = sec
				break
			}
			if c.ownerSec != "" {
				break
			}
		}
	}
	if c.ownerSec == "" || !c.logged() {
		return errors.New("未取得当前账号的关注列表，请检查登录状态")
	}
	p := map[string]string{"user_id": c.ownerUID, "sec_user_id": c.ownerSec, "max_time": c.authorNext, "min_time": "0", "offset": "0", "count": "20", "source_type": "1", "is_top": "1"}
	o, err := c.api("user/following/list", "/user/"+url.PathEscape(c.ownerSec), p, nil)
	if err != nil {
		return err
	}
	if !c.logged() {
		return errors.New("登录已失效，请重新扫码")
	}
	if object(o["data"]) != nil && o["followings"] == nil {
		o = object(o["data"])
	}
	before := len(c.authors)
	for _, a := range array(o["followings"]) {
		if id := first(object(a), "sec_uid", "sec_user_id"); id != "" && !slices.Contains(c.authors, id) {
			c.authors = append(c.authors, id)
		}
	}
	next := str(o["min_time"])
	if yes(o["has_more"]) && num(next) > 0 && num(next) < num(c.authorNext) && len(c.authors) > before {
		c.authorNext = next
	} else {
		c.authorNext = ""
	}
	if len(c.authors) == 0 {
		return errors.New("抖音暂未返回可查看的关注列表")
	}
	return nil
}

// The session object is replaced on restore/logout. Keep the original remote
// URLs in memory, before playback.attach adds its short-lived local endpoints.
type followSample struct {
	clip Clip
	at   time.Time
}

func (c *Client) forgetAuthor(sec string) {
	c.recentFollows = slices.DeleteFunc(c.recentFollows, func(x followSample) bool { return x.clip.Sec == sec })
}
func (c *Client) rememberFollows(rows []*Clip) {
	for _, row := range rows {
		if !row.Followed || row.Sec == "" || len(row.URLs) == 0 {
			continue
		}
		c.recentFollows = slices.DeleteFunc(c.recentFollows, func(x followSample) bool { return x.clip.ID == row.ID })
		c.recentFollows = append(c.recentFollows, followSample{*row, time.Now()})
	}
	if n := len(c.recentFollows); n > 60 {
		c.recentFollows = slices.Delete(c.recentFollows, 0, n-60)
	}
}
func (c *Client) localFollows() (rows []*Clip) {
	for i := len(c.recentFollows) - 1; i >= 0; i-- {
		sample := c.recentFollows[i]
		if time.Since(sample.at) < 30*time.Minute {
			rows = append(rows, &sample.clip)
		}
	}
	return rows
}
