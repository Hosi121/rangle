package main

import (
	"encoding/json"
	"io"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"net/url"
	"path/filepath"
	"slices"
	"strings"
	"testing"
)

func TestWithdrawnClipStopsServingWithoutChangingPublishedBytes(t *testing.T) {
	const legacyPreview = "/previews/legacy.webm"
	cfg, removed, assets := publishedFixtureWithPreview(t, legacyPreview)
	ui := t.TempDir()
	cfg.Web.UIRoot = ui
	cfg.Web.ShareOrigin = "https://rangle.test"
	cfg.SharePilotClips = "demo,demo-next,already-unlisted"
	const oldPreview = "/assets/demo/previous-v1/full/preview.webm"
	const oldPoster = "/share/demo/previous-v1.jpg"
	const oldMomentPoster = "/share/demo/previous-v1-1320ms.jpg"
	files := map[string]string{
		"/index.html":        "<!doctype html><html><head><title>RANGLE</title><!-- rangle-share-card --></head><body>Feed</body></html>",
		"/landing.html":      "RANGLE",
		"/share/default.png": "default poster",
		legacyPreview:        "withdrawn video", oldPreview: "older video", oldPoster: "older poster",
		oldMomentPoster: "older frame from the video",
		"/assets/demo-next/synthetic-v1/low/preview.webm": "retained video",
		"/share/demo-next/synthetic-v1.jpg":               "retained poster",
	}
	for path, data := range files {
		writeFile(t, filepath.Join(ui, strings.TrimPrefix(path, "/")), []byte(data))
	}
	retained := removed
	retained.ClipID = "demo-next"
	retained.Representations = slices.Clone(removed.Representations)
	for i := range retained.Representations {
		representation := &retained.Representations[i]
		representation.Segments = slices.Clone(representation.Segments)
		if representation.InitURL != "" {
			old := representation.InitURL
			representation.InitURL = strings.Replace(old, "/demo/", "/demo-next/", 1)
			writeFile(t, filepath.Join(cfg.AssetRoot, strings.TrimPrefix(representation.InitURL, "/")), assets[old])
		}
		for j := range representation.Segments {
			segment := &representation.Segments[j]
			old := segment.URL
			segment.URL = strings.Replace(old, "/demo/", "/demo-next/", 1)
			writeFile(t, filepath.Join(cfg.AssetRoot, strings.TrimPrefix(segment.URL, "/")), assets[old])
		}
	}
	data, err := json.Marshal(map[string]any{"version": 1, "clips": []any{
		map[string]any{"title": "Withdrawn play", "sport": "basketball", "preview_url": legacyPreview, "manifest": removed},
		map[string]any{"title": "Retained play", "sport": "basketball", "preview_url": "/assets/demo-next/synthetic-v1/low/preview.webm", "manifest": retained},
	}})
	if err != nil {
		t.Fatal(err)
	}
	writeFile(t, cfg.CatalogFile, data)
	logger := slog.New(slog.NewTextHandler(io.Discard, nil))
	open := func(config config) (*application, *httptest.Server) {
		t.Helper()
		app, err := newApplication(config, logger)
		if err != nil {
			t.Fatal(err)
		}
		t.Cleanup(func() { _ = app.Close() })
		server := httptest.NewServer(app)
		t.Cleanup(server.Close)
		return app, server
	}
	baselineConfig := cfg
	baselineConfig.SharePilotClips = "demo,demo-next"
	_, baseline := open(baselineConfig)
	timedLink := "/demo/?clip=demo&t=40&via=share"
	removedAsset := removed.Representations[0].Segments[0].URL
	retainedAsset := retained.Representations[0].Segments[0].URL
	for _, path := range []string{timedLink, legacyPreview, "/demo" + legacyPreview, "/demo" + oldPreview,
		"/demo" + oldPoster, "/demo" + oldMomentPoster, removed.URL(), removedAsset} {
		response, _ := fetch(t, baseline.URL+path, nil)
		if response.StatusCode != 200 {
			t.Fatalf("baseline %s: %d", path, response.StatusCode)
		}
	}
	first, body := fetch(t, baseline.URL+"/api/v1/clips?limit=1", nil)
	var page struct {
		NextCursor string `json:"next_cursor"`
	}
	if err := json.Unmarshal(body, &page); err != nil || page.NextCursor == "" {
		t.Fatalf("baseline cursor: %s, %v", body, err)
	}

	cfg.WithdrawnClips = "demo,already-unlisted"
	app, stopped := open(cfg)
	for _, path := range []string{
		timedLink, "/demo?clip=demo", "/demo/index.html?clip=demo", "/demo/?clip=already-unlisted",
		"/api/v1/clips/demo", "/api/v1/clips/demo/cheers", legacyPreview, "/demo" + legacyPreview,
		oldPreview, "/demo" + oldPreview, "/demo" + oldPoster, "/demo" + oldMomentPoster, removed.URL(), removedAsset,
	} {
		response, body := fetch(t, stopped.URL+path, map[string]string{"Range": "bytes=0-1"})
		if response.StatusCode != http.StatusGone || response.Header.Get("Cache-Control") != "no-store" || response.Header.Get("Content-Range") != "" {
			t.Fatalf("withdrawn %s: %d %v %s", path, response.StatusCode, response.Header, body)
		}
		if path == timedLink && (!strings.Contains(string(body), "このハイライトは公開を終了しました") || strings.Contains(string(body), "og:image")) {
			t.Fatalf("old share links should display a plain explanation, got %q", body)
		}
	}
	response, body := fetch(t, stopped.URL+"/api/v1/clips?limit=1", nil)
	if !strings.Contains(string(body), `"id":"demo-next"`) || strings.Contains(string(body), `"id":"demo"`) {
		t.Fatalf("filtered feed: %s", body)
	}
	if response.Header.Get("Etag") == first.Header.Get("Etag") || response.Header.Get("X-Rangle-Catalog-SHA256") != first.Header.Get("X-Rangle-Catalog-SHA256") {
		t.Fatal("changed served feed must keep the original source identity")
	}
	response, _ = fetch(t, stopped.URL+"/api/v1/clips?limit=1&cursor="+url.QueryEscape(page.NextCursor), nil)
	if response.StatusCode != 400 {
		t.Fatalf("old cursor: %d", response.StatusCode)
	}
	response, body = fetch(t, stopped.URL+retainedAsset, map[string]string{"Range": "bytes=0-1"})
	if response.StatusCode != 206 || len(body) != 2 {
		t.Fatalf("retained asset: %d %q", response.StatusCode, body)
	}
	for id, want := range map[string]int{"demo": 400, "demo-next": 204} {
		r := httptest.NewRequest(http.MethodPost, sharePilotPath, strings.NewReader(`{"clip_id":"`+id+`","stage":"opened"}`))
		r.Header.Set("Content-Type", "application/json")
		w := httptest.NewRecorder()
		app.ServeHTTP(w, r)
		if w.Code != want {
			t.Fatalf("share measurement for %s: %d", id, w.Code)
		}
	}
	response, body = fetch(t, baseline.URL+legacyPreview, nil)
	if response.StatusCode != 200 || string(body) != files[legacyPreview] {
		t.Fatal("withdrawal must leave the source file present and unchanged")
	}
}
