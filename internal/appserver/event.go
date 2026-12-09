package appserver

import (
	"bytes"
	_ "embed"
	"fmt"
	"html/template"
	"net/url"
	"slices"
	"strconv"
)

// EventCollection is a reviewed set of public video clips for one distribution URL.
type EventCollection struct {
	Name, Venue, Date, InformationURL, InformationLabel string
	Clips                                               []EventClip
	OrganizerContactEnabled                             bool
}

type EventClip struct {
	ID, Revision, Title string
}

type eventClipPage struct {
	ID, Title, Link, Poster                  string
	ReplayLabel, ReplaySeconds, ReplayMillis string
	Earlier                                  bool
}

type eventReplayNext struct {
	eventID      string
	clip         eventClipPage
	index, total int
}

type nextReplayCard struct {
	URL, Title, Poster string
}

type eventReplaySequence struct {
	Next            nextReplayCard
	Position, Total int
}

// A route takes each viewer through the collection once, starting at their landing clip.
func (h *Handler) eventReplaySequence(current, eventID string, params, query url.Values) eventReplaySequence {
	next := h.nextReplay[current]
	if eventID == "" || next.eventID != eventID || next.total < 2 {
		return eventReplaySequence{}
	}
	start := current
	index := next.index
	if params.Get("via") == "event" && params.Get("channel") == "next" {
		starts := query["start"]
		if len(starts) != 1 || h.nextReplay[starts[0]].eventID != eventID || starts[0] == current {
			return eventReplaySequence{}
		}
		start = starts[0]
		index = h.nextReplay[start].index
		params.Set("start", start)
	}
	position := (next.index-index+next.total)%next.total + 1
	sequence := eventReplaySequence{Position: position, Total: next.total}
	if position == next.total {
		return sequence
	}
	title := next.clip.ReplayLabel
	if title == "" {
		title = next.clip.Title
	}
	sequence.Next = nextReplayCard{next.clip.replayLink("next", start), title, next.clip.Poster}
	return sequence
}

//go:embed event.html
var eventMarkup string

//go:embed event-measure.js
var eventMeasurement []byte

//go:embed event-share.js
var eventSharing []byte

const eventMeasurementPath = "/event-assets/measure.js"
const eventSharingPath = "/event-assets/share.js"

var eventTemplate = template.Must(template.New("event").Parse(eventMarkup))

func ValidEventChannel(value string) bool {
	return value == "sns" || value == "qr" || value == "share" || value == "next" || value == "feed" || value == "event-share"
}

func eventChannel(values []string) string {
	if len(values) == 1 && ValidEventChannel(values[0]) {
		return values[0]
	}
	return ""
}

func eventVariant(variants map[string][]byte, query url.Values) []byte {
	channel := eventChannel(query["channel"])
	if channel == "next" {
		channel = "share"
	}
	if after := query["after"]; (channel == "share" || channel == "feed") && len(after) == 1 && validID(after[0]) {
		if page := variants[channel+":"+after[0]]; page != nil {
			return page
		}
	}
	if channel == "feed" {
		return variants[""]
	}
	return variants[channel]
}

func (clip eventClipPage) replayLink(channel, start string) string {
	params := url.Values{"clip": {clip.ID}, "via": {"event"}}
	if channel != "" {
		params.Set("channel", channel)
	}
	if clip.ReplayMillis != "" {
		params.Set("t", clip.ReplayMillis)
	}
	if start != "" {
		params.Set("start", start)
	}
	return (&url.URL{Path: "/demo/", RawQuery: params.Encode()}).String()
}

func (h *Handler) renderEventCollections(events map[string]EventCollection) (map[string]map[string][]byte, error) {
	if len(events) == 0 {
		return nil, nil
	}
	pages := make(map[string]map[string][]byte, len(events))
	h.nextReplay = make(map[string]eventReplayNext)
	var organizerURL string
	if _, ok := h.assets[organizerPath]; ok {
		organizerURL = organizerPath
	}
	for id, event := range events {
		if !validID(id) || len(event.Clips) == 0 {
			return nil, fmt.Errorf("invalid public event collection %q", id)
		}
		permalink := *h.share.origin
		permalink.Path = "/event/" + id
		shareURL := permalink
		shareURL.RawQuery = url.Values{"channel": {"event-share"}}.Encode()
		image := *h.share.origin
		image.Path = defaultShareImage
		clips := make([]eventClipPage, 0, len(event.Clips))
		for _, clip := range event.Clips {
			if !validID(clip.ID) {
				return nil, fmt.Errorf("invalid clip in public event collection %q", id)
			}
			card := eventClipPage{ID: clip.ID, Title: clip.Title, Poster: h.clipPoster(clip.ID, clip.Revision)}
			if published, ok := h.share.find(clip.ID); ok && published.HasVideo && published.EventDistribution &&
				published.Revision == clip.Revision && published.FeaturedReplay != nil && published.FeaturedReplay.PositionMS != nil {
				featured := published.FeaturedReplay
				ms := *featured.PositionMS
				card.ReplayLabel, card.ReplaySeconds, card.ReplayMillis = featured.Label, displaySeconds(ms), strconv.Itoa(ms)
				if poster, sample := h.clipMomentPoster(clip.ID, clip.Revision, ms); poster != "" && sample == ms && isExactPreviewFrame(ms, published.PreviewFrameRate) {
					card.Poster = poster
				}
			}
			if image.Path == defaultShareImage && card.Poster != "" {
				image.Path = card.Poster
			}
			clips = append(clips, card)
		}
		if len(clips) > 1 {
			for i, card := range clips {
				h.nextReplay[card.ID] = eventReplayNext{id, clips[(i+1)%len(clips)], i, len(clips)}
			}
		}
		variants := make(map[string][]byte, 6+2*len(clips))
		render := func(channel string, order []eventClipPage) ([]byte, error) {
			var page bytes.Buffer
			link := organizerURL
			if h.organizer != nil {
				link = organizerLink(id, channel)
			}
			err := eventTemplate.Execute(&page, struct {
				Event                                           EventCollection
				Clips                                           []eventClipPage
				ID, Channel, URL, ShareURL, Image, OrganizerURL string
				OrganizerTracked                                bool
			}{event, order, id, channel, permalink.String(), shareURL.String(), image.String(), link, h.organizer != nil})
			return page.Bytes(), err
		}
		for _, channel := range []string{"", "sns", "qr", "share", "feed", "event-share"} {
			if channel == "feed" && len(clips) < 2 {
				continue
			}
			for i := range clips {
				clips[i].Link = clips[i].replayLink(channel, "")
			}
			page, err := render(channel, clips)
			if err != nil {
				return nil, fmt.Errorf("render public event collection %q: %w", id, err)
			}
			variants[channel] = page
			if (channel != "share" && channel != "feed") || len(clips) < 2 {
				continue
			}
			// Keep the clip that led to the list at the end so another replay appears first.
			for i, earlier := range clips {
				earlier.Earlier = true
				order := slices.Concat(clips[:i], clips[i+1:], []eventClipPage{earlier})
				page, err := render(channel, order)
				if err != nil {
					return nil, fmt.Errorf("render public event collection %q: %w", id, err)
				}
				variants[channel+":"+earlier.ID] = page
			}
		}
		pages[permalink.Path] = variants
	}
	return pages, nil
}
