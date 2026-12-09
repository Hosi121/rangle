package main

import (
	"encoding/json"
	"fmt"
	"io"
	"log/slog"
	"mime"
	"net/http"
	"strings"
	"time"

	"github.com/Hosi121/rangle/internal/appserver"
	"github.com/Hosi121/rangle/internal/catalog"
	"golang.org/x/time/rate"
)

const (
	sharePilotPath = "/api/v1/share-pilot/events"
	// Allow the initial reports for a 300-viewer pilot to arrive in a wave.
	// The refill rate bounds sustained application log volume per instance.
	sharePilotBurst = 2048
	sharePilotRate  = 12
)

func sharePilotClips(configured string, clips *catalog.Catalog, withdrawn map[string]bool) (map[string]bool, error) {
	if configured == "" {
		return nil, nil
	}
	if clips == nil {
		return nil, fmt.Errorf("share pilot requires a catalog")
	}
	ids := strings.Split(configured, ",")
	if len(ids) > 16 {
		return nil, fmt.Errorf("share pilot accepts at most 16 clips")
	}
	eventLinks := make(map[string]bool, len(ids))
	for _, id := range ids {
		id = strings.TrimSpace(id)
		if withdrawn[id] {
			continue
		}
		clip, ok := clips.Metadata(id)
		_, alreadyConfigured := eventLinks[id]
		if !ok || clip.PreviewURL == "" || alreadyConfigured {
			return nil, fmt.Errorf("share pilot requires distinct catalog clips with video")
		}
		eventLinks[id] = clip.Context != nil && clip.Context.Event != nil && clip.Context.Event.InformationURL != ""
	}
	return eventLinks, nil
}

type sharePilotEvent struct {
	ClipID        string `json:"clip_id"`
	EventID       string `json:"event_id"`
	Channel       string `json:"channel"`
	Stage         string `json:"stage"`
	Source        string `json:"source"`
	Entry         string `json:"entry"`
	Outcome       string `json:"outcome"`
	WaitBucket    string `json:"wait_bucket"`
	ShareTarget   string `json:"share_target"`
	OrbitTracking bool   `json:"orbit_tracking"`
}

const (
	replayEntryStage       = "free_view_entry_result"
	sharedViewEntryStage   = "shared_view_entry_result"
	relatedHighlightsStage = "related_highlights_clicked"
	nextReplayStage        = "next_replay_clicked"
)

func sharePilotHandler(eventLinks map[string]bool, collections map[string]appserver.EventCollection, logger *slog.Logger) http.Handler {
	protection := http.NewCrossOriginProtection()
	limiter := rate.NewLimiter(sharePilotRate, sharePilotBurst)
	byClip := make(map[string]string)
	for id, collection := range collections {
		for _, clip := range collection.Clips {
			byClip[clip.ID] = id
		}
	}
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Cache-Control", "no-store")
		if r.Method != http.MethodPost {
			w.Header().Set("Allow", http.MethodPost)
			http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
			return
		}
		if protection.Check(r) != nil {
			http.Error(w, "origin not allowed", http.StatusForbidden)
			return
		}
		mediaType, _, err := mime.ParseMediaType(r.Header.Get("Content-Type"))
		if err != nil || mediaType != "application/json" {
			http.Error(w, "invalid media type", http.StatusUnsupportedMediaType)
			return
		}
		if !limiter.Allow() {
			w.Header().Set("Retry-After", "1")
			http.Error(w, "rate limited", http.StatusTooManyRequests)
			return
		}
		controller := http.NewResponseController(w)
		if controller.SetReadDeadline(time.Now().Add(time.Second)) == nil {
			defer controller.SetReadDeadline(time.Time{})
		}
		var event sharePilotEvent
		decoder := json.NewDecoder(http.MaxBytesReader(w, r.Body, 256))
		decoder.DisallowUnknownFields()
		if decoder.Decode(&event) != nil || decoder.Decode(new(any)) != io.EOF {
			http.Error(w, "invalid event", http.StatusBadRequest)
			return
		}
		if event.Channel != "" && !appserver.ValidEventChannel(event.Channel) {
			http.Error(w, "invalid event", http.StatusBadRequest)
			return
		}
		if !event.validReplayFields() || !event.validShareTarget() || (event.OrbitTracking &&
			(event.Stage != "free_view_opened" || event.EventID != "" || event.Source == "" || event.Entry == "")) {
			http.Error(w, "invalid event", http.StatusBadRequest)
			return
		}
		pausedShare := isPausedShareStage(event.Stage)
		pausedReplay := isPausedReplayStage(event.Stage)
		if pausedShare && (event.EventID != "" || event.Source != "share" || event.Entry != "angle") {
			http.Error(w, "invalid event", http.StatusBadRequest)
			return
		}
		if pausedReplay && (event.EventID != "" || event.Source == "" || event.Entry == "") {
			http.Error(w, "invalid event", http.StatusBadRequest)
			return
		}
		if event.EventID != "" {
			collection, known := collections[event.EventID]
			if !known || !event.validCollectionAction(collection, byClip) {
				http.Error(w, "invalid event", http.StatusBadRequest)
				return
			}
			attributes := []slog.Attr{slog.String("event_id", event.EventID), slog.String("stage", event.Stage)}
			if event.Channel != "" {
				attributes = append(attributes, slog.String("channel", event.Channel))
			}
			if event.ClipID != "" {
				attributes = append(attributes, slog.String("clip_id", event.ClipID))
			}
			logger.LogAttrs(r.Context(), slog.LevelInfo, "event pilot stage", attributes...)
			w.WriteHeader(http.StatusNoContent)
			return
		}
		hasEventLink, approved := eventLinks[event.ClipID]
		if !approved {
			http.Error(w, "invalid event", http.StatusBadRequest)
			return
		}
		switch event.Source {
		case "":
			event.Source = "share"
		case "share", "event":
		default:
			http.Error(w, "invalid event", http.StatusBadRequest)
			return
		}
		eventID := byClip[event.ClipID]
		if event.Channel != "" && (eventID == "" ||
			(event.Source == "share" && event.Entry != "moment" && event.Entry != "angle")) {
			http.Error(w, "invalid event", http.StatusBadRequest)
			return
		}
		switch event.Stage {
		case "opened", "video_playing", "free_view_opened", "moment_link_copied", "moment_link_handed_off", replayEntryStage, sharedViewEntryStage:
		case "free_view_orbited":
			if event.Entry == "" {
				http.Error(w, "invalid event", http.StatusBadRequest)
				return
			}
		case "shared_view_requested", "shared_view_drawn":
			if event.Entry != "angle" {
				http.Error(w, "invalid event", http.StatusBadRequest)
				return
			}
		case "event_link_clicked":
			if !hasEventLink {
				http.Error(w, "invalid event", http.StatusBadRequest)
				return
			}
		case relatedHighlightsStage, nextReplayStage:
			fromShare := event.Source == "share" && (event.Entry == "moment" || event.Entry == "angle")
			fromEvent := event.Stage == nextReplayStage && event.Source == "event" &&
				(event.Entry == "clip" || event.Entry == "moment")
			if (!fromShare && !fromEvent) || len(collections[eventID].Clips) < 2 {
				http.Error(w, "invalid event", http.StatusBadRequest)
				return
			}
		default:
			if !pausedShare && !pausedReplay {
				http.Error(w, "invalid event", http.StatusBadRequest)
				return
			}
		}
		switch event.Entry {
		case "clip":
			if event.Source != "event" {
				http.Error(w, "invalid event", http.StatusBadRequest)
				return
			}
		case "", "moment", "angle":
		default:
			http.Error(w, "invalid event", http.StatusBadRequest)
			return
		}
		attributes := []slog.Attr{slog.String("clip_id", event.ClipID),
			slog.String("stage", event.Stage), slog.String("source", event.Source)}
		if event.Entry != "" {
			attributes = append(attributes, slog.String("entry", event.Entry))
		}
		angleArrival := event.Source == "share" && event.Entry == "angle" &&
			(event.Stage == "opened" || event.Stage == "shared_view_requested" ||
				event.Stage == "shared_view_drawn" || event.Stage == sharedViewEntryStage || pausedShare)
		fanActivity := event.Source == "share" && (event.Entry == "moment" || event.Entry == "angle") &&
			(event.Stage == "opened" || event.Stage == "video_playing" || event.Stage == "free_view_opened" ||
				event.Stage == "event_link_clicked" || event.isTimedShare())
		if eventID != "" && (event.Source == "event" || event.Channel != "" ||
			event.Stage == relatedHighlightsStage || event.Stage == nextReplayStage || angleArrival || fanActivity || pausedReplay) {
			attributes = append(attributes, slog.String("event_id", eventID))
			if event.Channel != "" {
				attributes = append(attributes, slog.String("channel", event.Channel))
			}
		}
		if event.isReplayEntry() {
			attributes = append(attributes, slog.String("outcome", event.Outcome))
			if event.WaitBucket != "" {
				attributes = append(attributes, slog.String("wait_bucket", event.WaitBucket))
			}
		}
		if event.OrbitTracking {
			attributes = append(attributes, slog.Bool("orbit_tracking", true))
		}
		if event.ShareTarget != "" {
			attributes = append(attributes, slog.String("share_target", event.ShareTarget))
		}
		logger.LogAttrs(r.Context(), slog.LevelInfo, "share pilot stage", attributes...)
		w.WriteHeader(http.StatusNoContent)
	})
}

func (e sharePilotEvent) isTimedShare() bool {
	return e.Stage == "moment_link_copied" || e.Stage == "moment_link_handed_off"
}

func (e sharePilotEvent) validShareTarget() bool {
	return e.ShareTarget == "" || (e.EventID == "" && e.Source != "" && e.Entry != "" &&
		e.isTimedShare() && (e.ShareTarget == "moment" || e.ShareTarget == "angle"))
}

func isPausedShareStage(stage string) bool {
	switch stage {
	case "shared_paused_drawn", "shared_paused_orbited", "shared_paused_motion_requested", "shared_paused_motion_drawn":
		return true
	default:
		return false
	}
}

func isPausedReplayStage(stage string) bool {
	switch stage {
	case "replay_paused_drawn", "replay_paused_orbited", "replay_paused_motion_requested", "replay_paused_motion_drawn":
		return true
	default:
		return false
	}
}

func (e sharePilotEvent) isReplayEntry() bool {
	return e.Stage == replayEntryStage || e.Stage == sharedViewEntryStage
}

func (e sharePilotEvent) validReplayFields() bool {
	if !e.isReplayEntry() {
		return e.Outcome == "" && e.WaitBucket == ""
	}
	if e.EventID != "" || e.Source == "" || e.Entry == "" {
		return false
	}
	if e.Stage == sharedViewEntryStage && (e.Source != "share" || e.Entry != "angle") {
		return false
	}
	switch e.Outcome {
	case "ready":
		switch e.WaitBucket {
		case "lt_1s", "1_to_3s", "3_to_8s", "gte_8s":
			return true
		}
	case "cancelled", "failed":
		return e.WaitBucket == ""
	}
	return false
}

func (e sharePilotEvent) validCollectionAction(collection appserver.EventCollection, byClip map[string]string) bool {
	if e.Source != "" || e.Entry != "" || e.Channel == "next" {
		return false
	}
	switch e.Stage {
	case "page_viewed", "event_page_link_copied", "event_page_link_handed_off",
		"organizer_link_clicked", "organizer_page_viewed", "organizer_check_shown", "organizer_brief_download_started":
		return e.ClipID == ""
	case "organizer_contact_clicked":
		return e.ClipID == "" && collection.OrganizerContactEnabled
	case "clip_selected":
		return byClip[e.ClipID] == e.EventID
	case "information_clicked":
		return e.ClipID == "" && collection.InformationURL != ""
	default:
		return false
	}
}
