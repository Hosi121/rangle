package main

import (
	"bytes"
	"encoding/json"
	"io"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"strings"
	"testing"

	"github.com/Hosi121/rangle/internal/appserver"
)

func TestSharePilotBindsDistributionReportsToPublishedEvent(t *testing.T) {
	var logs bytes.Buffer
	h := sharePilotHandler(map[string]bool{"win": true, "other": false, "standalone": false}, map[string]appserver.EventCollection{
		"cup":   {Clips: []appserver.EventClip{{ID: "win"}}, InformationURL: "https://organizer.test/"},
		"other": {Clips: []appserver.EventClip{{ID: "other"}}},
	}, slog.New(slog.NewJSONHandler(&logs, nil)))
	for _, test := range []struct {
		body string
		want int
	}{
		{`{"event_id":"cup","stage":"page_viewed","channel":"sns"}`, 204},
		{`{"event_id":"cup","stage":"clip_selected","clip_id":"win","channel":"qr"}`, 204},
		{`{"event_id":"cup","stage":"information_clicked","channel":"qr"}`, 204},
		{`{"clip_id":"win","source":"event","stage":"video_playing","entry":"clip","channel":"qr"}`, 204},
		{`{"clip_id":"win","source":"event","stage":"moment_link_handed_off","entry":"clip","channel":"sns"}`, 204},
		{`{"event_id":"other","stage":"information_clicked","channel":"sns"}`, 400},
		{`{"event_id":"cup","stage":"clip_selected","clip_id":"other","channel":"qr"}`, 400},
		{`{"event_id":"unpublished","stage":"page_viewed"}`, 400},
		{`{"event_id":"cup","stage":"page_viewed","channel":"anonymous-id"}`, 400},
		{`{"event_id":"cup","stage":"page_viewed","clip_id":"win"}`, 400},
		{`{"event_id":"cup","stage":"opened","clip_id":"win"}`, 400},
		{`{"clip_id":"win","source":"share","stage":"opened","entry":"moment","channel":"qr"}`, 204},
		{`{"clip_id":"win","source":"share","stage":"free_view_opened","entry":"angle","channel":"sns"}`, 204},
		{`{"clip_id":"win","source":"share","stage":"opened","channel":"qr"}`, 400},
		{`{"clip_id":"standalone","source":"share","stage":"opened","entry":"moment","channel":"qr"}`, 400},
	} {
		r := httptest.NewRequest(http.MethodPost, sharePilotPath, strings.NewReader(test.body))
		r.Header.Set("Content-Type", "application/json")
		w := httptest.NewRecorder()
		h.ServeHTTP(w, r)
		if w.Code != test.want {
			t.Fatalf("%s: got %d, want %d", test.body, w.Code, test.want)
		}
	}
	rows := strings.Split(strings.TrimSpace(logs.String()), "\n")
	if len(rows) != 7 {
		t.Fatalf("got %d logged stages, want 7", len(rows))
	}
	for i, want := range []string{"sns", "qr", "qr", "qr", "sns", "qr", "sns"} {
		var row map[string]any
		if err := json.Unmarshal([]byte(rows[i]), &row); err != nil || row["event_id"] != "cup" || row["channel"] != want {
			t.Fatalf("unexpected grouping in %q", rows[i])
		}
		if i >= 5 && row["source"] != "share" {
			t.Fatalf("fan referral was attributed as direct distribution: %q", rows[i])
		}
	}
}

func TestSharePilotRecordsOrganizerActionsWithoutBriefContents(t *testing.T) {
	var logs bytes.Buffer
	h := sharePilotHandler(map[string]bool{"win": true}, map[string]appserver.EventCollection{
		"cup":       {Clips: []appserver.EventClip{{ID: "win"}}, OrganizerContactEnabled: true},
		"no-office": {Clips: []appserver.EventClip{{ID: "assist"}}},
	}, slog.New(slog.NewJSONHandler(&logs, nil)))
	for i, body := range []string{
		`{"event_id":"cup","channel":"qr","stage":"organizer_link_clicked"}`,
		`{"event_id":"cup","channel":"qr","stage":"organizer_page_viewed"}`,
		`{"event_id":"cup","channel":"qr","stage":"organizer_check_shown"}`,
		`{"event_id":"cup","channel":"qr","stage":"organizer_brief_download_started"}`,
		`{"event_id":"cup","channel":"qr","stage":"organizer_contact_clicked"}`,
		`{"event_id":"cup","channel":"qr","stage":"organizer_check_shown","event_name":"Private draft"}`,
		`{"event_id":"cup","channel":"qr","stage":"organizer_check_shown","capture":"ready"}`,
		`{"event_id":"cup","channel":"qr","stage":"organizer_check_shown","clip_id":"win"}`,
		`{"event_id":"cup","channel":"next","stage":"organizer_brief_download_started"}`,
		`{"event_id":"unknown","channel":"qr","stage":"organizer_page_viewed"}`,
		`{"event_id":"cup","channel":"qr","stage":"organizer_contact_clicked","clip_id":"win"}`,
		`{"event_id":"no-office","channel":"qr","stage":"organizer_contact_clicked"}`,
	} {
		request := httptest.NewRequest(http.MethodPost, sharePilotPath, strings.NewReader(body))
		request.Header.Set("Content-Type", "application/json")
		response := httptest.NewRecorder()
		h.ServeHTTP(response, request)
		if (i < 5 && response.Code != 204) || (i >= 5 && response.Code != 400) {
			t.Fatalf("%s returned %d", body, response.Code)
		}
	}
	if got := logs.String(); strings.Count(got, `"msg":"event pilot stage"`) != 5 || strings.Contains(got, "Private draft") {
		t.Fatalf("unexpected organizer logs: %s", got)
	}
}

func TestSharePilotCountsEventPageSharingAndItsArrivals(t *testing.T) {
	var logs bytes.Buffer
	h := sharePilotHandler(map[string]bool{"win": true}, map[string]appserver.EventCollection{
		"cup": {Clips: []appserver.EventClip{{ID: "win"}}},
	}, slog.New(slog.NewJSONHandler(&logs, nil)))
	for _, row := range []struct {
		body string
		want int
	}{
		{`{"event_id":"cup","channel":"qr","stage":"event_page_link_copied"}`, 204},
		{`{"event_id":"cup","channel":"qr","stage":"event_page_link_handed_off"}`, 204},
		{`{"event_id":"cup","channel":"event-share","stage":"page_viewed"}`, 204},
		{`{"event_id":"cup","channel":"event-share","stage":"clip_selected","clip_id":"win"}`, 204},
		{`{"clip_id":"win","source":"event","entry":"moment","channel":"event-share","stage":"opened"}`, 204},
		{`{"event_id":"cup","channel":"qr","stage":"event_page_link_copied","clip_id":"win"}`, 400},
		{`{"event_id":"cup","channel":"qr","stage":"event_page_link_handed_off","recipient":"private"}`, 400},
		{`{"event_id":"other","channel":"event-share","stage":"event_page_link_copied"}`, 400},
	} {
		request := httptest.NewRequest(http.MethodPost, sharePilotPath, strings.NewReader(row.body))
		request.Header.Set("Content-Type", "application/json")
		response := httptest.NewRecorder()
		h.ServeHTTP(response, request)
		if response.Code != row.want {
			t.Fatalf("%s returned %d, want %d", row.body, response.Code, row.want)
		}
	}
	if strings.Count(logs.String(), `"channel":"event-share"`) != 3 ||
		strings.Contains(logs.String(), "private") {
		t.Fatal("unexpected consultation data in the event-page reports")
	}
}

func TestSharePilotCountsDirectAngleArrivalsForThePublishedEvent(t *testing.T) {
	var logs bytes.Buffer
	handler := sharePilotHandler(map[string]bool{"shot": true, "standalone": false},
		map[string]appserver.EventCollection{"cup": {Clips: []appserver.EventClip{{ID: "shot"}}}},
		slog.New(slog.NewJSONHandler(&logs, nil)))
	for _, test := range []struct{ clip, stage, entry, event string }{
		{"shot", "opened", "angle", "cup"},
		{"shot", "shared_view_requested", "angle", "cup"},
		{"shot", "shared_view_drawn", "angle", "cup"},
		{"shot", "opened", "moment", "cup"},
		{"shot", "video_playing", "angle", "cup"},
		{"shot", "free_view_opened", "moment", "cup"},
		{"standalone", "opened", "angle", ""},
	} {
		logs.Reset()
		data, err := json.Marshal(map[string]string{"clip_id": test.clip, "source": "share", "entry": test.entry, "stage": test.stage})
		if err != nil {
			t.Fatal(err)
		}
		r := httptest.NewRequest(http.MethodPost, sharePilotPath, bytes.NewReader(data))
		r.Header.Set("Content-Type", "application/json")
		w := httptest.NewRecorder()
		handler.ServeHTTP(w, r)
		var row map[string]string
		if err := json.Unmarshal(logs.Bytes(), &row); w.Code != 204 || err != nil ||
			row["event_id"] != test.event || row["channel"] != "" || row["stage"] != test.stage {
			t.Fatalf("unexpected log for %+v: %d %s", test, w.Code, logs.String())
		}
	}
}

func TestSharePilotKeepsOutgoingLinkFormatSeparateFromLanding(t *testing.T) {
	var logs bytes.Buffer
	h := sharePilotHandler(map[string]bool{"shot": false},
		map[string]appserver.EventCollection{"cup": {Clips: []appserver.EventClip{{ID: "shot"}}}},
		slog.New(slog.NewJSONHandler(&logs, nil)))
	for _, test := range []struct {
		body, target, entry string
		status              int
	}{
		{`{"clip_id":"shot","stage":"moment_link_copied","source":"event","entry":"clip","channel":"qr","share_target":"angle"}`, "angle", "clip", 204},
		{`{"clip_id":"shot","stage":"moment_link_handed_off","source":"share","entry":"angle","share_target":"moment"}`, "moment", "angle", 204},
		{`{"clip_id":"shot","stage":"moment_link_copied","source":"event","entry":"moment"}`, "", "moment", 204},
		{`{"clip_id":"shot","stage":"moment_link_copied","source":"event","entry":"clip","share_target":"start"}`, "", "", 400},
		{`{"clip_id":"shot","stage":"moment_link_copied","share_target":"angle"}`, "", "", 400},
		{`{"clip_id":"shot","stage":"opened","source":"share","entry":"angle","share_target":"angle"}`, "", "", 400},
		{`{"event_id":"cup","stage":"page_viewed","share_target":"angle"}`, "", "", 400},
	} {
		logs.Reset()
		r := httptest.NewRequest(http.MethodPost, sharePilotPath, strings.NewReader(test.body))
		r.Header.Set("Content-Type", "application/json")
		w := httptest.NewRecorder()
		h.ServeHTTP(w, r)
		if w.Code != test.status {
			t.Fatalf("%s: got %d, want %d", test.body, w.Code, test.status)
		}
		if test.status != http.StatusNoContent {
			if logs.Len() != 0 {
				t.Fatalf("rejected event was logged: %s", &logs)
			}
			continue
		}
		var row map[string]string
		if err := json.Unmarshal(logs.Bytes(), &row); err != nil || row["share_target"] != test.target ||
			row["event_id"] != "cup" || row["entry"] != test.entry {
			t.Fatalf("unexpected link format or landing: %s", &logs)
		}
	}
}

func TestSharePilotCountsDirectReplayContinuations(t *testing.T) {
	var logs bytes.Buffer
	h := sharePilotHandler(map[string]bool{"first": false, "next": false, "solo": false},
		map[string]appserver.EventCollection{
			"cup":  {Clips: []appserver.EventClip{{ID: "first"}, {ID: "next"}}},
			"solo": {Clips: []appserver.EventClip{{ID: "solo"}}},
		}, slog.New(slog.NewJSONHandler(&logs, nil)))
	for i, body := range []string{
		`{"clip_id":"first","stage":"next_replay_clicked","source":"share","entry":"angle","channel":"qr"}`,
		`{"clip_id":"next","stage":"opened","source":"event","entry":"moment","channel":"next"}`,
		`{"clip_id":"first","stage":"next_replay_clicked","source":"event","entry":"moment","channel":"next"}`,
		`{"clip_id":"first","stage":"next_replay_clicked","source":"event","entry":"clip","channel":"sns"}`,
		`{"clip_id":"solo","stage":"next_replay_clicked","source":"share","entry":"angle"}`,
		`{"clip_id":"first","stage":"next_replay_clicked","source":"event","entry":"angle"}`,
		`{"event_id":"cup","stage":"clip_selected","clip_id":"first","channel":"next"}`,
	} {
		r := httptest.NewRequest(http.MethodPost, sharePilotPath, strings.NewReader(body))
		r.Header.Set("Content-Type", "application/json")
		w := httptest.NewRecorder()
		h.ServeHTTP(w, r)
		if (i < 4 && w.Code != 204) || (i >= 4 && w.Code != 400) {
			t.Fatalf("%s: unexpected status %d", body, w.Code)
		}
	}
	if got := logs.String(); strings.Count(got, `"event_id":"cup"`) != 4 ||
		!strings.Contains(got, `"stage":"next_replay_clicked"`) || !strings.Contains(got, `"channel":"next"`) {
		t.Fatalf("unexpected continuation logs: %s", got)
	}
}

func TestSharePilotAttributesInformationClicksToThePublishedEvent(t *testing.T) {
	var logs bytes.Buffer
	collection := appserver.EventCollection{Clips: []appserver.EventClip{{ID: "shot"}, {ID: "no-link"}},
		InformationURL: "https://organizer.test/"}
	handler := sharePilotHandler(map[string]bool{"shot": true, "no-link": false},
		map[string]appserver.EventCollection{"cup": collection}, slog.New(slog.NewJSONHandler(&logs, nil)))
	for _, test := range []struct {
		body, channel, source string
		status                int
	}{
		{`{"event_id":"cup","stage":"information_clicked","channel":"qr"}`, "qr", "", 204},
		{`{"clip_id":"shot","stage":"event_link_clicked","source":"event","entry":"clip","channel":"sns"}`, "sns", "event", 204},
		{`{"clip_id":"shot","stage":"event_link_clicked","source":"share","entry":"moment"}`, "", "share", 204},
		{`{"clip_id":"shot","stage":"event_link_clicked","source":"share","entry":"angle","channel":"share"}`, "share", "share", 204},
		{`{"clip_id":"no-link","stage":"event_link_clicked","source":"share","entry":"angle"}`, "", "", 400},
		{`{"clip_id":"unpublished","stage":"event_link_clicked","source":"share","entry":"moment"}`, "", "", 400},
	} {
		logs.Reset()
		r := httptest.NewRequest(http.MethodPost, sharePilotPath, strings.NewReader(test.body))
		r.Header.Set("Content-Type", "application/json")
		w := httptest.NewRecorder()
		handler.ServeHTTP(w, r)
		if w.Code != test.status {
			t.Fatalf("%s: got %d, want %d", test.body, w.Code, test.status)
		}
		if test.status != 204 {
			if logs.Len() != 0 {
				t.Fatalf("invalid click logged: %s", &logs)
			}
			continue
		}
		var row map[string]string
		if err := json.Unmarshal(logs.Bytes(), &row); err != nil || row["event_id"] != "cup" ||
			row["channel"] != test.channel || row["source"] != test.source {
			t.Fatalf("unexpected attribution for %s: %s", test.body, &logs)
		}
	}
}

func TestSharePilotRelatedHighlightsNeedsAPublishedCollectionAndSharedMoment(t *testing.T) {
	var logs bytes.Buffer
	handler := sharePilotHandler(map[string]bool{"win": false, "next": false, "only": false, "standalone": false},
		map[string]appserver.EventCollection{
			"cup":    {Clips: []appserver.EventClip{{ID: "win"}, {ID: "next"}}},
			"single": {Clips: []appserver.EventClip{{ID: "only"}}},
		}, slog.New(slog.NewJSONHandler(&logs, nil)))
	for _, test := range []struct {
		body string
		want int
	}{
		{`{"clip_id":"win","stage":"related_highlights_clicked","source":"share","entry":"moment"}`, 204},
		{`{"clip_id":"win","stage":"related_highlights_clicked","source":"share","entry":"angle","channel":"qr"}`, 204},
		{`{"clip_id":"win","stage":"related_highlights_clicked","source":"event","entry":"clip"}`, 400},
		{`{"clip_id":"win","stage":"related_highlights_clicked","source":"share"}`, 400},
		{`{"clip_id":"win","stage":"related_highlights_clicked","source":"share","entry":"angle","event_id":"single"}`, 400},
		{`{"clip_id":"only","stage":"related_highlights_clicked","source":"share","entry":"angle"}`, 400},
		{`{"clip_id":"standalone","stage":"related_highlights_clicked","source":"share","entry":"angle"}`, 400},
	} {
		r := httptest.NewRequest(http.MethodPost, sharePilotPath, strings.NewReader(test.body))
		r.Header.Set("Content-Type", "application/json")
		w := httptest.NewRecorder()
		handler.ServeHTTP(w, r)
		if w.Code != test.want {
			t.Errorf("%s: got %d, want %d", test.body, w.Code, test.want)
		}
	}
	rows := strings.Split(strings.TrimSpace(logs.String()), "\n")
	if len(rows) != 2 {
		t.Fatalf("logged %d stages, want 2", len(rows))
	}
	for i, channel := range []string{"", "qr"} {
		var row map[string]string
		if err := json.Unmarshal([]byte(rows[i]), &row); err != nil || row["event_id"] != "cup" ||
			row["stage"] != relatedHighlightsStage || row["channel"] != channel || row["source"] != "share" {
			t.Fatalf("unexpected continuation log: %s", rows[i])
		}
	}
}

func TestSharePilotReplayEntryAcceptsOnlyBoundedOutcomes(t *testing.T) {
	var log bytes.Buffer
	collection := appserver.EventCollection{Clips: []appserver.EventClip{{ID: "win"}}}
	handler := sharePilotHandler(map[string]bool{"win": true},
		map[string]appserver.EventCollection{"cup": collection}, slog.New(slog.NewJSONHandler(&log, nil)))
	for _, test := range []struct {
		body string
		want int
	}{
		{`{"clip_id":"win","source":"event","entry":"clip","channel":"qr","stage":"free_view_entry_result","outcome":"ready","wait_bucket":"1_to_3s"}`, 204},
		{`{"clip_id":"win","source":"share","entry":"angle","stage":"free_view_entry_result","outcome":"cancelled"}`, 204},
		{`{"clip_id":"win","source":"event","entry":"clip","stage":"free_view_entry_result","outcome":"failed"}`, 204},
		{`{"clip_id":"win","source":"event","entry":"clip","stage":"free_view_entry_result","outcome":"ready"}`, 400},
		{`{"clip_id":"win","source":"event","entry":"clip","stage":"free_view_entry_result","outcome":"ready","wait_bucket":"1529ms"}`, 400},
		{`{"clip_id":"win","source":"event","entry":"clip","stage":"free_view_entry_result","outcome":"failed","wait_bucket":"gte_8s"}`, 400},
		{`{"clip_id":"win","source":"event","entry":"clip","stage":"free_view_entry_result","outcome":"other"}`, 400},
		{`{"clip_id":"win","source":"event","stage":"free_view_entry_result","outcome":"failed"}`, 400},
		{`{"clip_id":"win","source":"event","entry":"clip","stage":"free_view_entry_result","outcome":"failed","elapsed_ms":1529}`, 400},
		{`{"clip_id":"win","source":"event","entry":"clip","stage":"free_view_opened","outcome":"failed"}`, 400},
		{`{"event_id":"cup","stage":"page_viewed","wait_bucket":"lt_1s"}`, 400},
		{`{"clip_id":"other","source":"share","entry":"moment","stage":"free_view_entry_result","outcome":"cancelled"}`, 400},
	} {
		r := httptest.NewRequest(http.MethodPost, "https://rangle.test"+sharePilotPath, strings.NewReader(test.body))
		r.Header.Set("Content-Type", "application/json")
		w := httptest.NewRecorder()
		handler.ServeHTTP(w, r)
		if w.Code != test.want {
			t.Errorf("%s: status %d, want %d", test.body, w.Code, test.want)
		}
	}
	rows := strings.Split(strings.TrimSpace(log.String()), "\n")
	if len(rows) != 3 {
		t.Fatalf("logged %d replay results, want 3", len(rows))
	}
	for i, outcome := range []string{"ready", "cancelled", "failed"} {
		var entry map[string]string
		if err := json.Unmarshal([]byte(rows[i]), &entry); err != nil || entry["outcome"] != outcome {
			t.Fatalf("bad replay log: %s", rows[i])
		}
		if i == 0 && (entry["event_id"] != "cup" || entry["channel"] != "qr" || entry["wait_bucket"] != "1_to_3s") {
			t.Fatalf("bad event attribution: %s", rows[i])
		}
		if i != 0 && entry["wait_bucket"] != "" {
			t.Fatalf("unexpected bucket without a draw: %s", rows[i])
		}
	}
}

func TestSharedViewEntryRequiresExplicitAngleShare(t *testing.T) {
	var logs bytes.Buffer
	handler := sharePilotHandler(map[string]bool{"win": true}, map[string]appserver.EventCollection{
		"cup": {Clips: []appserver.EventClip{{ID: "win"}}},
	}, slog.New(slog.NewJSONHandler(&logs, nil)))
	const base = `"clip_id":"win","stage":"shared_view_entry_result"`
	for _, test := range []struct {
		fields string
		want   int
	}{
		{`"source":"share","entry":"angle","outcome":"ready","wait_bucket":"3_to_8s"`, 204},
		{`"source":"share","entry":"angle","outcome":"cancelled","channel":"qr"`, 204},
		{`"source":"share","entry":"angle","outcome":"failed"`, 204},
		{`"source":"share","entry":"moment","outcome":"failed"`, 400},
		{`"source":"event","entry":"angle","outcome":"failed"`, 400},
		{`"entry":"angle","outcome":"failed"`, 400},
		{`"source":"share","entry":"angle","outcome":"ready","wait_bucket":"1234ms"`, 400},
		{`"source":"share","entry":"angle","outcome":"failed","event_id":"cup"`, 400},
		{`"source":"share","entry":"angle","outcome":"failed","view":"pose"`, 400},
	} {
		w := httptest.NewRecorder()
		r := httptest.NewRequest(http.MethodPost, sharePilotPath, strings.NewReader("{"+base+","+test.fields+"}"))
		r.Header.Set("Content-Type", "application/json")
		handler.ServeHTTP(w, r)
		if w.Code != test.want {
			t.Errorf("%s: status %d, want %d", test.fields, w.Code, test.want)
		}
	}
	rows := strings.Split(strings.TrimSpace(logs.String()), "\n")
	if len(rows) != 3 {
		t.Fatalf("logged %d results, want 3", len(rows))
	}
	for i, outcome := range []string{"ready", "cancelled", "failed"} {
		var row map[string]string
		if err := json.Unmarshal([]byte(rows[i]), &row); err != nil || row["event_id"] != "cup" ||
			row["stage"] != sharedViewEntryStage || row["outcome"] != outcome {
			t.Fatalf("shared angle was not attributed: %s", rows[i])
		}
	}
}

func TestSharePilotSeparatesDrawAndOrbit(t *testing.T) {
	var logs bytes.Buffer
	handler := sharePilotHandler(map[string]bool{"win": true}, nil, slog.New(slog.NewJSONHandler(&logs, nil)))
	for _, test := range []struct {
		body string
		want int
	}{
		{`{"clip_id":"win","stage":"free_view_opened","source":"share","entry":"angle","orbit_tracking":true}`, 204},
		{`{"clip_id":"win","stage":"free_view_orbited","source":"share","entry":"angle"}`, 204},
		{`{"clip_id":"win","stage":"free_view_orbited","source":"share","entry":"angle","orbit_tracking":true}`, 400},
		{`{"clip_id":"win","stage":"free_view_orbited","source":"share"}`, 400},
		{`{"clip_id":"win","stage":"free_view_opened","orbit_tracking":true}`, 400},
		{`{"clip_id":"win","stage":"free_view_orbited","source":"share","entry":"angle","yaw":31.0}`, 400},
	} {
		r := httptest.NewRequest(http.MethodPost, sharePilotPath, strings.NewReader(test.body))
		r.Header.Set("Content-Type", "application/json")
		w := httptest.NewRecorder()
		handler.ServeHTTP(w, r)
		if w.Code != test.want {
			t.Errorf("%s: got %d, want %d", test.body, w.Code, test.want)
		}
	}
	rows := strings.Split(strings.TrimSpace(logs.String()), "\n")
	if len(rows) != 2 || !strings.Contains(rows[0], `"orbit_tracking":true`) || strings.Contains(rows[1], `"orbit_tracking"`) {
		t.Fatalf("unexpected camera operation logs: %s", logs.String())
	}
}

func TestSharePilotApplication(t *testing.T) {
	cfg, _, _ := publishedFixture(t)
	var logs bytes.Buffer
	logger := slog.New(slog.NewJSONHandler(&logs, nil))
	send := func(app http.Handler, method, origin, mediaType, body string) *httptest.ResponseRecorder {
		r := httptest.NewRequest(method, "https://rangle.test"+sharePilotPath, strings.NewReader(body))
		r.Header.Set("Content-Type", mediaType)
		r.Header.Set("Origin", origin)
		r.Header.Set("Referer", "https://rangle.test/demo/?clip=demo&t=640")
		r.Header.Set("User-Agent", "private-device")
		r.Header.Set("Cookie", "private-cookie=secret")
		w := httptest.NewRecorder()
		app.ServeHTTP(w, r)
		return w
	}
	const jsonType = "application/json"
	const same = "https://rangle.test"
	const valid = `{"clip_id":"demo","stage":"opened"}`
	disabled, err := newApplication(cfg, logger)
	if err != nil {
		t.Fatal(err)
	}
	defer disabled.Close()
	if w := send(disabled, http.MethodPost, same, jsonType, valid); w.Code < 400 || logs.Len() != 0 {
		t.Fatalf("disabled route returned %d", w.Code)
	}

	cfg.SharePilotClips = "demo"
	active, err := newApplication(cfg, logger)
	if err != nil {
		t.Fatal(err)
	}
	defer active.Close()
	for _, test := range []struct {
		method, origin, mediaType, body string
		want                            int
	}{
		{http.MethodGet, same, jsonType, "", 405},
		{http.MethodPost, "https://other.test", jsonType, valid, 403},
		{http.MethodPost, same, "text/plain", valid, 415},
		{http.MethodPost, same, jsonType, `{"clip_id":"another","stage":"opened"}`, 400},
		{http.MethodPost, same, jsonType, `{"clip_id":"demo","stage":"other"}`, 400},
		{http.MethodPost, same, jsonType, `{"clip_id":"demo","stage":"opened","time":640}`, 400},
		{http.MethodPost, same, jsonType, `{"clip_id":"demo","stage":"opened","source":"https://organizer.example"}`, 400},
		{http.MethodPost, same, jsonType, valid + strings.Repeat(" ", 256), 400},
		{http.MethodPost, same, jsonType, valid + valid, 400},
		{http.MethodPost, same, jsonType, valid, 204},
		{http.MethodPost, same, jsonType, `{"clip_id":"demo","stage":"video_playing","source":"share"}`, 204},
		{http.MethodPost, same, jsonType, `{"clip_id":"demo","stage":"free_view_opened","source":"event"}`, 204},
		{http.MethodPost, same, jsonType, `{"clip_id":"demo","stage":"moment_link_copied","source":"event"}`, 204},
		{http.MethodPost, same, jsonType, `{"clip_id":"demo","stage":"opened","source":"share","entry":"angle"}`, 204},
		{http.MethodPost, same, jsonType, `{"clip_id":"demo","stage":"shared_view_requested","source":"share","entry":"angle"}`, 204},
		{http.MethodPost, same, jsonType, `{"clip_id":"demo","stage":"shared_view_requested","source":"share","entry":"moment"}`, 400},
		{http.MethodPost, same, jsonType, `{"clip_id":"demo","stage":"shared_view_drawn","source":"share","entry":"angle"}`, 204},
		{http.MethodPost, same, jsonType, `{"clip_id":"demo","stage":"shared_view_drawn","source":"share","entry":"moment"}`, 400},
		{http.MethodPost, same, jsonType, `{"clip_id":"demo","stage":"opened","source":"share","entry":"clip"}`, 400},
		{http.MethodPost, same, jsonType, `{"clip_id":"demo","stage":"opened","source":"share","entry":"arbitrary"}`, 400},
		{http.MethodPost, same, jsonType, `{"clip_id":"demo","stage":"opened","source":"share","entry":"angle","view":[1,2,3]}`, 400},
	} {
		w := send(active, test.method, test.origin, test.mediaType, test.body)
		if w.Code != test.want || w.Header().Get("Cache-Control") != "no-store" {
			t.Fatalf("got %d and %v, want %d: %s", w.Code, w.Header(), test.want, w.Body)
		}
		if test.want == 204 && w.Body.Len() != 0 {
			t.Fatal("204 unexpectedly has a body")
		}
	}
	limited := false
	for range sharePilotBurst * 2 {
		w := send(active, http.MethodPost, same, jsonType, "{}")
		if w.Code == 429 && w.Header().Get("Retry-After") == "1" {
			limited = true
			break
		}
	}
	if !limited {
		t.Fatal("shared rate limit never responded with 429")
	}
	records := strings.Split(strings.TrimSpace(logs.String()), "\n")
	if len(records) != 7 {
		t.Fatalf("number of kept log lines: %d", len(records))
	}
	for i, want := range []struct{ stage, source, entry string }{
		{"opened", "share", ""}, {"video_playing", "share", ""}, {"free_view_opened", "event", ""}, {"moment_link_copied", "event", ""},
		{"opened", "share", "angle"}, {"shared_view_requested", "share", "angle"}, {"shared_view_drawn", "share", "angle"},
	} {
		var entry map[string]any
		fields := 6
		var entryValue any
		if want.entry != "" {
			fields++
			entryValue = want.entry
		}
		if err := json.Unmarshal([]byte(records[i]), &entry); err != nil ||
			entry["msg"] != "share pilot stage" || entry["clip_id"] != "demo" ||
			entry["stage"] != want.stage || entry["source"] != want.source ||
			entry["entry"] != entryValue || len(entry) != fields {
			t.Fatalf("unexpected stage log: %s", records[i])
		}
	}
}

func TestSharePilotConfigurationRequiresDistinctPublicVideoClips(t *testing.T) {
	logger := slog.New(slog.NewJSONHandler(io.Discard, nil))
	cfg, _, _ := publishedFixture(t)
	for _, ids := range []string{"unlisted", "demo,demo", "demo,", " "} {
		cfg.SharePilotClips = ids
		if app, err := newApplication(cfg, logger); err == nil {
			app.Close()
			t.Errorf("accepted invalid config %q", ids)
		}
	}
	noVideo, _, _ := publishedFixtureWithPreview(t, "")
	noVideo.SharePilotClips = "demo"
	if app, err := newApplication(noVideo, logger); err == nil {
		app.Close()
		t.Fatal("accepted clip without video")
	}
}

func TestSharePilotLandingUsesServerSelection(t *testing.T) {
	cfg, _, _ := publishedFixture(t)
	cfg.Web.UIRoot = t.TempDir()
	cfg.Web.ShareOrigin = "https://rangle.test"
	writeFile(t, filepath.Join(cfg.Web.UIRoot, "landing.html"), []byte("Landing"))
	writeFile(t, filepath.Join(cfg.Web.UIRoot, "index.html"), []byte("<head><!-- rangle-share-card --></head>"))
	writeFile(t, filepath.Join(cfg.Web.UIRoot, "share", "default.png"), []byte("cover"))
	logger := slog.New(slog.NewJSONHandler(io.Discard, nil))
	for _, selected := range []string{"", "demo"} {
		t.Run("selected_"+selected, func(t *testing.T) {
			cfg.SharePilotClips = selected
			app, err := newApplication(cfg, logger)
			if err != nil {
				t.Fatal(err)
			}
			defer app.Close()
			w := httptest.NewRecorder()
			app.ServeHTTP(w, httptest.NewRequest(http.MethodGet, "/demo/?clip=demo&via=event", nil))
			want := `<meta name="rangle-share-pilot" content="` + selected + `">`
			if w.Code != http.StatusOK || !strings.Contains(w.Body.String(), want) ||
				w.Header().Get("Cache-Control") != "no-store" {
				t.Fatalf("expected exact deployment selection %q, got %d %s", selected, w.Code, w.Body)
			}
		})
	}
}

func TestSharePilotReportsClicksOnlyForPublishedEventLinks(t *testing.T) {
	plain, manifest, _ := publishedFixture(t)
	plain.SharePilotClips = "demo"
	reviewed := plain
	reviewed.CatalogFile = filepath.Join(t.TempDir(), "catalog.json")
	const link = "https://organizer.example/cup?day=1#schedule"
	document, err := json.Marshal(map[string]any{
		"version": 1,
		"clips": []map[string]any{{
			"title": "Cup highlight", "sport": "basketball", "description": "Fixture",
			"preview_url": "/quality-previews/clip.webm", "manifest": manifest,
			"context": map[string]any{"event": map[string]string{
				"id": "cup", "name": "Cup", "kind": "match", "information_url": link,
			}},
		}},
	})
	if err != nil {
		t.Fatal(err)
	}
	writeFile(t, reviewed.CatalogFile, document)

	for _, test := range []struct {
		name string
		cfg  config
		want int
	}{
		{"unconfigured", plain, http.StatusBadRequest},
		{"reviewed", reviewed, http.StatusNoContent},
	} {
		t.Run(test.name, func(t *testing.T) {
			var logs bytes.Buffer
			logger := slog.New(slog.NewJSONHandler(&logs, nil))
			app, err := newApplication(test.cfg, logger)
			if err != nil {
				t.Fatal(err)
			}
			defer app.Close()

			catalog := httptest.NewRecorder()
			app.ServeHTTP(catalog, httptest.NewRequest(http.MethodGet, "/api/v1/clips/demo", nil))
			var detail struct {
				Context struct {
					Event struct {
						InformationURL string `json:"information_url"`
					}
				}
			}
			if err := json.Unmarshal(catalog.Body.Bytes(), &detail); err != nil || catalog.Code != http.StatusOK {
				t.Fatalf("unexpected clip detail: %d %s", catalog.Code, catalog.Body)
			}

			const body = `{"clip_id":"demo","stage":"event_link_clicked","source":"event"}`
			request := httptest.NewRequest(http.MethodPost, sharePilotPath, strings.NewReader(body))
			request.Header.Set("Content-Type", "application/json")
			response := httptest.NewRecorder()
			app.ServeHTTP(response, request)
			if response.Code != test.want {
				t.Fatalf("click endpoint returned %d, want %d", response.Code, test.want)
			}
			if test.want == http.StatusNoContent {
				if detail.Context.Event.InformationURL != link || !strings.Contains(logs.String(), "event_link_clicked") ||
					strings.Contains(logs.String(), "organizer.example") {
					t.Fatalf("unexpected click log or destination: %q, %s", detail.Context.Event.InformationURL, &logs)
				}
			} else if detail.Context.Event.InformationURL != "" || logs.Len() != 0 {
				t.Fatalf("unconfigured clip exposed a destination or recorded a click: %s", &logs)
			}
		})
	}
}
func TestSharePilotPausedStagesRequireAngleShare(t *testing.T) {
	var logs bytes.Buffer
	handler := sharePilotHandler(map[string]bool{"win": true}, map[string]appserver.EventCollection{
		"cup": {Clips: []appserver.EventClip{{ID: "win"}}},
	}, slog.New(slog.NewJSONHandler(&logs, nil)))
	for _, test := range []struct {
		body string
		want int
	}{
		{`{"clip_id":"win","source":"share","entry":"angle","stage":"shared_paused_drawn"}`, 204},
		{`{"clip_id":"win","source":"share","entry":"angle","stage":"shared_paused_orbited","channel":"qr"}`, 204},
		{`{"clip_id":"win","source":"share","entry":"angle","stage":"shared_paused_motion_requested"}`, 204},
		{`{"clip_id":"win","source":"share","entry":"angle","stage":"shared_paused_motion_drawn"}`, 204},
		{`{"clip_id":"win","source":"share","entry":"moment","stage":"shared_paused_drawn"}`, 400},
		{`{"clip_id":"win","source":"event","entry":"angle","stage":"shared_paused_drawn"}`, 400},
		{`{"clip_id":"win","entry":"angle","stage":"shared_paused_drawn"}`, 400},
		{`{"clip_id":"win","source":"share","entry":"angle","stage":"shared_paused_drawn","frame":200}`, 400},
		{`{"clip_id":"win","source":"share","entry":"angle","stage":"shared_paused_drawn","event_id":"cup"}`, 400},
	} {
		r := httptest.NewRequest(http.MethodPost, sharePilotPath, strings.NewReader(test.body))
		r.Header.Set("Content-Type", "application/json")
		w := httptest.NewRecorder()
		handler.ServeHTTP(w, r)
		if w.Code != test.want {
			t.Errorf("%s: got %d, want %d", test.body, w.Code, test.want)
		}
	}
	rows := strings.Split(strings.TrimSpace(logs.String()), "\n")
	if len(rows) != 4 {
		t.Fatalf("logged %d paused-sharing stages, want 4", len(rows))
	}
	for _, line := range rows {
		var row map[string]string
		if err := json.Unmarshal([]byte(line), &row); err != nil || row["event_id"] != "cup" ||
			row["entry"] != "angle" || !isPausedShareStage(row["stage"]) {
			t.Fatalf("unexpected paused-sharing record: %s", line)
		}
	}
}

func TestSharePilotAttributesPauseFromGeneralReplayEntry(t *testing.T) {
	var logs bytes.Buffer
	handler := sharePilotHandler(map[string]bool{"shot": false}, map[string]appserver.EventCollection{
		"cup": {Clips: []appserver.EventClip{{ID: "shot"}}},
	}, slog.New(slog.NewJSONHandler(&logs, nil)))
	for _, test := range []struct {
		body, source, channel string
		want                  int
	}{
		{`{"clip_id":"shot","source":"event","entry":"clip","stage":"replay_paused_drawn","channel":"qr"}`, "event", "qr", 204},
		{`{"clip_id":"shot","source":"share","entry":"moment","stage":"replay_paused_orbited"}`, "share", "", 204},
		{`{"clip_id":"shot","source":"share","entry":"angle","stage":"replay_paused_motion_requested","channel":"sns"}`, "share", "sns", 204},
		{`{"clip_id":"shot","source":"event","entry":"moment","stage":"replay_paused_motion_drawn","channel":"share"}`, "event", "share", 204},
		{`{"clip_id":"shot","source":"share","entry":"clip","stage":"replay_paused_drawn"}`, "", "", 400},
		{`{"clip_id":"shot","entry":"angle","stage":"replay_paused_drawn"}`, "", "", 400},
		{`{"clip_id":"shot","source":"event","stage":"replay_paused_drawn"}`, "", "", 400},
		{`{"clip_id":"shot","source":"event","entry":"clip","stage":"replay_paused_drawn","event_id":"cup"}`, "", "", 400},
		{`{"clip_id":"shot","source":"event","entry":"clip","stage":"replay_paused_drawn","t":8000}`, "", "", 400},
	} {
		logs.Reset()
		r := httptest.NewRequest(http.MethodPost, sharePilotPath, strings.NewReader(test.body))
		r.Header.Set("Content-Type", "application/json")
		w := httptest.NewRecorder()
		handler.ServeHTTP(w, r)
		if w.Code != test.want {
			t.Fatalf("%s: got %d, want %d", test.body, w.Code, test.want)
		}
		if test.want == 400 {
			if logs.Len() != 0 {
				t.Fatalf("invalid event logged: %s", &logs)
			}
			continue
		}
		var row map[string]string
		if err := json.Unmarshal(logs.Bytes(), &row); err != nil || row["event_id"] != "cup" ||
			row["source"] != test.source || row["channel"] != test.channel || !isPausedReplayStage(row["stage"]) {
			t.Fatalf("unexpected replay record: %s", &logs)
		}
	}
}
