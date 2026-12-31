package livingroom

import (
	"io"
	"net/http"
	"strings"
	"testing"
)

func loginReply(r *http.Request, body string) *http.Response {
	return &http.Response{Request: r, StatusCode: 200, Header: http.Header{}, Body: io.NopCloser(strings.NewReader(body))}
}

func TestLoginPhases(t *testing.T) {
	for _, tc := range []struct{ body, want string }{
		{`{"data":{"status":1}}`, "waiting"},
		{`{"data":{"data":{"status":"scanned"}}}`, "scanned"},
		{`{"status_code":2,"data":{}}`, "scanned"},
		{`{"status":"3"}`, "confirmed"},
		{`{"data":{"error_code":2046}}`, "verify"},
		{`{"data":{"status":"expired"}}`, ""},
		{`{"data":{"error_code":4031}}`, ""},
		{`{"data":{"redirect_url":"//www.douyin.com.example.org/login"}}`, ""},
		{`{"redirect_url":"http://www.douyin.com/login"}`, ""},
	} {
		c := New()
		c.h.Transport = mediaTransport(func(r *http.Request) (*http.Response, error) {
			if r.URL.String() != root.String() {
				t.Fatal("unexpected request")
			}
			return loginReply(r, ""), nil
		})
		o, _ := decode([]byte(tc.body))
		res, err := c.loginResponse(o, "", true)
		if (err != nil) != (tc.want == "") || str(res["status"]) != tc.want || c.logged() || c.session() != "" {
			t.Errorf("%s: wanted %s, got %v (%v)", tc.body, tc.want, res, err)
		}
	}
}

func TestLoginCompletion(t *testing.T) {
	for _, useLocation := range []bool{false, true} {
		c := New()
		c.token = "demo"
		c.h.Transport = mediaTransport(func(r *http.Request) (*http.Response, error) {
			res := loginReply(r, "")
			switch r.URL.Path {
			case "/passport/web/check_qrconnect/":
				if !useLocation {
					return loginReply(r, `{"data":{"data":{"redirect_uri":"/finish"}}}`), nil
				}
				res.StatusCode = 302
				res.Header.Set("Location", "//www.douyin.com/finish")
			case "/finish":
				if r.Method != "GET" || r.Header.Get("x-tt-passport-aid-sign") != "" {
					t.Fatal("forwarded login POST or headers")
				}
				res.StatusCode = 302
				res.Header.Set("Location", "/done")
			case "/done":
				res.Header.Add("Set-Cookie", "sessionid_ss=mock; Secure; Path=/")
			case "/passport/account/info/v2/":
				return loginReply(r, `{"message":"success","data":{"user_id":123,"screen_name":"demo"}}`), nil
			default:
				t.Fatal("unexpected request")
			}
			return res, nil
		})
		if _, err := c.login(true); err != nil || !c.logged() || c.token != "" {
			t.Fatal("login not completed", err)
		}
		if r, err := c.login(false); err != nil || r["qr"] != nil {
			t.Fatal("reissued QR while signed in")
		}
		restored := New()
		restored.h.Transport = c.h.Transport
		restored.route(Request{Op: "restore", Session: c.session()})
		if a := restored.account(); a["status"] != "verified" || a["nickname"] != "demo" {
			t.Fatal("account not restored")
		}
	}
}

func TestAccountVerification(t *testing.T) {
	for _, tc := range []struct{ passport, profile, want string }{
		{`{"data":{"error_code":13,"user_id":0}}`, "", "expired"},
		{`{"data":{"error_code":13}}`, `{"user":{"uid":"123"}}`, "verified"},
		{`{"message":"error"}`, `{"status_code":0,"data":{"user_info":{"uid":"321","nickname":"demo"}}}`, "verified"},
		{`{"data":{"user_id":0}}`, "", "unknown"},
		{"", "", "unknown"},
	} {
		c := New()
		c.set("sessionid", "mock")
		c.h.Transport = mediaTransport(func(r *http.Request) (*http.Response, error) {
			if r.URL.Path == "/passport/account/info/v2/" {
				return loginReply(r, tc.passport), nil
			}
			return loginReply(r, tc.profile), nil
		})
		if status := c.account()["status"]; status != tc.want {
			t.Errorf("got %s, want %s", status, tc.want)
		}
	}
}

func TestPollNetworkFailureKeepsPendingCode(t *testing.T) {
	c := New()
	c.token = "pending"
	c.h.Transport = mediaTransport(func(*http.Request) (*http.Response, error) { return nil, io.ErrUnexpectedEOF })
	result, err := c.login(true)
	if err != nil || result["status"] != "retry" || c.logged() || c.token != "pending" {
		t.Fatal("interrupted poll lost QR state")
	}
}

func TestScanCooldownAndConfirmation(t *testing.T) {
	c := New()
	c.token = "demo"
	for _, step := range []struct{ body, phase string }{
		{`{"data":{"status":"scanned"}}`, "scanned"},
		{`{"data":{"error_code":7,"retry_time":32}}`, "slow"},
		{`{"data":{"error_code":2156,"description":"请在手机上完成验证"}}`, "verify"},
		{`{"data":{"account_flow":"verify"}}`, "verify"},
	} {
		o, _ := decode([]byte(step.body))
		res, err := c.loginResponse(o, "", true)
		if err != nil || res["status"] != step.phase || c.token != "demo" || c.logged() {
			t.Fatal("lost pending QR state", step.phase)
		}
		if step.phase == "slow" && res["retryAfter"] != 32 {
			t.Fatal("ignored retry delay")
		}
	}
	c.h.Transport = mediaTransport(func(r *http.Request) (*http.Response, error) {
		resp := loginReply(r, "")
		resp.Header.Set("Set-Cookie", "sessionid=mock; Path=/; Secure")
		return resp, nil
	})
	if _, err := c.loginResponse(obj{"data": obj{"redirect_url": "/complete"}}, "", true); err != nil || !c.logged() || c.token != "" {
		t.Fatal("missed delayed callback")
	}
}
func TestQRExpiry(t *testing.T) {
	c := New()
	reply, err := c.loginResponse(obj{"data": obj{"token": "demo", "qrcode": "mock", "expire_time": 48}}, "", false)
	if err != nil || reply["ttl"] != 48 {
		t.Fatal("expiry ignored")
	}
}

func TestPending2156AndMultiHopSession(t *testing.T) {
	c := New()
	c.token = "demo"
	polls := 0
	c.h.Transport = mediaTransport(func(r *http.Request) (*http.Response, error) {
		reply := loginReply(r, "")
		switch r.URL.Path {
		case "/passport/web/check_qrconnect/":
			if r.FormValue("token") != "demo" {
				t.Fatal("lost original QR")
			}
			polls++
			if polls == 1 {
				return loginReply(r, `{"data":{"error_code":2156,"description":"系统繁忙","retry_after":14}}`), nil
			}
			reply.StatusCode = 302
			reply.Header.Set("Location", "/hop")
			reply.Header.Set("Set-Cookie", "sessionid=partial; Path=/; Secure")
		case "/hop":
			if r.Method != "GET" || c.cookie("sessionid") != "partial" {
				t.Fatal("incomplete first hop")
			}
			reply.StatusCode = 302
			reply.Header.Set("Location", "/finish")
			reply.Header.Set("Set-Cookie", "sessionid=middle; Path=/; Secure")
		case "/finish":
			reply.Header.Set("Set-Cookie", "sessionid=complete; Path=/; Secure")
		default:
			t.Fatal("unexpected request")
		}
		return reply, nil
	})
	first, err := c.login(true)
	if err != nil || first["status"] != "pending" || first["retryAfter"] != 14 || c.logged() || c.session() != "" {
		t.Fatal("ambiguous 2156 advanced session")
	}
	if _, err = c.login(true); err != nil || c.cookie("sessionid") != "complete" || c.token != "" {
		t.Fatal("missed final session")
	}
}

func TestQRRejectAndCooldown(t *testing.T) {
	for _, desc := range []string{"已拒绝", "二维码失效", "验证失败", "用户取消", "设备风险", "expired"} {
		c := New()
		c.token = "demo"
		if _, err := c.loginResponse(obj{"data": obj{"error_code": 2156, "description": desc}}, "", true); err == nil || c.token != "" || c.logged() {
			t.Fatal("refusal should end this attempt", desc)
		}
	}
	for _, tc := range []struct {
		code  int
		phase string
	}{{429, "slow"}, {503, "retry"}, {502, "retry"}} {
		c := New()
		c.token = "demo"
		c.h.Transport = mediaTransport(func(r *http.Request) (*http.Response, error) {
			reply := loginReply(r, "")
			reply.StatusCode = tc.code
			reply.Header.Set("Retry-After", "47")
			return reply, nil
		})
		res, err := c.login(true)
		if err != nil || res["status"] != tc.phase || res["retryAfter"] != 47 || c.token != "demo" || c.logged() {
			t.Fatal("cooldown ignored", tc.code)
		}
	}
}

func TestVerifiedAccountCards(t *testing.T) {
	for _, tt := range []struct{ passport, self, id, avatar string }{
		{`{"data":{"user_id":987654321234567891,"avatar_url":"https://p3-passport.byteacctimg.com/a.jpeg"}}`, "", "uid:987654321234567891", "https://p3-passport.byteacctimg.com/a.jpeg"},
		{`{"data":{"user_id":1}}`, `{"user":{"uid":"1","avatar_medium":{"url_list":["http://p3.douyinpic.com/pic.jpg"]}}}`, "uid:1", "https://p3.douyinpic.com/pic.jpg"},
		{`{"data":{"user_id_str":"123","avatar_url":"https://douyinpic.com.invalid/path"}}`, `{"user":{"uid":"456","avatar_url":"https://p3.douyinpic.com/other"}}`, "uid:123", ""},
		{`{"data":{"user_id":0,"sec_uid":"real","avatar_thumb":{"url_list":["//p3.douyinpic.com/me"]}}}`, "", "sec:real", "https://p3.douyinpic.com/me"},
	} {
		c := New()
		c.set("sessionid", "dummy")
		c.h.Transport = mediaTransport(func(r *http.Request) (*http.Response, error) {
			if r.URL.Path == "/passport/account/info/v2/" {
				return loginReply(r, tt.passport), nil
			}
			return loginReply(r, tt.self), nil
		})
		a := c.accountWithAvatar()
		if a["status"] != "verified" || a["accountIDs"].([]string)[0] != tt.id {
			t.Fatal("identity not preserved")
		}
		urls := a["avatars"].([]string)
		if tt.avatar == "" && len(urls) != 0 || tt.avatar != "" && (len(urls) == 0 || urls[0] != tt.avatar) {
			t.Fatal("incorrect avatar selection")
		}
	}
}
