package appserver

import (
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"strings"
	"testing"
)

func TestOrganizerContactUsesTheConfiguredDestination(t *testing.T) {
	cfg := fixture(t)
	write(t, filepath.Join(cfg.UIRoot, "index.html"), "<head>"+shareMarker+"</head>")
	write(t, filepath.Join(cfg.UIRoot, "share", "default.png"), "cover")
	write(t, filepath.Join(cfg.UIRoot, "organizers.html"), `<head>`+organizerMarker+`</head><a id="organizer-contact-link" hidden>相談窓口を開く</a>`)
	cfg.ShareOrigin = "https://app.example"
	cfg.ShareClip = func(string) (ShareClip, bool) { return ShareClip{}, false }
	cfg.EventCollections = map[string]EventCollection{
		"cup": {Name: "大会", Clips: []EventClip{{ID: "pass"}}},
	}
	const contact = "https://forms.example/organizer?key=event&source=link"
	cfg.OrganizerContactURL = contact
	h, err := New(cfg)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = h.Close() })
	const meta = `name="rangle-organizer-contact" content="https://forms.example/organizer?key=event&amp;source=link"`
	for _, test := range []struct {
		query   string
		tracked bool
	}{
		{"", false},
		{"?from_event=cup&channel=qr", true},
		{"?from_event=elsewhere&channel=qr", false},
		{"?from_event=cup&channel=qr&contact=https://other.example", false},
	} {
		response := httptest.NewRecorder()
		h.ServeHTTP(response, httptest.NewRequest(http.MethodGet, organizerPath+test.query, nil))
		html := response.Body.String()
		if response.Code != 200 || response.Header().Get("Cache-Control") != "no-store" ||
			!strings.Contains(html, meta) || strings.Contains(html, "other.example") ||
			strings.Contains(html, `name="rangle-organizer-pilot"`) != test.tracked {
			t.Fatalf("unexpected organizer response for %q: %d %s", test.query, response.Code, html)
		}
	}
	head := httptest.NewRecorder()
	h.ServeHTTP(head, httptest.NewRequest(http.MethodHead, organizerPath, nil))
	if head.Code != 200 || head.Body.Len() != 0 || head.Header().Get("Content-Length") == "" {
		t.Fatal("organizer HEAD must retain headers without returning the page")
	}
}

func TestOrganizerContactRequiresHTTPSAndSupportedWebBuild(t *testing.T) {
	cfg := fixture(t)
	write(t, filepath.Join(cfg.UIRoot, "organizers.html"), organizerMarker+`<a id="organizer-contact-link" hidden></a>`)
	for _, no := range []string{
		"/inquiries", "//forms.example/contact", "http://forms.example/contact", "javascript:foo",
		"https://user:pass@forms.example/contact", `https://forms.example\contact`,
		"https://forms.example/contact\n", "https://",
	} {
		cfg.OrganizerContactURL = no
		h, err := New(cfg)
		if err == nil {
			_ = h.Close()
			t.Fatalf("accepted invalid organizer contact %q", no)
		}
	}
	cfg.OrganizerContactURL = "https://forms.example/contact"
	write(t, filepath.Join(cfg.UIRoot, "organizers.html"), organizerMarker+`<button id="save">相談メモを保存</button>`)
	h, err := New(cfg)
	if err == nil {
		_ = h.Close()
		t.Fatal("the requested contact link is unavailable in an older Web build")
	}
	cfg.OrganizerContactURL = ""
	h, err = New(cfg)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = h.Close() })
	response := httptest.NewRecorder()
	h.ServeHTTP(response, httptest.NewRequest(http.MethodGet, organizerPath, nil))
	if response.Code != 200 || !strings.Contains(response.Body.String(), "相談メモを保存") ||
		strings.Contains(response.Body.String(), "rangle-organizer-contact") {
		t.Fatal("legacy page did not serve without a configured contact")
	}
}
