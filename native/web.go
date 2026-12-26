// Port of douyin-tv's Abogus.java wire format. GPL-3.0.
package livingroom

import (
	"crypto/rand"
	"encoding/base64"
	"encoding/binary"
	"github.com/emmansun/gmsm/sm3"
	"strconv"
	"time"
)

const ua = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"

func stream(key, src []byte) []byte {
	var s [256]byte
	for i := range s {
		s[i] = byte(255 - i)
	}
	var j byte
	for i := range s {
		j += s[i] + key[i%len(key)]
		s[i], s[j] = s[j], s[i]
	}
	j = 0
	for n := range src {
		i := byte(n + 1)
		j += s[i]
		s[i], s[j] = s[j], s[i]
		src[n] ^= s[s[i]+s[j]]
	}
	return src
}
func digest(s string) [32]byte { a := sm3.Sum([]byte(s + "dhzx")); return sm3.Sum(a[:]) }
func webSign(query, body string) string {
	q, b := digest(query), digest(body)
	a := base64.NewEncoding("ckdp1h4ZKsUB80/Mfvw36XIgR25+WQAlEi7NLboqYTOPuzmFjJnryx9HVGDaStCe")
	agent := sm3.Sum([]byte(a.EncodeToString(stream([]byte{0, 129, 14}, []byte(ua)))))
	now := uint64(time.Now().UnixMilli())
	env := "1536|747|1536|864|1536|834|1536|864|Win32"
	tail := strconv.Itoa(int(byte(now+3))) + ","
	u := [88]byte{24: 41, 26: byte((now - 1721836800000) / 1209600000), 27: 6, 28: 3, 38: 75, 44: 14, 48: q[9], 49: q[18], 51: 11, 52: b[10], 53: b[19], 55: b[4], 56: agent[11], 57: agent[21], 59: 12, 79: byte(len(env)), 84: byte(len(tail))}
	binary.LittleEndian.PutUint64(u[29:], now)
	u[35] = 129
	binary.LittleEndian.PutUint64(u[60:], now-1)
	u[66] = 3
	binary.LittleEndian.PutUint32(u[67:], 41079)
	binary.LittleEndian.PutUint32(u[71:], 6383)
	var r [44]byte
	rand.Read(r[:])
	var words [96]byte
	var check byte
	for _, v := range r[4:12] {
		check ^= v
	}
	for i, k := range []int{34, 44, 56, 61, 73, 29, 70, 45, 35, 49, 38, 66, 51, 68, 28, 48, 64, 47, 30, 71, 26, 55, 31, 69, 59, 40, 62, 63, 27, 72, 41, 74, 57, 52, 42, 39, 33, 67, 53, 43, 65, 46, 36, 24, 60, 32, 79, 80, 84, 85} {
		words[i] = u[k]
		check ^= u[k]
	}
	copy(words[50:], env+tail+string([]byte{check}))
	out := append([]byte{}, r[:12]...)
	out[0] = 1 | r[0]&170
	out[1] = 2 | r[1]&85
	out[2] = 80 | r[2]&42
	out[3] = 2 | r[3]&21
	for i, v := range r[12:] {
		x, y, z := words[3*i], words[3*i+1], words[3*i+2]
		out = append(out, v&145|x&110, v&66|y&189, v&44|z&211, x&145|y&66|z&44)
	}
	stream([]byte{211}, out[4:])
	return base64.NewEncoding("Dkdpgh2ZmsQB80/MfvV36XI1R45-WUAlEixNLwoqYTOPuzKFjJnry79HbGcaStCe").EncodeToString(out)
}
