package publication

import (
	"bytes"
	"encoding/json"
	"fmt"
	"math"
	"net/url"
	"path"
	"regexp"

	"github.com/Hosi121/rangle/internal/stream"
)

// This transport profile changes interval coverage, never the RGS1 wire clock.
const segmentedCodec = "rangle-temporal-rgs1-segments-v1"

var (
	indexedModelName   = regexp.MustCompile(`^model-[0-9]{5}\.rgs$`)
	indexedMetricsName = regexp.MustCompile(`^metrics-[0-9]{5}\.json$`)
)

func segmentNames(index int) (string, string) {
	if index == 0 {
		return "model.rgs", "metrics.json"
	}
	return fmt.Sprintf("model-%05d.rgs", index), fmt.Sprintf("metrics-%05d.json", index)
}

func validateSegmentedModels(files map[string][]byte, e entry, a Approval, origin *url.URL, prefix string) error {
	sceneData := files[prefix+"scene.json"]
	var s scene
	if err := decode(sceneData, &s); err != nil {
		return fmt.Errorf("segmented scene: %w", err)
	}
	if s.FrameCount < 2 || s.FrameCount > 15000 || !finite(s.FrameRate) || s.FrameRate <= 0 || s.FrameRate > 240 {
		return fmt.Errorf("invalid segmented scene clock")
	}
	// Each independently decoded model has N samples and the existing RGS1
	// sample span (N-1)/FPS. Transport covers N/FPS, holding the final sample
	// until the next independent interval. Do not reinterpret legacy durations.
	coverage := float64(s.FrameCount) / s.FrameRate
	local := e
	local.Manifest = stream.Manifest{Representations: []stream.Representation{{Segments: []stream.Segment{{DurationSeconds: float64(s.FrameCount-1) / s.FrameRate}}}}}
	renditions := e.Manifest.Representations
	inputs := make([]string, len(renditions[0].Segments))
	for _, r := range renditions {
		if !bytes.Equal(files[r.InitURL], sceneData) {
			return fmt.Errorf("%s scene differs from the full representation", r.ID)
		}
		if len(renditions) > 1 && s.Timeline != nil {
			// The same relative string can target a different video in lite/.
			init := origin.ResolveReference(&url.URL{Path: r.InitURL})
			linked, err := init.Parse(s.Timeline.PreviewURL)
			if err != nil {
				return fmt.Errorf("%s scene has an invalid preview URL", r.ID)
			}
			preview, err := assetPath(linked.String(), origin)
			if err != nil || preview != prefix+"preview.webm" {
				return fmt.Errorf("%s scene must reference the shared preview", r.ID)
			}
		}
		tier := path.Dir(r.InitURL) + "/"
		for i, segment := range r.Segments {
			if math.Abs(segment.DurationSeconds-coverage) > 1e-6 || math.Abs(segment.StartSeconds-float64(i)*coverage) > 1e-6 {
				return fmt.Errorf("%s segment %d coverage differs from shared scene clock", r.ID, i)
			}
			_, metricsName := segmentNames(i)
			metrics := files[tier+metricsName]
			if err := validateSceneModel(sceneData, files[segment.URL], metrics, local, a, len(inputs)*s.FrameCount); err != nil {
				return fmt.Errorf("%s segment %d: %w", r.ID, i, err)
			}
			// Compare the input across qualities, not across independent windows.
			var binding struct {
				Index *int     `json:"segment_index"`
				Start *float64 `json:"global_start_seconds"`
				Input string   `json:"input_sha256"`
			}
			if err := json.Unmarshal(metrics, &binding); err != nil || binding.Index == nil || binding.Start == nil ||
				*binding.Index != segment.Index || !finite(*binding.Start) || *binding.Start < 0 || math.Abs(*binding.Start-segment.StartSeconds) > 1e-6 {
				return fmt.Errorf("%s segment %d metrics lack matching global binding", r.ID, i)
			}
			if r.ID == "full" {
				inputs[i] = binding.Input
			} else if binding.Input != inputs[i] {
				return fmt.Errorf("%s segment %d has a different source input", r.ID, i)
			}
		}
	}
	// The ordinary video covers all N samples of all intervals. This remains
	// an EBML/timestamp gate, not proof of successful video frame decoding.
	return validateWebM(files[prefix+"preview.webm"], len(inputs)*s.FrameCount, float32At(files[prefix+"model.rgs"][20:24]))
}
