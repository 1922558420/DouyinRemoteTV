// Adapted from douyin-tv's DouyinApi, Http and CookieStore. GPL-3.0.
package livingroom

import (
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/http/cookiejar"
	"net/url"
	"strings"
	"time"
)

const host = "https://www.douyin.com"

var errNetwork = errors.New("网络连接失败，请检查网络后重试")
var errVerification = errors.New("抖音要求安全验证，请在官方客户端完成验证后再试")
var errRestricted = errors.New("抖音暂未允许此请求")
var errEmptyData = errors.New("抖音返回了空响应")
var errBadData = errors.New("抖音返回的数据格式异常")
var root, _ = url.Parse(host + "/")

type obj = map[string]any

func object(x any) obj  { v, _ := x.(obj); return v }
func array(x any) []any { v, _ := x.([]any); return v }
func str(x any) string {
	if x == nil {
		return ""
	}
	return fmt.Sprint(x)
}
func decode(b []byte) (obj, error) {
	var x obj
	d := json.NewDecoder(bytes.NewReader(b))
	d.UseNumber()
	e := d.Decode(&x)
	return x, e
}

type Client struct {
	searchNext         searchPage
	authors            []string
	authorNext         string
	ownerUID, ownerSec string
	recentFollows      []followSample
	h                  *http.Client
	started            time.Time
	refreshIndex       int
	token              string
	trace, portrait    string
}

func New() *Client {
	jar, _ := cookiejar.New(nil)
	return &Client{h: &http.Client{Timeout: 10 * time.Second, Jar: jar, CheckRedirect: func(r *http.Request, via []*http.Request) error {
		if len(via) > 6 || !trusted(r.URL) {
			return http.ErrUseLastResponse
		}
		return nil
	}}}
}
func trusted(u *url.URL) bool {
	h := strings.ToLower(u.Hostname())
	return u.Scheme == "https" && (h == "douyin.com" || strings.HasSuffix(h, ".douyin.com") || h == "www.iesdouyin.com" || h == "ttwid.bytedance.com")
}
func (c *Client) cookie(name string) string {
	for _, k := range c.h.Jar.Cookies(root) {
		if k.Name == name {
			return k.Value
		}
	}
	return ""
}
func (c *Client) logged() bool { return c.cookie("sessionid") != "" || c.cookie("sessionid_ss") != "" }
func (c *Client) set(k, v string) {
	c.h.Jar.SetCookies(root, []*http.Cookie{{Name: k, Value: v, Secure: true, Path: "/"}})
}
func (c *Client) fetch(addr, body, typ, refer, agent string, headers map[string]string) ([]byte, error) {
	return c.request(addr, body, typ, refer, agent, headers, nil)
}

type responseError struct {
	status     int
	retryAfter int
}

func (e *responseError) Error() string { return fmt.Sprintf("请求失败 HTTP %d", e.status) }

// A QR confirmation may arrive as an HTTP redirect. Do not forward the
// passport request headers or POST data to the redirect destination.
func (c *Client) request(addr, body, typ, refer, agent string, headers map[string]string, location *string) ([]byte, error) {
	method := "GET"
	if typ != "" {
		method = "POST"
	}
	r, e := http.NewRequest(method, addr, strings.NewReader(body))
	if e != nil || !trusted(r.URL) {
		return nil, errors.New("地址无效")
	}
	r.Header.Set("User-Agent", agent)
	r.Header.Set("Accept-Language", "zh-CN,zh;q=0.9")
	r.Header.Set("Accept", "application/json, text/plain, */*")
	if refer != "" {
		r.Header.Set("Referer", refer)
		r.Header.Set("Origin", host)
	}
	if typ != "" {
		r.Header.Set("Content-Type", typ)
	}
	for k, v := range headers {
		r.Header.Set(k, v)
	}
	client := c.h
	if location != nil {
		single := *client
		single.CheckRedirect = func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }
		client = &single
	}
	resp, e := client.Do(r)
	if e != nil {
		return nil, errNetwork
	}
	defer resp.Body.Close()
	if resp.Header.Get("X-Vc-Bdturing-Parameters") != "" && discoveryPath(strings.TrimSuffix(strings.TrimPrefix(r.URL.Path, "/aweme/v1/web/"), "/")) {
		return nil, errVerification
	}
	if v := resp.Header.Get("X-Ms-Token"); v != "" {
		c.set("msToken", v)
	}
	if location != nil && resp.Header.Get("Location") != "" && resp.StatusCode >= 200 && resp.StatusCode < 400 {
		if u, err := resp.Location(); err == nil {
			*location = u.String()
		}
	}
	if resp.StatusCode != 200 && (location == nil || *location == "") {
		raw := resp.Header.Get("Retry-After")
		delay := num(raw)
		if when, err := http.ParseTime(raw); err == nil {
			delay = int(time.Until(when).Seconds()) + 1
		}
		return nil, &responseError{resp.StatusCode, max(0, delay)}
	}
	data, err := io.ReadAll(io.LimitReader(resp.Body, 16<<20))
	if err != nil {
		return nil, errNetwork
	}
	return data, nil
}
func (c *Client) start() {
	if time.Since(c.started) < 30*time.Minute {
		return
	}
	// A failed warm-up must not suppress initialization for the next 30 minutes.
	warm := *c
	client := *c.h
	client.Timeout = 4 * time.Second
	warm.h = &client
	_, homeErr := warm.fetch(host+"/", "", "", "", ua, map[string]string{"Accept": "text/html"})
	if c.cookie("ttwid") == "" {
		b, _ := warm.fetch("https://ttwid.bytedance.com/ttwid/union/register/", `{"aid":10006,"service":"sso.douyin.com","needFid":false,"union":true,"unionHost":"https://ttwid.bytedance.com","migrate_info":null,"fid":""}`, "application/json", "", ua, nil)
		o, _ := decode(b)
		if loc := str(o["redirect_url"]); loc != "" {
			warm.fetch(loc, "", "", "", ua, nil)
		}
	}
	if homeErr == nil && c.cookie("ttwid") != "" {
		c.started = time.Now()
	}
}
func (c *Client) base() url.Values {
	p, _ := url.ParseQuery("device_platform=webapp&aid=6383&channel=channel_pc_web&pc_client_type=1&version_code=190500&version_name=19.5.0&cookie_enabled=true&screen_width=1536&screen_height=864&browser_language=zh-CN&browser_platform=Win32&browser_name=Chrome&browser_version=131.0.0.0&browser_online=true&engine_name=Blink&engine_version=131.0.0.0&os_name=Windows&os_version=10&cpu_core_num=16&device_memory=8&platform=PC&downlink=10&effective_type=4g&round_trip_time=50")
	for k, n := range map[string]string{"webid": "webid", "uifid": "UIFID", "msToken": "msToken", "fp": "s_v_web_id", "verifyFp": "s_v_web_id"} {
		if v := c.cookie(n); v != "" {
			p.Set(k, v)
		}
	}
	return p
}
func discoveryPath(path string) bool {
	switch path {
	case "general/search/single", "follow/feed", "user/following/list", "aweme/post", "user/profile/self":
		return true
	}
	return false
}

func (c *Client) api(path, refer string, params map[string]string, form url.Values) (obj, error) {
	p := c.base()
	for k, v := range params {
		p.Set(k, v)
	}
	q := strings.ReplaceAll(p.Encode(), "+", "%20")
	body := form.Encode()
	typ := ""
	hdr := map[string]string{"x-tt-argus": "1"}
	if path == "tab/feed" && refer == "/" && form == nil {
		hdr = nil
	}
	if form != nil {
		typ = "application/x-www-form-urlencoded"
		if v := c.cookie("passport_csrf_token"); v != "" {
			hdr["X-SecSDK-CSRF-Token"] = v
		}
	}
	b, e := c.fetch(host+"/aweme/v1/web/"+path+"/?"+q+"&a_bogus="+url.QueryEscape(webSign(q, body)), body, typ, host+refer, ua, hdr)
	if e != nil {
		return nil, e
	}
	o, e := decode(b)
	if e != nil || o == nil {
		if len(bytes.TrimSpace(b)) == 0 {
			return nil, errEmptyData
		}
		return nil, errBadData
	}
	if code := str(o["status_code"]); code != "0" && code != "" {
		if discoveryPath(path) {
			switch code {
			case "2154", "10000", "8":
				// These codes alone do not establish that the phone has a challenge.
				if msg := str(o["status_msg"]); strings.Contains(msg, "验证") {
					return nil, fmt.Errorf("%w（%s）", errVerification, code)
				}
				return nil, fmt.Errorf("%w（%s）", errRestricted, code)
			case "2483", "20003":
				return nil, errors.New("抖音要求登录，请在首页选择账号或重新扫码（" + code + "）")
			}
		}
		msg := str(o["status_msg"])
		if msg == "" {
			msg = "抖音暂未允许此请求"
		}
		return nil, fmt.Errorf("%s（%s）", msg, code)
	}
	return o, nil
}
func (c *Client) feed(index int, recent string) (obj, error) {
	return c.feedAttempt(index, recent, 0)
}

func (c *Client) feedAttempt(index int, recent string, attempt int) (obj, error) {
	c.refreshIndex = max(index, c.refreshIndex+1)
	ref := "/?recommend=1"
	// Same home-page fallback as douyin-tv.
	if attempt == 1 {
		ref = "/"
	}

	p := map[string]string{"count": "18", "offset": "0", "type": "0", "max_cursor": "0", "min_cursor": "0", "refresh_index": str(c.refreshIndex), "video_type_select": "1", "aweme_publish_time": "0", "pull_type": "0", "tag_id": "", "music_id": "", "aweme_pc_rec_raw_data": `{"is_client":false,"ff_danmaku_status":1,"danmaku_switch_status":1,"is_auto_play":1,"is_full_screen":1}`}
	if index > 1 || attempt > 0 {
		p["pull_type"] = "2"
	}
	if recent != "" {
		p["recent_gid"] = recent
	}
	return c.api("tab/feed", ref, p, nil)
}
