package appserver

import (
	"bytes"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"html/template"
	"io"
	"math"
	"net"
	"net/http"
	"net/url"
	"strconv"
	"strings"

	"github.com/Hosi121/rangle/internal/catalog"
	"github.com/Hosi121/rangle/internal/replayview"
)

const shareMarker = "<!-- rangle-share-card -->"
const shareArrivalMarker = "<!-- rangle-share-arrival -->"
const defaultShareImage = "/demo/share/default.png"
const momentPosterIntervalMS = 250

// ShareClip is the public metadata needed to render a link card.
type ShareClip struct {
	Title              string
	Revision           string
	ReplayViewRevision string
	HasVideo           bool
	PreviewFrameRate   float64
	SharePilot         bool
	EventDistribution  bool
	RelatedEventID     string
	FeaturedReplay     *catalog.FeaturedReplay
}

type sharePage struct {
	origin  *url.URL
	before  []byte
	after   []byte
	tail    []byte
	arrival bool
	find    func(string) (ShareClip, bool)
}

var shareTags = template.Must(template.New("share-tags").Parse(`
  <meta property="og:title" content="{{.Title}}">
  <meta property="og:description" content="{{.Description}}">
  <meta property="og:type" content="website">
  <meta property="og:site_name" content="Rangle">
  <meta property="og:locale" content="ja_JP">
  <meta property="og:url" content="{{.URL}}">
  <meta property="og:image" content="{{.Image}}">
  <meta property="og:image:alt" content="{{.ImageAlt}}">
  <meta name="twitter:card" content="summary_large_image">
  <meta name="rangle-share-pilot" content="{{.PilotClipID}}">
  {{if .EventChannel}}<meta name="rangle-event-channel" content="{{.EventChannel}}">{{end}}
  {{if .RelatedEventID}}<meta name="rangle-related-event" content="{{.RelatedEventID}}">{{end}}
  {{if .Sequence.Position}}<meta name="rangle-event-replay-progress" content="{{.Sequence.Position}}/{{.Sequence.Total}}">{{end}}
  {{with .Sequence.Next}}{{if .URL}}<meta name="rangle-next-replay" content="{{.URL}}">
  <meta name="rangle-next-replay-title" content="{{.Title}}">
  {{if .Poster}}<meta name="rangle-next-replay-poster" content="{{.Poster}}">{{end}}{{end}}{{end}}
  {{if .ShowArrival}}<link rel="stylesheet" href="/demo/share-arrival.css">{{end}}
`))

var shareArrival = template.Must(template.New("share-arrival").Parse(`
  <aside id="rangle-share-arrival" aria-label="{{.Label}}"{{with .Paused}}
    data-paused-url="{{.URL}}" data-paused-bytes="{{.Size}}" data-paused-sha256="{{.SHA256}}"
    data-paused-source-sha256="{{.SourceSHA256}}" data-paused-frame="{{.Frame}}"{{end}}>
    <img src="{{.Poster}}" alt="{{.Alt}}" fetchpriority="high">
    <div class="share-arrival-caption">
      <p>{{.Label}} <span>{{.Seconds}}秒</span></p>
      <h1>{{.Title}}</h1>
      <p role="status">リプレイを開いています</p>
    </div>
  </aside>
`))

func (h *Handler) newSharePage(origin string, find func(string) (ShareClip, bool)) (*sharePage, error) {
	base, err := url.Parse(origin)
	if err != nil || base.Hostname() == "" || base.User != nil || base.RawQuery != "" ||
		base.ForceQuery || base.Fragment != "" || (base.Path != "" && base.Path != "/") {
		return nil, fmt.Errorf("share origin must be an HTTPS or loopback HTTP origin")
	}
	host := base.Hostname()
	if base.Scheme != "https" && !(base.Scheme == "http" && (host == "localhost" || net.ParseIP(host).IsLoopback())) {
		return nil, fmt.Errorf("share origin must be an HTTPS or loopback HTTP origin")
	}
	if find == nil {
		return nil, fmt.Errorf("share cards require public clip metadata")
	}
	if _, ok := h.assets[defaultShareImage]; !ok {
		return nil, fmt.Errorf("share cards require the default cover image")
	}
	index := h.assets["/demo/"].file
	info, err := index.Stat()
	if err != nil || info.Size() > 64<<10 {
		return nil, fmt.Errorf("share cards require an index of at most 64 KiB")
	}
	page, err := io.ReadAll(io.NewSectionReader(index, 0, info.Size()))
	if err != nil || bytes.Count(page, []byte(shareMarker)) != 1 {
		return nil, fmt.Errorf("share cards require one index marker")
	}
	before, after, _ := bytes.Cut(page, []byte(shareMarker))
	if bytes.Count(after, []byte(shareArrivalMarker)) > 1 {
		return nil, fmt.Errorf("share cards require at most one arrival marker")
	}
	after, tail, hasMarker := bytes.Cut(after, []byte(shareArrivalMarker))
	_, hasStyles := h.assets["/demo/share-arrival.css"]
	return &sharePage{origin: base, before: before, after: after, tail: tail, arrival: hasMarker && hasStyles, find: find}, nil
}

func (h *Handler) serveSharePage(w http.ResponseWriter, r *http.Request) bool {
	if len(r.URL.RawQuery) == 0 || len(r.URL.RawQuery) > 1024+8192 {
		return false
	}
	query, err := url.ParseQuery(r.URL.RawQuery)
	if err != nil || len(query["clip"]) != 1 || !validID(query.Get("clip")) {
		return false
	}
	// The viewer reads the optional caption. Keep it out of canonical URLs and cards.
	note := query.Get("note")
	if len(query["note"]) > 1 || len(note) > 8192 || len(r.URL.RawQuery)-len(note) > 1024 {
		return false
	}
	query.Del("note")
	for key := range query {
		switch key {
		case "clip", "t", "via", "view", "channel", "start", "post", "fbclid", "gclid", "igsh", "ttclid":
			continue
		}
		if !strings.HasPrefix(key, "utm_") {
			return false
		}
	}
	id := query.Get("clip")
	clip, ok := h.share.find(id)
	if !ok {
		return false
	}

	permalink := *h.share.origin
	permalink.Path = "/demo/"
	params := url.Values{"clip": {id}}
	description := "RANGLEで試合のプレーを見返す。"
	image := *h.share.origin
	image.Path = h.clipPoster(id, clip.Revision)
	var exactPoster, arrivalSeconds string
	alt := "Rangle 自由視点リプレイ"
	if image.Path == "" {
		image.Path = defaultShareImage
	} else {
		alt = clip.Title + "の映像"
	}
	if clip.HasVideo {
		description = "動画を長押しすると、角度を変えられます。"
		if ms, ok := shareMilliseconds(query["t"]); ok {
			params.Set("t", strconv.Itoa(ms))
			seconds := displaySeconds(ms)
			description = seconds + "秒から再生できます。動画を長押しすると、角度を変えられます。"
			if poster, sample := h.clipMomentPoster(id, clip.Revision, ms); poster != "" {
				image.Path = poster
				alt = clip.Title + "（通常動画の" + displaySeconds(sample) + "秒付近）"
				// An Open Graph filename can name a 250 ms sample between
				// frames. Only publish an arrival still on the preview clock.
				if sample == ms && isExactPreviewFrame(ms, clip.PreviewFrameRate) {
					exactPoster = poster
					arrivalSeconds = seconds
				}
			}
			if view := shareReplayView(query["view"], clip.Revision, clip.ReplayViewRevision); view != "" {
				params.Set("view", view)
				description = seconds + "秒のプレーを同じ角度で見返せます。"
			}
		}
		if len(query["via"]) == 1 {
			switch query.Get("via") {
			case "share":
				if params.Has("t") {
					params.Set("via", "share")
				}
			case "event":
				if !query.Has("t") || params.Has("t") {
					params.Set("via", "event")
				}
			}
		}
		if channel := eventChannel(query["channel"]); clip.EventDistribution && params.Has("via") && channel != "" {
			params.Set("channel", channel)
		}
	}
	feature := clip.FeaturedReplay
	eventArrival := clip.EventDistribution && params.Get("via") == "event" && !params.Has("view") &&
		feature != nil && feature.PositionMS != nil && params.Get("t") == strconv.Itoa(*feature.PositionMS)
	showArrival := h.share.arrival && exactPoster != "" && (params.Get("via") == "share" || eventArrival)

	var body bytes.Buffer
	body.Write(h.share.before)
	var pilotClipID, relatedEventID string
	var sequence eventReplaySequence
	if clip.SharePilot && params.Has("via") {
		pilotClipID = id
		relatedEventID = clip.RelatedEventID
		sequence = h.eventReplaySequence(id, relatedEventID, params, query)
	}
	permalink.RawQuery = params.Encode()
	err = shareTags.Execute(&body, struct {
		Title, Description, URL, Image, ImageAlt, PilotClipID, EventChannel, RelatedEventID string
		Sequence                                                                            eventReplaySequence
		ShowArrival                                                                         bool
	}{clip.Title, description, permalink.String(), image.String(), alt, pilotClipID, params.Get("channel"), relatedEventID, sequence, showArrival})
	if err != nil {
		return false
	}
	body.Write(h.share.after)
	if showArrival {
		var paused *pausedShareModel
		if params.Has("view") || eventArrival {
			paused = h.pausedShareModel(exactPoster)
		}
		label := "共有リプレイ"
		if eventArrival {
			label = feature.Label
		}
		err = shareArrival.Execute(&body, struct {
			Title, Poster, Seconds, Alt, Label string
			Paused                             *pausedShareModel
		}{clip.Title, exactPoster, arrivalSeconds, clip.Title + "の" + arrivalSeconds + "秒", label, paused})
		if err != nil {
			return false
		}
	}
	body.Write(h.share.tail)
	writeShareHTML(w, r, body.Bytes())
	return true
}

type pausedShareModel struct {
	Frame        int    `json:"frame"`
	SHA256       string `json:"sha256"`
	SourceSHA256 string `json:"source_sha256"`
	URL          string `json:"-"`
	Size         int64  `json:"-"`
}

func (h *Handler) pausedShareModel(poster string) *pausedShareModel {
	stem := strings.TrimSuffix(poster, ".jpg")
	meta := h.assets[stem+".paused.json"].file
	model := h.assets[stem+".rgs"].file
	if meta == nil || model == nil {
		return nil
	}
	info, err := meta.Stat()
	if err != nil || info.Size() <= 0 || info.Size() > 512 {
		return nil
	}
	var result pausedShareModel
	decoder := json.NewDecoder(io.NewSectionReader(meta, 0, info.Size()))
	decoder.DisallowUnknownFields()
	result.Frame = -1
	if decoder.Decode(&result) != nil || decoder.Decode(new(any)) != io.EOF ||
		result.Frame < 0 || result.Frame > 24*60*60*240 ||
		!validPausedDigest(result.SHA256) || !validPausedDigest(result.SourceSHA256) {
		return nil
	}
	file, err := model.Stat()
	if err != nil || file.Size() <= 32 || file.Size() > 12<<20 {
		return nil
	}
	result.URL, result.Size = stem+".rgs", file.Size()
	return &result
}

func validPausedDigest(value string) bool {
	if len(value) != 64 || strings.ToLower(value) != value {
		return false
	}
	_, err := hex.DecodeString(value)
	return err == nil
}
func displaySeconds(ms int) string {
	return strings.TrimRight(strings.TrimRight(fmt.Sprintf("%.3f", float64(ms)/1000), "0"), ".")
}

func isExactPreviewFrame(ms int, frameRate float64) bool {
	frame := float64(ms) * frameRate / 1000
	return frameRate > 0 && math.Abs(frame-math.Round(frame)) < 1e-6
}

func (h *Handler) clipMomentPoster(id, revision string, ms int) (string, int) {
	if !validID(id) || !validID(revision) {
		return "", 0
	}
	nearest := (ms + momentPosterIntervalMS/2) / momentPosterIntervalMS * momentPosterIntervalMS
	for _, sample := range []int{ms, nearest} {
		path := "/demo/share/" + id + "/" + revision + "-" + strconv.Itoa(sample) + "ms.jpg"
		if _, ok := h.assets[path]; ok {
			return path, sample
		}
	}
	return "", 0
}

func (h *Handler) clipPoster(id, revision string) string {
	if validID(id) && validID(revision) {
		poster := "/demo/share/" + id + "/" + revision + ".jpg"
		if _, ok := h.assets[poster]; ok {
			return poster
		}
	}
	return ""
}

func writeShareHTML(w http.ResponseWriter, r *http.Request, body []byte) {
	w.Header().Set("Cache-Control", "no-store")
	w.Header().Set("Content-Type", "text/html; charset=utf-8")
	w.Header().Set("Content-Length", strconv.Itoa(len(body)))
	if r.Method == http.MethodGet {
		_, _ = w.Write(body)
	}
}

func shareMilliseconds(values []string) (int, bool) {
	if len(values) != 1 || len(values[0]) == 0 || len(values[0]) > 8 ||
		strings.IndexFunc(values[0], func(c rune) bool { return c < '0' || c > '9' }) >= 0 {
		return 0, false
	}
	ms, err := strconv.Atoi(values[0])
	return ms, err == nil && ms <= 86400000
}

func shareReplayView(values []string, revision, replayRevision string) string {
	if len(values) != 1 {
		return ""
	}
	tokenRevision, encoded, ok := strings.Cut(values[0], ".")
	if !ok || !validID(tokenRevision) || (tokenRevision != revision && tokenRevision != replayRevision) || len(encoded) != 54 {
		return ""
	}
	if !replayview.ValidEncodedCamera(encoded) {
		return ""
	}
	if validID(replayRevision) {
		return replayRevision + "." + encoded
	}
	return values[0]
}
