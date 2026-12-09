package appserver

import (
	"bytes"
	"fmt"
	"html/template"
	"io"
	"net/http"
	"net/url"
	"strings"
	"unicode"
)

const organizerPath = "/demo/organizers.html"
const organizerMarker = "<!-- rangle-organizer-pilot -->"

type organizerPage struct {
	before, after []byte
	contactURL    string
}

var organizerPilotTags = template.Must(template.New("organizer-pilot").Parse(`
  {{if .ContactURL}}<meta name="rangle-organizer-contact" content="{{.ContactURL}}">{{end}}
  {{if .EventID}}<meta name="rangle-organizer-pilot" data-event-id="{{.EventID}}" data-channel="{{.Channel}}">
  <script src="/event-assets/measure.js" defer></script>
  {{end}}
`))

// Older Web builds still serve the organizer page as a plain static asset.
func loadOrganizerPage(item asset, contactURL string) (*organizerPage, error) {
	if contactURL != "" {
		parsed, err := url.Parse(contactURL)
		if err != nil || len(contactURL) > 1024 || strings.Contains(contactURL, "\\") ||
			strings.IndexFunc(contactURL, func(r rune) bool { return unicode.IsSpace(r) || unicode.IsControl(r) }) >= 0 ||
			parsed.Scheme != "https" || parsed.Hostname() == "" || parsed.User != nil {
			return nil, fmt.Errorf("organizer contact must be an absolute HTTPS URL without credentials")
		}
		contactURL = parsed.String()
	}
	if item.file != nil {
		const maxSize = 32 << 10
		data, err := io.ReadAll(io.NewSectionReader(item.file, 0, maxSize+1))
		if err == nil && len(data) <= maxSize && bytes.Count(data, []byte(organizerMarker)) == 1 &&
			(contactURL == "" || bytes.Contains(data, []byte(`id="organizer-contact-link"`))) {
			before, after, _ := bytes.Cut(data, []byte(organizerMarker))
			return &organizerPage{before, after, contactURL}, nil
		}
	}
	if contactURL != "" {
		return nil, fmt.Errorf("organizer contact requires a Web build with the organizer inquiry link")
	}
	return nil, nil
}

func organizerLink(eventID, channel string) string {
	params := url.Values{"from_event": {eventID}}
	if channel != "" {
		params.Set("channel", channel)
	}
	return organizerPath + "?" + params.Encode()
}

func (h *Handler) serveOrganizerPage(w http.ResponseWriter, r *http.Request) bool {
	eventID, channel := h.organizerAttribution(r.URL.RawQuery)
	if eventID == "" && h.organizer.contactURL == "" {
		return false
	}
	var body bytes.Buffer
	body.Write(h.organizer.before)
	if err := organizerPilotTags.Execute(&body, struct{ EventID, Channel, ContactURL string }{
		eventID, channel, h.organizer.contactURL,
	}); err != nil {
		return false
	}
	body.Write(h.organizer.after)
	writeShareHTML(w, r, body.Bytes())
	return true
}

func (h *Handler) organizerAttribution(rawQuery string) (eventID, channel string) {
	if len(rawQuery) > 256 {
		return "", ""
	}
	params, err := url.ParseQuery(rawQuery)
	if err != nil || len(params["from_event"]) != 1 || !validID(params.Get("from_event")) {
		return "", ""
	}
	for key := range params {
		if key != "from_event" && key != "channel" {
			return "", ""
		}
	}
	eventID, channel = params.Get("from_event"), eventChannel(params["channel"])
	if (params.Has("channel") && channel == "") || h.eventPages["/event/"+eventID][channel] == nil {
		return "", ""
	}
	return eventID, channel
}
