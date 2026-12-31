// QR session flow adapted from douyin-tv DouyinApi.java. Never persist a pending QR.
package livingroom

import (
	"crypto/hmac"
	"crypto/rand"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"net/url"
	"slices"
	"sort"
	"strings"
	"time"
)

func randomHex(n int) string { b := make([]byte, n); rand.Read(b); return hex.EncodeToString(b) }
func hash(s string) string   { return fmt.Sprintf("%x", sha256.Sum256([]byte(s))) }
func mac(k []byte, s string) []byte {
	h := hmac.New(sha256.New, k)
	h.Write([]byte(s))
	return h.Sum(nil)
}
func encodeField(s string) string {
	b := []byte(s)
	for i := range b {
		b[i] ^= 5
	}
	return hex.EncodeToString(b)
}
func sorted(p url.Values) []string {
	var k []string
	for s := range p {
		k = append(k, s)
	}
	sort.Strings(k)
	return k
}
func plain(p url.Values, keys []string) string {
	a := []string{}
	for _, k := range keys {
		a = append(a, k+"="+p.Get(k))
	}
	return strings.Join(a, "&")
}
func (c *Client) login(poll bool) (obj, error) {
	if c.logged() {
		return c.loginReady()
	}
	path := "/passport/web/get_qrcode/"
	if !poll {
		c.token = ""
		c.trace = randomHex(4)
		c.portrait = fmt.Sprintf("%s-%s-4%s-8%s-%s.login", randomHex(4), randomHex(2), randomHex(2)[1:], randomHex(2)[1:], randomHex(6))
		c.set("biz_trace_id", c.trace)
	} else {
		if c.token == "" {
			return nil, errors.New("二维码已失效")
		}
		path = "/passport/web/check_qrconnect/"
	}
	ts := str(time.Now().UTC().Truncate(24 * time.Hour).Add(12 * time.Hour).Unix())
	now := str(time.Now().UnixMilli())
	p, _ := url.ParseQuery("passport_jssdk_version=3.4.13&passport_jssdk_type=normal&is_from_ttaccountsdk=1&aid=6383&language=zh&account_app_language=zh-CN&is_from_iesaccountsaas=1&p_ui=2.4.15&p_ca=4.0.26&p_ca_real=1.0.0.1013&account_sdk_source=web&p_js_v=3.4.13&p_js_t=pro&p_zt=3.3.34-beta.10&p_ver=1.1.4-beta.5&p_ver_real=0&p_bd=1.0.1.19-fix.01&device_platform=web_app")
	p.Set("ts", ts)
	p.Set("p_ts", now)
	p.Set("request_host", url.QueryEscape(host))
	p.Set("biz_trace_id", c.trace)
	p.Set("p_no", hash(plain(p, []string{"p_bd", "p_ca", "p_ts", "p_ver", "p_zt", "passport_jssdk_version"})))
	if fp := c.cookie("s_v_web_id"); fp != "" {
		p.Set("fp", fp)
		p.Set("verifyFp", fp)
	}
	form := url.Values{"need_logo": {"false"}, "is_new_login": {"1"}, "next": {host}, "need_short_url": {"true"}}
	typ := ""
	if poll {
		form.Set("is_frontier", "false")
		form.Set("token", c.token)
		typ = "application/x-www-form-urlencoded"
	} else {
		for k, v := range form {
			p[k] = v
		}
		form = nil
	}
	keys := sorted(p)[:10]
	p.Set("sign", hash(plain(p, keys)+"&"+plain(form, sorted(form))+"&app_key="+passportKey))
	p.Set("qs", encodeField(strings.Join(keys, ",")))
	if v := c.cookie("msToken"); v != "" {
		p.Set("msToken", v)
	}
	q := p.Encode()
	body := form.Encode()
	key := mac(mac([]byte(ts), passportKey), "\x01")
	h := map[string]string{"web-sdk-version": "1", "x-tt-passport-trace-id": c.trace, "x-tt-passport-verify-portrait": c.portrait, "x-tt-passport-aid-sign": hex.EncodeToString(mac(key, "aid=6383&path="+path+"&ts="+ts))}
	if v := c.cookie("passport_csrf_token"); v != "" {
		h["x-tt-passport-csrf-token"] = v
	}
	var location string
	b, e := c.request(host+path+"?"+q+"&a_bogus="+url.QueryEscape(webSign(q, body)), body, typ, host+"/", ua, h, &location)
	if e != nil {
		if c.logged() {
			return c.loginReady()
		}
		var failure *responseError
		if poll && errors.As(e, &failure) {
			switch failure.status {
			case 429:
				return obj{"status": "slow", "retryAfter": max(20, failure.retryAfter), "reason": "429"}, nil
			case 408, 500, 502, 503, 504:
				return obj{"status": "retry", "retryAfter": max(12, failure.retryAfter)}, nil
			}
		}
		if poll && errors.Is(e, errNetwork) {
			return obj{"status": "retry"}, nil
		}
		return nil, e
	}
	o, _ := decode(b)
	if o == nil && location == "" {
		if c.logged() {
			return c.loginReady()
		}
		if poll {
			return obj{"status": "retry"}, nil
		}
		return nil, errors.New("未收到登录状态，请稍后重试")
	}
	return c.loginResponse(o, location, poll)
}

func (c *Client) loginReady() (obj, error) {
	c.token = ""
	return obj{"status": "received"}, nil
}

func (c *Client) loginResponse(o obj, location string, poll bool) (obj, error) {
	d := object(o["data"])
	field := func(keys ...string) string {
		for _, layer := range []obj{object(d["data"]), d, o} {
			if s := first(layer, keys...); s != "" {
				return s
			}
		}
		return ""
	}
	code := num(field("error_code"))
	status := strings.ToLower(field("status"))
	if status == "" {
		status = strings.ToLower(field("status_code"))
	}
	if poll && location == "" {
		location = field("redirect_url", "redirect_uri", "login_url")
	}
	if poll && location != "" {
		u, err := root.Parse(location)
		if err != nil || !loginURL(u) {
			return nil, errors.New("登录跳转地址无效，请重新扫码")
		}
		// Each hop gets a fresh GET and only cookies scoped to that host.
		for hop := 0; hop < 6; hop++ {
			var next string
			_, err = c.request(u.String(), "", "", host+"/", ua, map[string]string{"Accept": "text/html,application/xhtml+xml"}, &next)
			if err != nil {
				if c.logged() {
					return c.loginReady()
				}
				return nil, errors.New("手机已确认，电视连接登录服务失败，请重试")
			}
			if next == "" {
				break
			}
			u, err = url.Parse(next)
			if err != nil || !loginURL(u) {
				return nil, errors.New("登录跳转地址无效，请重新扫码")
			}
		}
		status = "confirmed"
	}
	if c.logged() {
		return c.loginReady()
	}
	if poll && (status == "4" || status == "5" || status == "expired" || status == "cancelled" || status == "canceled" || status == "refused") {
		c.token = ""
		return nil, errors.New("二维码已过期或登录已取消，请重新扫码")
	}
	if poll && code == 7 {
		return obj{"status": "slow", "retryAfter": max(10, num(field("retry_time", "retry_after")))}, nil
	}
	if code == 2046 || field("verify_ticket") != "" || field("account_flow") == "verify" {
		return obj{"status": "verify"}, nil
	}
	switch status {
	case "3", "confirm", "confirmed":
		// Some confirmations only establish the web session on the next home request.
		c.fetch(host+"/", "", "", host+"/", ua, map[string]string{"Accept": "text/html,application/xhtml+xml"})
		if c.logged() {
			return c.loginReady()
		}
		return obj{"status": "confirmed"}, nil
	case "2", "scan", "scanned":
		return obj{"status": "scanned"}, nil
	}
	if code == 2156 {
		detail := strings.ToLower(field("description", "error_description", "error_msg", "message"))
		contains := func(words ...string) bool {
			for _, word := range words {
				if strings.Contains(detail, word) {
					return true
				}
			}
			return false
		}
		switch {
		case contains("过期", "失效", "expired"):
			c.token = ""
			return nil, errors.New("二维码已失效（2156），请重新扫码或先看游客推荐")
		case contains("取消", "拒绝", "失败", "禁止", "风险", "异常", "invalid", "cancel", "denied", "refused", "failed", "blocked"):
			c.token = ""
			return nil, errors.New("扫码登录未完成（2156），请查看手机提示或先看游客推荐")
		case poll && contains("验证", "verify"):
			return obj{"status": "verify"}, nil
		case poll && contains("频繁", "太快", "限流", "too many", "rate limit"):
			return obj{"status": "slow", "reason": "2156", "retryAfter": max(20, num(field("retry_time", "retry_after")))}, nil
		case poll && c.token != "":
			// No explicit refusal, expiry or session. Preserve this QR only for
			// a bounded follow-up in the UI, never treat this as authentication.
			return obj{"status": "pending", "reason": "2156", "retryAfter": max(3, num(field("retry_time", "retry_after")))}, nil
		default:
			c.token = ""
			return nil, errors.New("扫码登录未完成（2156），请稍后再试")
		}
	}
	if code != 0 {
		return nil, fmt.Errorf("抖音未允许登录（%d），请稍后再试", code)
	}
	if !poll {
		qr, token := field("qrcode"), field("token")
		if token == "" || qr == "" {
			return nil, errors.New("暂时无法获取二维码")
		}
		c.token = token
		ttl := num(field("expire_time"))
		if ttl > 1_000_000_000_000 {
			ttl /= 1000
		}
		if ttl > 1_000_000_000 {
			ttl -= int(time.Now().Unix())
		}
		if ttl <= 0 || ttl > 300 {
			ttl = 60
		}
		return obj{"qr": qr, "ttl": ttl}, nil
	}
	return obj{"status": "waiting"}, nil
}

func loginURL(u *url.URL) bool {
	return u.User == nil && u.Port() == "" && u.Scheme == "https" && (u.Hostname() == "douyin.com" || strings.HasSuffix(u.Hostname(), ".douyin.com"))
}

// A local cookie alone does not establish that Douyin still accepts the session.
func (c *Client) account() obj {
	if !c.logged() {
		return obj{"status": "guest"}
	}
	b, err := c.fetch(host+"/passport/account/info/v2/?aid=6383", "", "", host+"/", ua, nil)
	o, _ := decode(b)
	d := object(o["data"])
	expired := err == nil && str(d["error_code"]) == "13"
	if err == nil && num(d["error_code"]) == 0 && str(o["message"]) != "error" && hasIdentity(d) {
		return accountInfo(d)
	}
	if c.logged() {
		profile, e := c.api("user/profile/self", "/", nil, nil)
		if e == nil {
			for _, layer := range []obj{profile, object(profile["data"])} {
				for _, key := range []string{"user", "user_info"} {
					user := object(layer[key])
					if hasIdentity(user) {
						return accountInfo(user)
					}
				}
			}
		}
	}
	// Check the authenticated self profile before discarding a newly issued session.
	if expired {
		return obj{"status": "expired"}
	}
	return obj{"status": "unknown"}
}

func accountIDs(user obj) []string {
	var ids []string
	for _, k := range []string{"user_id_str", "user_id", "uid", "uid_str", "sec_uid", "sec_user_id"} {
		v := strings.TrimSpace(str(user[k]))
		if v == "" || v == "0" || v == "-1" {
			continue
		}
		prefix := "uid:"
		if strings.HasPrefix(k, "sec_") {
			prefix = "sec:"
		}
		if !slices.Contains(ids, prefix+v) {
			ids = append(ids, prefix+v)
		}
	}
	return ids
}
func hasIdentity(user obj) bool { return len(accountIDs(user)) > 0 }

// Only use first-party profile image URLs. Images are fetched without any account cookies.
func avatarURLs(user obj) []string {
	var results []string
	for _, key := range []string{"avatar_medium", "avatar_larger", "avatar_thumb", "avatar_url", "avatar", "avatar_small", "avatar_big"} {
		field := user[key]
		values := []any{field}
		if m := object(field); m != nil {
			values = append([]any{m["url"]}, array(m["url_list"])...)
		}
		for _, value := range values {
			raw, ok := value.(string)
			if !ok || len(raw) > 4096 {
				continue
			}
			if strings.HasPrefix(raw, "//") {
				raw = "https:" + raw
			}
			u, e := url.Parse(raw)
			if e != nil || u.User != nil || u.Port() != "" || (u.Scheme != "https" && u.Scheme != "http") {
				continue
			}
			name := strings.ToLower(u.Hostname())
			for _, domain := range []string{"douyin.com", "douyinpic.com", "douyincdn.com", "byteacctimg.com", "bytedance.com", "byteimg.com", "pstatp.com", "snssdk.com", "amemv.com", "toutiaoimg.com", "tiktokcdn.com", "ibytedtos.com", "zjcdn.com"} {
				if name == domain || strings.HasSuffix(name, "."+domain) {
					u.Scheme = "https"
					if !slices.Contains(results, u.String()) {
						results = append(results, u.String())
					}
					if len(results) == 4 {
						return results
					}
					break
				}
			}
		}
	}
	return results
}
func accountInfo(user obj) obj {
	return obj{"status": "verified", "nickname": first(user, "nickname", "screen_name", "name"), "accountIDs": accountIDs(user), "avatars": avatarURLs(user)}
}

// Some passport responses omit the avatar. Never attach someone else's
// profile or undo a successful verification on a temporary profile failure.
func (c *Client) accountWithAvatar() obj {
	a := c.account()
	if a["status"] != "verified" || len(a["avatars"].([]string)) > 0 && a["nickname"] != "" {
		return a
	}
	ids := a["accountIDs"].([]string)
	profile, err := c.api("user/profile/self", "/", nil, nil)
	if err != nil {
		return a
	}
	for _, layer := range []obj{profile, object(profile["data"])} {
		for _, key := range []string{"user", "user_info"} {
			u := object(layer[key])
			other := accountIDs(u)
			if !slices.ContainsFunc(other, func(v string) bool { return slices.Contains(ids, v) }) {
				continue
			}
			if a["nickname"] == "" {
				a["nickname"] = first(u, "nickname", "screen_name", "name")
			}
			if urls := avatarURLs(u); len(urls) > 0 {
				a["avatars"] = urls
			}
			for _, v := range other {
				if !slices.Contains(ids, v) {
					ids = append(ids, v)
				}
			}
			a["accountIDs"] = ids
			return a
		}
	}
	return a
}

func (c *Client) session() string {
	if !c.logged() {
		return ""
	}
	m := map[string]string{}
	for _, k := range c.h.Jar.Cookies(root) {
		m[k.Name] = k.Value
	}
	b, _ := json.Marshal(m)
	return string(b)
}

const passportKey = "163e7ce78d58971a41f5b969996d85c2"
