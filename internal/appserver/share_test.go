package appserver

import (
	"encoding/base64"
	"encoding/binary"
	"math"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"strconv"
	"strings"
	"testing"
)

func TestShareCardKeepsMomentAndEscapesPublishedTitle(t *testing.T) {
	cfg := fixture(t)
	index := `<html><head>` + shareMarker + `</head><body>` + shareArrivalMarker +
		`<script src="flutter_bootstrap.js"></script></body></html>`
	write(t, filepath.Join(cfg.UIRoot, "index.html"), index)
	write(t, filepath.Join(cfg.UIRoot, "share-arrival.css"), "#rangle-share-arrival { color: white; }")
	write(t, filepath.Join(cfg.UIRoot, "share", "default.png"), "default")
	write(t, filepath.Join(cfg.UIRoot, "share", "pass", "r2.jpg"), "cover")
	write(t, filepath.Join(cfg.UIRoot, "share", "pass", "r2-1250ms.jpg"), "sampled cover")
	write(t, filepath.Join(cfg.UIRoot, "share", "pass", "r2-1320ms.jpg"), "exact cover")
	write(t, filepath.Join(cfg.UIRoot, "share", "pass", "r1-1500ms.jpg"), "previous revision cover")
	write(t, filepath.Join(cfg.UIRoot, "share", "compatible", "r2-1320ms.jpg"), "new preview")
	cfg.ShareOrigin = "https://app.example"
	cfg.ShareClip = func(id string) (ShareClip, bool) {
		switch id {
		case "pass":
			return ShareClip{Title: `パス <script>"test"</script>`, Revision: "r2", HasVideo: true, PreviewFrameRate: 25, SharePilot: true, EventDistribution: true}, true
		case "plain":
			return ShareClip{Title: "通常クリップ", Revision: "r1", HasVideo: true}, true
		case "compatible":
			return ShareClip{Title: "プレビュー更新後", Revision: "r2", ReplayViewRevision: "r1", HasVideo: true}, true
		case "model":
			return ShareClip{Title: "自由視点", Revision: "r1"}, true
		default:
			return ShareClip{}, false
		}
	}
	h, err := New(cfg)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = h.Close() })

	get := func(method, query string) *httptest.ResponseRecorder {
		t.Helper()
		request := httptest.NewRequest(method, "/demo/"+query, nil)
		request.Host = "untrusted.example"
		request.Header.Set("X-Forwarded-Host", "also-untrusted.example")
		out := httptest.NewRecorder()
		h.ServeHTTP(out, request)
		if out.Code != http.StatusOK {
			t.Fatalf("%s %s returned %d", method, query, out.Code)
		}
		return out
	}

	query := "?via=share&clip=pass&t=008440"
	card := get(http.MethodGet, query)
	body := card.Body.String()
	for _, expected := range []string{
		`content="パス &lt;script&gt;&#34;test&#34;&lt;/script&gt;"`,
		`content="8.44秒から再生できます。`,
		`content="https://app.example/demo/?clip=pass&amp;t=8440&amp;via=share"`,
		`content="https://app.example/demo/share/pass/r2.jpg"`,
		`name="rangle-share-pilot" content="pass"`,
		`src="flutter_bootstrap.js"`,
	} {
		if !strings.Contains(body, expected) {
			t.Errorf("missing %q", expected)
		}
	}
	if strings.Contains(body, "untrusted.example") || strings.Contains(body, `<script>"test"`) {
		t.Fatal("untrusted value leaked into the card")
	}
	head := get(http.MethodHead, query)
	if head.Body.Len() != 0 || head.Header().Get("Content-Length") != strconv.Itoa(len(body)) ||
		card.Header().Get("Cache-Control") != "no-store" || head.Header().Get("Cache-Control") != "no-store" {
		t.Fatal("share card HEAD or cache contract failed")
	}
	for _, omitted := range []string{"", "?clip=unknown", "?clip=pass&clip=model", "?clip=pass&generate=1"} {
		if got := get(http.MethodGet, omitted).Body.String(); got != index {
			t.Errorf("%q changed the ordinary app page", omitted)
		}
	}
	for _, withoutMoment := range []string{"?clip=pass&t=12&t=13", "?clip=pass&t=-1", "?clip=pass&t=86400001", "?clip=model&t=500"} {
		if got := get(http.MethodGet, withoutMoment).Body.String(); !strings.Contains(got, "og:title") || strings.Contains(got, "&amp;t=") {
			t.Errorf("%q did not retain just the clip card", withoutMoment)
		}
	}
	for _, query := range []string{"?clip=pass&via=event", "?clip=pass&t=8440&via=event"} {
		if got := get(http.MethodGet, query).Body.String(); !strings.Contains(got, `&amp;via=event"`) {
			t.Errorf("%q did not preserve the organizer link", query)
		}
	}
	camera := encodeTestReplayView("r2", [10]float32{-.125, .5, -1, 0, .25, .125, 0, -1, 0, 1.625})
	oldCamera := strings.Replace(camera, "r2.", "r1.", 1)
	for _, token := range []string{oldCamera, camera} {
		page := get(http.MethodGet, "?clip=compatible&t=1320&via=share&view="+token).Body.String()
		if !strings.Contains(page, "/share/compatible/r2-1320ms.jpg") ||
			!strings.Contains(page, "&amp;view="+oldCamera) || !strings.Contains(page, "1.32秒のプレーを同じ角度で見返せます。") {
			t.Fatalf("compatible replay did not keep its angle and use the updated poster: %s", page)
		}
	}
	viewLink := get(http.MethodGet, "?clip=pass&t=8440&via=share&view="+camera).Body.String()
	if annotated := get(http.MethodGet, "?clip=pass&t=8440&via=share&view="+camera+"&note="+strings.Repeat("a", 1200)).Body.String(); annotated != viewLink {
		t.Fatal("a discovery caption changed the canonical share card")
	}
	if !strings.Contains(viewLink, "&amp;view="+camera) || !strings.Contains(viewLink, "8.44秒のプレーを同じ角度で見返せます。") ||
		!strings.Contains(viewLink, `name="rangle-share-pilot" content="pass"`) {
		t.Fatal("angle landing lost its canonical link or measurement marker")
	}
	withChannel := get(http.MethodGet, "?clip=pass&t=1320&via=share&channel=qr&view="+camera).Body.String()
	if !strings.Contains(withChannel, `https://app.example/demo/?channel=qr&amp;clip=pass&amp;t=1320&amp;via=share&amp;view=`+camera) ||
		!strings.Contains(withChannel, `name="rangle-event-channel" content="qr"`) {
		t.Fatal("tracked replay lost its original event channel")
	}
	for _, query := range []string{
		"?clip=pass&via=share&channel=qr",
		"?clip=pass&t=1320&via=share&channel=qr&channel=sns",
		"?clip=pass&t=1320&via=share&channel=other",
		"?clip=plain&t=1320&via=share&channel=qr",
	} {
		if got := get(http.MethodGet, query).Body.String(); strings.Contains(got, `name="rangle-event-channel"`) || strings.Contains(got, "?channel=") {
			t.Errorf("retained unverified distribution channel in %q", query)
		}
	}
	for _, test := range []struct {
		ms, poster, alt string
	}{
		{"1320", "r2-1320ms.jpg", "通常動画の1.32秒付近"},
		{"1261", "r2-1250ms.jpg", "通常動画の1.25秒付近"},
		{"1250", "r2-1250ms.jpg", "通常動画の1.25秒付近"},
		{"1490", "r2.jpg", "の映像"},
	} {
		link := get(http.MethodGet, "?clip=pass&t="+test.ms+"&via=share&view="+camera).Body.String()
		if !strings.Contains(link, `content="https://app.example/demo/share/pass/`+test.poster+`"`) ||
			!strings.Contains(link, test.alt) || !strings.Contains(link, "&amp;t="+test.ms+"&amp;via=share&amp;view="+camera) {
			t.Errorf("incorrect timed card at %sms: %s", test.ms, link)
		}
		hasArrival := strings.Contains(link, `id="rangle-share-arrival"`)
		if hasArrival != (test.ms == "1320") {
			t.Errorf("%sms: exact frame arrival present = %v", test.ms, hasArrival)
		}
	}
	arrival := strings.Index(withChannel, `<aside id="rangle-share-arrival"`)
	if arrival < 0 || arrival > strings.Index(withChannel, `src="flutter_bootstrap.js"`) ||
		!strings.Contains(withChannel, `src="/demo/share/pass/r2-1320ms.jpg"`) ||
		!strings.Contains(withChannel, `href="/demo/share-arrival.css"`) ||
		!strings.Contains(withChannel, `<h1>パス &lt;script&gt;&#34;test&#34;&lt;/script&gt;</h1>`) {
		t.Fatal("exact share did not paint its escaped poster before Flutter")
	}
	for _, query := range []string{
		"?clip=pass&t=1320", "?clip=pass&t=1320&via=event",
		"?clip=pass&t=1320&via=share&via=share", "?clip=pass&t=1320&t=1320&via=share",
	} {
		page := get(http.MethodGet, query).Body.String()
		if strings.Contains(page, `id="rangle-share-arrival"`) || strings.Contains(page, "share-arrival.css") {
			t.Errorf("%q unexpectedly showed arrival poster", query)
		}
	}
	cardImage := httptest.NewRecorder()
	h.ServeHTTP(cardImage, httptest.NewRequest(http.MethodGet, "/demo/share/pass/r2-1320ms.jpg", nil))
	if cardImage.Code != http.StatusOK || cardImage.Body.String() != "exact cover" || cardImage.Header().Get("Content-Type") != "image/jpeg" {
		t.Fatalf("moment poster was not served as a JPEG: %d %v", cardImage.Code, cardImage.Header())
	}
	for _, query := range []string{
		"?clip=pass&view=" + camera,
		"?clip=pass&t=8440&view=" + strings.Replace(camera, "r2.", "r1.", 1),
		"?clip=pass&t=8440&view=" + camera + "&view=" + camera,
		"?clip=pass&t=8440&view=r2.short",
		"?clip=pass&t=8440&view=" + encodeTestReplayView("r2", [10]float32{0, 0, 1, 0, 0, 0, 0, 0, 1, 1}),
	} {
		if got := get(http.MethodGet, query).Body.String(); strings.Contains(got, "&amp;view=") {
			t.Errorf("retained invalid camera in %q", query)
		}
	}
	tracked := get(http.MethodGet, "?clip=pass&via=event&utm_source=local-fixture&fbclid=private-value").Body.String()
	if !strings.Contains(tracked, `name="rangle-share-pilot" content="pass"`) ||
		!strings.Contains(tracked, `clip=pass&amp;via=event"`) ||
		strings.Contains(tracked, "local-fixture") || strings.Contains(tracked, "private-value") {
		t.Fatal("inbound tracking fields affected the pilot marker or leaked into the card")
	}
	for _, query := range []string{"?clip=pass", "?clip=pass&via=event&t=bad", "?clip=plain&via=event"} {
		if got := get(http.MethodGet, query).Body.String(); !strings.Contains(got, `name="rangle-share-pilot" content=""`) {
			t.Errorf("%q did not disable landing measurement", query)
		}
	}
	for _, query := range []string{"?clip=pass&via=share", "?clip=pass&t=bad&via=event", "?clip=pass&via=event&via=share", "?clip=model&via=event"} {
		if got := get(http.MethodGet, query).Body.String(); strings.Contains(got, `&amp;via=`) {
			t.Errorf("%q kept an invalid pilot marker", query)
		}
	}
	body = get(http.MethodGet, "?clip=model").Body.String()
	if !strings.Contains(body, "https://app.example"+defaultShareImage) {
		t.Fatal("missing branded default when the clip does not have a cover")
	}
}

func encodeTestReplayView(revision string, camera [10]float32) string {
	var bytes [40]byte
	for i, value := range camera {
		binary.LittleEndian.PutUint32(bytes[i*4:], math.Float32bits(value))
	}
	return revision + "." + base64.RawURLEncoding.EncodeToString(bytes[:])
}

func TestShareCardRequiresTrustedOriginAndAssets(t *testing.T) {
	cfg := fixture(t)
	cfg.ShareClip = func(string) (ShareClip, bool) { return ShareClip{}, false }
	for _, origin := range []string{"//app.example", "http://app.example", "https://app.example/path",
		"https://user@app.example", "https://app.example?bad=1"} {
		cfg.ShareOrigin = origin
		if h, err := New(cfg); err == nil {
			_ = h.Close()
			t.Errorf("accepted untrusted origin %q", origin)
		}
	}
	cfg.ShareOrigin = "http://127.0.0.1:8080"
	if h, err := New(cfg); err == nil {
		_ = h.Close()
		t.Fatal("accepted an incomplete share-card build")
	}
}
