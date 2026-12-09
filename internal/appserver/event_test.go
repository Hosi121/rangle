package appserver

import (
	"net/url"
	"testing"
)

func TestNextReplayVisitsEveryOtherClipOnce(t *testing.T) {
	h := &Handler{nextReplay: map[string]eventReplayNext{
		"pass":     {"cup", eventClipPage{ID: "shot", ReplayMillis: "8200"}, 0, 3},
		"shot":     {"cup", eventClipPage{ID: "steal"}, 1, 3},
		"steal":    {"cup", eventClipPage{ID: "pass", ReplayMillis: "1320"}, 2, 3},
		"outsider": {"other", eventClipPage{ID: "other"}, 0, 2},
	}}
	for _, first := range []string{"pass", "shot", "steal"} {
		for _, via := range []string{"share", "event"} {
			seen := map[string]bool{first: true}
			clip, params := first, url.Values{"via": {via}, "channel": {"qr"}}
			for index := range 2 {
				step := h.eventReplaySequence(clip, "cup", params, params)
				if step.Position != index+1 || step.Total != 3 {
					t.Fatalf("unexpected progress for %s: %+v", clip, step)
				}
				link := step.Next.URL
				u, err := url.Parse(link)
				if err != nil || u.Path != "/demo/" {
					t.Fatalf("next link for %s: %q %v", clip, link, err)
				}
				params = u.Query()
				clip = params.Get("clip")
				if clip == "" || seen[clip] || params.Get("start") != first || params.Get("channel") != "next" || params.Get("via") != "event" {
					t.Fatalf("invalid next step from %s: %s", first, link)
				}
				if (clip == "pass" && params.Get("t") != "1320") || (clip == "shot" && params.Get("t") != "8200") {
					t.Fatalf("lost the featured start time: %s", link)
				}
				seen[clip] = true
			}
			if step := h.eventReplaySequence(clip, "cup", params, params); step.Position != 3 || step.Total != 3 || step.Next.URL != "" {
				t.Fatalf("unexpected endpoint: %+v", step)
			}
		}
	}
	for _, start := range [][]string{nil, {"shot", "steal"}, {"outsider"}, {"pass"}} {
		params := url.Values{"via": {"event"}, "channel": {"next"}, "start": start}
		if step := h.eventReplaySequence("pass", "cup", params, params); step != (eventReplaySequence{}) {
			t.Fatalf("invalid origin %v produced %+v", start, step)
		}
	}
}
