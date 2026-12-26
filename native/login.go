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
	path := "/passport/web/get_qrcode/"
	if !poll {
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
	b, e := c.fetch(host+path+"?"+q+"&a_bogus="+url.QueryEscape(webSign(q, body)), body, typ, host+"/", ua, h)
	if c.logged() {
		c.token = ""
		return obj{"status": "3"}, nil
	}
	if e != nil {
		return nil, e
	}
	o, _ := decode(b)
	d := object(o["data"])
	if d == nil || num(d["error_code"]) != 0 {
		return nil, errors.New("抖音未允许扫码登录，请稍后再试或使用游客模式")
	}
	if !poll {
		c.token = str(d["token"])
		if c.token == "" || str(d["qrcode"]) == "" {
			return nil, errors.New("暂时无法获取二维码")
		}
		return obj{"qr": str(d["qrcode"])}, nil
	}
	if s := first(d, "redirect_url", "redirect_uri", "login_url"); s != "" {
		u, err := url.Parse(s)
		if err == nil && u.Scheme == "https" && (u.Hostname() == "douyin.com" || strings.HasSuffix(u.Hostname(), ".douyin.com")) {
			c.fetch(s, "", "", "", ua, nil)
		}
	}
	status := str(d["status"])
	if c.logged() {
		status = "3"
		c.token = ""
	}
	if status == "4" || status == "5" || d["verify_ticket"] != nil && str(d["verify_ticket"]) != "" {
		return nil, errors.New("二维码已失效或需要额外验证，请重新登录")
	}
	return obj{"status": status}, nil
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
