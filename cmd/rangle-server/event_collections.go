package main

import (
	"strings"

	"github.com/Hosi121/rangle/internal/appserver"
	"github.com/Hosi121/rangle/internal/catalog"
)

func publicEventCollections(configured string, clips *catalog.Catalog, pilot map[string]bool, organizerContactEnabled bool) map[string]appserver.EventCollection {
	if len(pilot) == 0 {
		return nil
	}
	events := make(map[string]appserver.EventCollection)
	for _, value := range strings.Split(configured, ",") {
		id := strings.TrimSpace(value)
		if _, enabled := pilot[id]; !enabled {
			continue
		}
		clip, ok := clips.Metadata(id)
		if !ok || clip.Context == nil || clip.Context.Event == nil {
			continue
		}
		reviewed := clip.Context.Event
		event := events[reviewed.ID]
		if len(event.Clips) == 0 {
			event.Name = reviewed.Name
			event.OrganizerContactEnabled = organizerContactEnabled
			event.InformationURL = reviewed.InformationURL
			event.InformationLabel = "イベント案内"
			if reviewed.Kind == "match" {
				event.InformationLabel = "大会案内"
			}
			if reviewed.StartsAt != nil {
				event.Date = reviewed.StartsAt.Format("2006/01/02")
			}
			if reviewed.Venue != nil {
				event.Venue = reviewed.Venue.Name
			}
		}
		event.Clips = append(event.Clips, appserver.EventClip{ID: id, Revision: clip.Revision, Title: clip.Title})
		events[reviewed.ID] = event
	}
	return events
}
