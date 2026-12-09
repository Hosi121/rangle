package main

import (
	"encoding/json"
	"io"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"strings"
	"testing"

	"github.com/Hosi121/rangle/internal/appserver"
	"github.com/Hosi121/rangle/internal/stream"
)

func TestOfficialEventPageServesSelectedPublishedClips(t *testing.T) {
	root := t.TempDir()
	ui := filepath.Join(root, "web")
	for path, body := range map[string]string{
		"landing.html": "Entry", "index.html": "<head><!-- rangle-share-card --></head><body><!-- rangle-share-arrival --></body>",
		"share-arrival.css": "body {}", "organizers.html": "<head><!-- rangle-organizer-pilot --></head><h1>大会の素材を確認する</h1>",
		"share/default.png": "Default", "share/winner/r1.jpg": "Winner poster",
	} {
		writeFile(t, filepath.Join(ui, path), []byte(body))
	}
	entry := func(id, title, event string) map[string]any {
		return map[string]any{
			"title": title, "sport": "バスケットボール", "preview_url": "/assets/" + id + "/r1/full/preview.webm",
			"manifest": stream.Manifest{
				Version: 1, ClipID: id, Revision: "r1", Codec: "rangle-temporal-rgs1",
				Representations: []stream.Representation{{
					ID: "full", BitrateBPS: 64, PeakDecodedBytes: 48,
					Segments: []stream.Segment{{DurationSeconds: 1, URL: "/assets/" + id + "/r1/full/model.rgs",
						SizeBytes: 8, Independent: true, SHA256: strings.Repeat("a", 64)}},
				}},
			},
			"context": map[string]any{"event": map[string]string{
				"id": event, "name": "決勝 <3x3>", "kind": "match", "information_url": "https://organizer.test/entry?match=9",
			}},
		}
	}
	document, err := json.Marshal(map[string]any{"version": 1, "clips": []any{
		entry("assist", "パスのリプレイ", "cup"), entry("winner", "決勝点", "cup"),
		entry("unselected", "候補の映像", "cup"), entry("practice", "別試合", "other"),
	}})
	if err != nil {
		t.Fatal(err)
	}
	catalogFile := filepath.Join(root, "catalog.json")
	writeFile(t, catalogFile, document)
	cfg := config{
		Web:         appserver.Config{UIRoot: ui, ShareOrigin: "https://rangle.test"},
		CatalogFile: catalogFile, AssetOrigin: "https://media.test",
		SharePilotClips: "winner, assist, practice",
	}
	logger := slog.New(slog.NewTextHandler(io.Discard, nil))
	for _, test := range []struct {
		name, selected, withdrawn string
		status                    int
	}{
		{"selected", cfg.SharePilotClips, "", 200},
		{"one withdrawn", cfg.SharePilotClips, "winner", 200},
		{"all withdrawn", cfg.SharePilotClips, "winner,assist", 404},
		{"pilot disabled", "", "", 404},
	} {
		t.Run(test.name, func(t *testing.T) {
			current := cfg
			current.SharePilotClips, current.WithdrawnClips = test.selected, test.withdrawn
			app, err := newApplication(current, logger)
			if err != nil {
				t.Fatal(err)
			}
			defer app.Close()
			request := func(method, path string) *httptest.ResponseRecorder {
				t.Helper()
				reply := httptest.NewRecorder()
				req := httptest.NewRequest(method, path, nil)
				req.Host = "spoofed.test"
				app.ServeHTTP(reply, req)
				return reply
			}
			const route = "/event/cup?utm_source=poster"
			response := request(http.MethodGet, route)
			if response.Code != test.status || response.Header().Get("Cache-Control") != "no-store" {
				t.Fatalf("event page: %d %v", response.Code, response.Header())
			}
			const organizerBase = "/demo/organizers.html"
			const organizerMeta = `name="rangle-organizer-pilot" data-event-id="cup" data-channel="qr"`
			organizer := request(http.MethodGet, organizerBase+"?channel=qr&from_event=cup")
			if organizer.Code != 200 || strings.Contains(organizer.Body.String(), organizerMeta) != (test.status == 200) {
				t.Fatal("organizer attribution must follow the published event")
			}
			multiple := test.status == 200 && test.withdrawn == ""
			var feed struct {
				Clips []struct {
					ID              string `json:"id"`
					EventHighlights bool   `json:"event_highlights"`
				}
			}
			if reply := request(http.MethodGet, "/api/v1/clips"); reply.Code != 200 || json.Unmarshal(reply.Body.Bytes(), &feed) != nil {
				t.Fatal("catalog feed was unavailable")
			}
			for _, clip := range feed.Clips {
				want := multiple && (clip.ID == "winner" || clip.ID == "assist")
				details := request(http.MethodGet, "/api/v1/clips/"+clip.ID)
				if clip.EventHighlights != want || details.Code != 200 ||
					strings.Contains(details.Body.String(), `"event_highlights":true`) != want {
					t.Fatalf("feed and detail should agree about the related event for %s", clip.ID)
				}
			}
			if test.status != 200 {
				return
			}
			head := request(http.MethodHead, route)
			if head.Code != 200 || head.Body.Len() != 0 || head.Header().Get("Content-Length") != response.Header().Get("Content-Length") {
				t.Fatal("HEAD should return the same document metadata without a body")
			}
			body := response.Body.String()
			if !strings.Contains(body, `href="/demo/organizers.html?from_event=cup" data-event-action="organizer_link_clicked"`) {
				t.Fatal("the event page should link to the organizer page in the current Web build")
			}
			for _, query := range []string{"", "?from_event=unknown&channel=qr", "?from_event=cup&channel=next", "?from_event=cup&from_event=other", "?from_event=cup&channel=qr&channel=sns"} {
				plain := request(http.MethodGet, organizerBase+query)
				if plain.Code != 200 || !strings.Contains(plain.Body.String(), "大会の素材を確認する") || strings.Contains(plain.Body.String(), `name="rangle-organizer-pilot"`) {
					t.Fatalf("generic organizer page unexpectedly tracked %q", query)
				}
			}
			if organizer.Header().Get("Cache-Control") != "no-store" {
				t.Fatal("an attributed organizer page must not be reused by another request")
			}
			const first = "clip=winner&amp;via=event"
			const second = "clip=assist&amp;via=event"
			const publicShare = `value="https://rangle.test/event/cup?channel=event-share"`
			for _, expected := range []string{`rel="canonical" href="https://rangle.test/event/cup"`, "決勝 &lt;3x3&gt;", second, `href="https://organizer.test/entry?match=9"`, publicShare} {
				if !strings.Contains(body, expected) {
					t.Errorf("event lacks %s", expected)
				}
			}
			for _, absent := range []string{"unselected", "practice", "spoofed.test", "flutter_bootstrap.js", "<video", "<3x3>"} {
				if strings.Contains(body, absent) {
					t.Errorf("unexpected event page content %s", absent)
				}
			}
			if test.withdrawn == "" {
				if index := strings.Index(body, first); index < 0 || index > strings.Index(body, second) || !strings.Contains(body, `content="https://rangle.test/demo/share/winner/r1.jpg"`) {
					t.Fatal("expected the first selected clip and its real cover in the preview")
				}
			} else if strings.Contains(body, first) || strings.Contains(body, "/share/winner/") || !strings.Contains(body, `content="https://rangle.test/demo/share/default.png"`) {
				t.Fatal("the withdrawn clip and cover must be absent from the event page")
			}
			landing := request(http.MethodGet, "/demo/?clip=assist&via=event")
			if landing.Code != 200 || !strings.Contains(landing.Body.String(), `name="rangle-share-pilot" content="assist"`) {
				t.Fatal("event clip links must keep the existing share pilot attribution")
			}
			for _, channel := range []string{"sns", "qr", "share", "event-share"} {
				page := request(http.MethodGet, "/event/cup?channel="+channel)
				if page.Code != 200 || !strings.Contains(page.Body.String(), `data-channel="`+channel+`"`) ||
					!strings.Contains(page.Body.String(), "/demo/?channel="+channel+"&amp;clip=assist&amp;via=event") ||
					!strings.Contains(page.Body.String(), `href="/demo/organizers.html?channel=`+channel+`&amp;from_event=cup"`) ||
					!strings.Contains(page.Body.String(), publicShare) {
					t.Fatalf("channel %s was not preserved in the selected clip URL", channel)
				}
				clip := request(http.MethodGet, "/demo/?channel="+channel+"&clip=assist&via=event")
				if clip.Code != 200 || !strings.Contains(clip.Body.String(), `name="rangle-event-channel" content="`+channel+`"`) {
					t.Fatal("the player must know its distribution channel")
				}
			}
			shared := request(http.MethodGet, "/demo/?clip=assist&t=500&via=share").Body.String()
			const related = `name="rangle-related-event" content="cup"`
			if strings.Contains(shared, related) != (test.withdrawn == "") {
				t.Fatal("the shared clip should offer the event list only when another clip is available")
			}
			if strings.Contains(shared, `name="rangle-next-replay"`) != (test.withdrawn == "") {
				t.Fatal("the next replay should follow the same publication rules as the event list")
			}
			qrLanding := request(http.MethodGet, "/demo/?clip=assist&via=event&channel=qr").Body.String()
			const nextMeta = `name="rangle-next-replay" content="/demo/?channel=next&amp;clip=winner&amp;start=assist&amp;via=event"`
			for _, landing := range []string{shared, qrLanding} {
				for _, meta := range []string{
					nextMeta,
					`name="rangle-next-replay-title" content="決勝点"`,
					`name="rangle-next-replay-poster" content="/demo/share/winner/r1.jpg"`,
				} {
					if strings.Contains(landing, meta) != (test.withdrawn == "") {
						t.Fatalf("the next play can only use an approved clip and thumbnail: %s", meta)
					}
				}
			}
			if test.withdrawn == "" {
				destination := request(http.MethodGet, "/demo/?channel=next&clip=winner&start=assist&via=event").Body.String()
				if !strings.Contains(destination, related) || strings.Contains(destination, `name="rangle-next-replay`) {
					t.Fatal("the last replay must offer its event without recycling the first clip")
				}
				destination = request(http.MethodGet, "/demo/?channel=next&clip=winner&start=practice&via=event").Body.String()
				if strings.Contains(destination, `name="rangle-next-replay"`) || strings.Contains(destination, `start=practice`) {
					t.Fatal("a clip from another event cannot anchor the next route")
				}
			}
			if test.withdrawn == "" {
				const next = `clip=assist&amp;via=event`
				const earlier = `clip=winner&amp;via=event`
				const previous = "ひとつ前の映像"
				const reordered = "/event/cup?channel=share&after=winner"
				after := request(http.MethodGet, reordered).Body.String()
				if n, e := strings.Index(after, next), strings.Index(after, earlier); n < 0 || e < n || !strings.Contains(after, previous) {
					t.Fatal("the later list should show alternatives before the earlier clip")
				}
				for _, path := range []string{reordered + "&after=assist", "/event/cup?channel=share&after=practice", "/event/cup?channel=qr&after=winner"} {
					ordinary := request(http.MethodGet, path).Body.String()
					if n, e := strings.Index(ordinary, next), strings.Index(ordinary, earlier); e < 0 || n < e || strings.Contains(ordinary, previous) {
						t.Fatalf("unexpected previous clip in %s", path)
					}
				}
			}
			fromFeed := request(http.MethodGet, "/event/cup?channel=feed&after=assist").Body.String()
			if strings.Contains(fromFeed, `data-channel="feed"`) != multiple {
				t.Fatal("a feed continuation requires a published event with more than one play")
			}
			if multiple {
				first := strings.Index(fromFeed, "channel=feed&amp;clip=winner&amp;via=event")
				earlier := strings.Index(fromFeed, "channel=feed&amp;clip=assist&amp;via=event")
				if first < 0 || earlier <= first || !strings.Contains(fromFeed, "ひとつ前の映像") {
					t.Fatal("the feed continuation must present a different play first")
				}
				if !strings.Contains(fromFeed, publicShare) {
					t.Fatal("the share URL must omit the earlier clip and previous channel")
				}
				for _, invalid := range []string{"", "&after=unselected", "&after=practice", "&after=winner&after=assist"} {
					plain := request(http.MethodGet, "/event/cup?channel=feed"+invalid).Body.String()
					if strings.Contains(plain, `data-channel="feed"`) || strings.Contains(plain, "ひとつ前の映像") {
						t.Fatalf("an invalid starting play should use the ordinary event page: %s", invalid)
					}
				}
			}
			for _, suffix := range []string{"?channel=qr&channel=sns", "?channel=unrecognized"} {
				page := request(http.MethodGet, "/event/cup"+suffix)
				if page.Code != 200 || !strings.Contains(page.Body.String(), `data-channel=""`) || strings.Contains(page.Body.String(), "/demo/?channel=") {
					t.Fatal("unknown or ambiguous channels should be untagged")
				}
			}
			script := request(http.MethodGet, "/event-assets/measure.js")
			if script.Code != 200 || !strings.Contains(script.Header().Get("Content-Type"), "javascript") {
				t.Fatal("small event measurement script is unavailable")
			}
			sharing := request(http.MethodGet, "/event-assets/share.js")
			if sharing.Code != 200 || !strings.Contains(sharing.Header().Get("Content-Type"), "javascript") ||
				!strings.Contains(sharing.Body.String(), "navigator.share") {
				t.Fatal("small event sharing script is unavailable")
			}
		})
	}

	t.Run("featured moment keeps its time, poster and distribution channel", func(t *testing.T) {
		featured := func(id, title, label string) map[string]any {
			row := entry(id, title, "cup")
			row["scene_url"] = "/assets/" + id + "/r1/full/scene.json"
			row["preview_frame_rate"] = 25
			row["featured_replay"] = map[string]any{"position_ms": 520, "label": label}
			return row
		}
		data, err := json.Marshal(map[string]any{"version": 1, "clips": []any{
			featured("winner", "決勝点", "最後のシュート"), featured("assist", "パスのリプレイ", "逆サイドへのパス"),
		}})
		if err != nil {
			t.Fatal(err)
		}
		for name, body := range map[string]string{
			"share/winner/r1-520ms.jpg": "Exact poster", "share/winner/r1-480ms.jpg": "Other exact poster",
			"share/assist/r1-500ms.jpg": "Nearby poster", "share/assist/r1.jpg": "Default assist poster",
			"share/winner/r1-520ms.rgs":         strings.Repeat("1", 80),
			"share/winner/r1-520ms.paused.json": `{"frame":13,"sha256":"` + strings.Repeat("a", 64) + `","source_sha256":"` + strings.Repeat("b", 64) + `"}`,
		} {
			writeFile(t, filepath.Join(ui, name), []byte(body))
		}
		current := cfg
		current.CatalogFile = filepath.Join(root, "featured-catalog.json")
		current.SharePilotClips = "winner,assist"
		writeFile(t, current.CatalogFile, data)
		app, err := newApplication(current, logger)
		if err != nil {
			t.Fatal(err)
		}
		defer app.Close()
		get := func(url string) string {
			t.Helper()
			response := httptest.NewRecorder()
			app.ServeHTTP(response, httptest.NewRequest(http.MethodGet, url, nil))
			if response.Code != 200 {
				t.Fatalf("%s returned %d", url, response.Code)
			}
			return response.Body.String()
		}
		for _, channel := range []string{"qr", "sns", "share"} {
			list := get("/event/cup?channel=" + channel)
			for _, expected := range []string{
				`channel=` + channel + `&amp;clip=winner&amp;t=520&amp;via=event`,
				`channel=` + channel + `&amp;clip=assist&amp;t=520&amp;via=event`,
				`content="https://rangle.test/demo/share/winner/r1-520ms.jpg"`,
				`<strong>最後のシュート</strong>`, `<small class="moment-time">0.52秒から</small>`,
				`src="/demo/share/assist/r1.jpg"`,
			} {
				if !strings.Contains(list, expected) {
					t.Fatalf("%s list missing %s", channel, expected)
				}
			}
			if strings.Contains(list, "r1-500ms.jpg") {
				t.Fatal("a nearby poster was substituted for the featured frame")
			}
			landing := get("/demo/?channel=" + channel + "&clip=winner&t=520&via=event")
			for _, expected := range []string{
				`aria-label="最後のシュート"`, `src="/demo/share/winner/r1-520ms.jpg"`,
				`data-paused-url="/demo/share/winner/r1-520ms.rgs"`, `name="rangle-event-channel" content="` + channel + `"`,
			} {
				if !strings.Contains(landing, expected) {
					t.Fatalf("%s landing missing %s", channel, expected)
				}
			}
		}
		for _, url := range []string{"/demo/?clip=winner&t=480&via=event", "/demo/?clip=assist&t=520&via=event"} {
			if strings.Contains(get(url), `id="rangle-share-arrival"`) {
				t.Fatalf("unexpected featured arrival artwork on %s", url)
			}
		}
		shared := get("/demo/?clip=winner&t=520&via=share")
		if !strings.Contains(shared, `aria-label="共有リプレイ"`) || strings.Contains(shared, "data-paused-url") {
			t.Fatal("ordinary fan share lost its presentation or selects a model without an angle")
		}
		for _, meta := range []string{
			`name="rangle-next-replay" content="/demo/?channel=next&amp;clip=assist&amp;start=winner&amp;t=520&amp;via=event"`,
			`name="rangle-next-replay-title" content="逆サイドへのパス"`,
			`name="rangle-next-replay-poster" content="/demo/share/assist/r1.jpg"`,
		} {
			if !strings.Contains(shared, meta) {
				t.Fatalf("next featured moment missing %s", meta)
			}
		}
		reverse := get("/demo/?clip=assist&t=520&via=share")
		if !strings.Contains(reverse, `name="rangle-next-replay-poster" content="/demo/share/winner/r1-520ms.jpg"`) {
			t.Fatal("the card should use the exact frame when published")
		}
		next := get("/demo/?channel=next&clip=winner&start=assist&t=520&via=event")
		if !strings.Contains(next, `name="rangle-event-channel" content="next"`) ||
			!strings.Contains(next, `data-paused-url="/demo/share/winner/r1-520ms.rgs"`) ||
			strings.Contains(next, `name="rangle-next-replay"`) {
			t.Fatal("the follow-up destination lost its featured frame, channel or navigation boundary")
		}
		list := get("/event/cup?channel=next&after=winner")
		if !strings.Contains(list, `data-channel="share"`) || strings.Contains(list, `href="/demo/?channel=next`) {
			t.Fatal("list selections must use the list channel")
		}
	})
}
