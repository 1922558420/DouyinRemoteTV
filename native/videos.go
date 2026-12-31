// Based on douyin-tv Aweme.java and DouyinApi.java.
package livingroom

import (
	"net/url"
	"sort"
	"strconv"
	"strings"
)

type Clip struct {
	ID                                     string `json:"id"`
	Title, Author, UID, Sec, Cover, Avatar string
	URLs                                   []string
	Likes, Comments, Duration              int
	Liked, Saved, Followed                 bool
}

func num(v any) int  { x, _ := strconv.Atoi(str(v)); return x }
func yes(v any) bool { return v == true || num(v) > 0 }
func first(o obj, keys ...string) string {
	for _, k := range keys {
		if s := str(o[k]); s != "" {
			return s
		}
	}
	return ""
}

// Aweme.looksLikeAd: launch campaigns can have is_ads=false but ad_aweme_source=1.
func ad(a obj) bool {
	if yes(a["is_ads"]) || yes(a["is_ad"]) || yes(a["ad_id"]) || yes(a["is_splash_ad"]) {
		return true
	}
	for _, k := range []string{"raw_ad_data", "adv_promotion", "ad_info", "splash_ad_info"} {
		if object(a[k]) != nil {
			return true
		}
		if text, ok := a[k].(string); ok && text != "" && text != "null" && text != "0" {
			return true
		}
	}
	src := str(a["ad_aweme_source"])
	return src != "" && src != "0" && src != "false"
}
func parseClip(a obj) *Clip {
	if a == nil || ad(a) || len(array(a["images"])) > 0 || a["live_room"] != nil {
		return nil
	}
	v, u, stats := object(a["video"]), object(a["author"]), object(a["statistics"])
	x := &Clip{ID: first(a, "aweme_id", "item_id"), Title: str(a["desc"]), Author: str(u["nickname"]), UID: str(u["uid"]), Sec: str(u["sec_uid"]), Likes: num(stats["digg_count"]), Comments: num(stats["comment_count"]), Duration: num(v["duration"]), Liked: yes(a["user_digged"]), Saved: yes(a["collect_stat"]), Followed: yes(u["follow_status"])}
	if pics := array(object(u["avatar_thumb"])["url_list"]); len(pics) > 0 {
		x.Avatar = str(pics[0])
	}
	if x.ID == "" || v == nil {
		return nil
	}
	for _, k := range []string{"cover", "origin_cover"} {
		l := array(object(v[k])["url_list"])
		if len(l) > 0 {
			x.Cover = str(l[0])
			break
		}
	}
	type candidate struct {
		addr  string
		score int
	}
	var choices []candidate
	add := func(addr obj, score int) {
		for _, raw := range array(addr["url_list"]) {
			l, e := url.Parse(str(raw))
			if e != nil || l.User != nil {
				continue
			}
			h := strings.ToLower(l.Hostname())
			s := score
			if h == "www.douyin.com" || h == "aweme.snssdk.com" || h == "www.iesdouyin.com" {
				s += 100
			} else if !strings.HasSuffix(h, ".douyinvod.com") && !strings.HasSuffix(h, ".douyin.com") && !strings.HasSuffix(h, ".bytecdn.cn") && !strings.HasSuffix(h, ".zjcdn.com") {
				continue
			}
			if l.Scheme != "https" && l.Scheme != "http" {
				continue
			}
			l.Scheme = "https"
			choices = append(choices, candidate{l.String(), s})
		}
	}
	for _, r := range array(v["bit_rate"]) {
		rate := object(r)
		if rate["format"] == "dash" || yes(rate["is_h265"]) || num(rate["HDR_type"]) > 0 {
			continue
		}
		addr := object(rate["play_addr"])
		short := min(num(addr["width"]), num(addr["height"]))
		if short > 1080 {
			continue
		}
		score := short / 100
		// Start with the 720p rendition when available, including older Apple TV HD.
		if short == 720 {
			score = 13
		}
		if max(num(addr["width"]), num(addr["height"])) > 1920 {
			score -= 5
		}
		if strings.HasPrefix(str(rate["gear_name"]), "normal") {
			score += 4
		}
		add(addr, score)
	}
	add(object(v["play_addr_h264"]), 9)
	add(object(v["play_addr"]), 0)
	sort.SliceStable(choices, func(i, j int) bool { return choices[i].score > choices[j].score })
	seen := map[string]bool{}
	main, backup := 0, 0
	for _, ch := range choices {
		if seen[ch.addr] {
			continue
		}
		seen[ch.addr] = true
		if ch.score >= 100 {
			if main >= 2 {
				continue
			}
			main++
		} else {
			if backup >= 2 {
				continue
			}
			backup++
		}
		x.URLs = append(x.URLs, ch.addr)
	}
	if len(x.URLs) == 0 {
		return nil
	}
	return x
}
func clips(o obj) []*Clip {
	var result []*Clip
	seen := map[string]bool{}
	var collect func(obj, int)
	collect = func(row obj, depth int) {
		if row == nil || depth > 5 || ad(row) {
			return
		}
		if row["video"] != nil {
			if x := parseClip(row); x != nil && !seen[x.ID] {
				seen[x.ID] = true
				result = append(result, x)
			}
			return
		}
		for _, key := range []string{"aweme_info", "aweme", "item", "item_info", "aweme_detail", "data", "aweme_list", "search_item_list", "items", "feed_list"} {
			if child := object(row[key]); child != nil {
				collect(child, depth+1)
			}
			for _, v := range array(row[key]) {
				collect(object(v), depth+1)
			}
		}
	}
	collect(o, 0)
	return result
}
