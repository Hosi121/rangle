package publication

import (
	"bytes"
	"context"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func nextPreviewFixture(t *testing.T) *fixture {
	t.Helper()
	old, _ := newPairedFixture(t)
	proof, err := old.verify()
	if err != nil {
		t.Fatal(err)
	}
	next, _ := newPairedFixture(t)
	next.opts.Root = t.TempDir()
	e := &next.doc.Clips[0]
	priorManifest := e.Manifest.URL()
	next.prefix = strings.Replace(next.prefix, "/rev-a/", "/rev-b/", 1)
	files := make(map[string][]byte, len(next.files))
	for path, content := range next.files {
		if path != priorManifest {
			files[strings.Replace(path, "/rev-a/", "/rev-b/", 1)] = bytes.Clone(content)
		}
	}
	next.files = files
	e.PreviewURL = strings.Replace(e.PreviewURL, "/rev-a/", "/rev-b/", 1)
	e.SceneURL = strings.Replace(e.SceneURL, "/rev-a/", "/rev-b/", 1)
	e.ReplayViewRevision = "rev-a"
	e.Manifest.Revision = "rev-b"
	for i := range e.Manifest.Representations {
		rep := &e.Manifest.Representations[i]
		rep.InitURL = strings.Replace(rep.InitURL, "/rev-a/", "/rev-b/", 1)
		for j := range rep.Segments {
			segment := &rep.Segments[j]
			segment.URL = strings.Replace(segment.URL, "/rev-a/", "/rev-b/", 1)
		}
	}
	// Change the final video block's payload while keeping the fixture's timestamps.
	video := files[next.prefix+"preview.webm"]
	video[len(video)-1] ^= 1
	next.ledger.Clips[0].Revision = "rev-b"
	dir := t.TempDir()
	next.opts.PreviousCatalogPath = filepath.Join(dir, "previous.json")
	data := jsonBytes(old.doc)
	next.opts.PreviousSHA256 = hash(data)
	next.write(next.opts.PreviousCatalogPath, data)
	next.opts.PreviousReceiptPath = filepath.Join(dir, "previous-receipt.json")
	receipt := jsonBytes(proof)
	next.opts.PreviousReceiptSHA256 = hash(receipt)
	next.write(next.opts.PreviousReceiptPath, receipt)
	next.save()
	return next
}

func TestPreviewUpdateCanRetainSharedCameraIdentity(t *testing.T) {
	f := nextPreviewFixture(t)
	got, err := f.verify()
	if err != nil {
		t.Fatal(err)
	}
	if got.PreviousReceiptSHA256 != f.opts.PreviousReceiptSHA256 {
		t.Fatal("missing digest of the compatibility proof")
	}
}

func TestIncompatibleReplayReuseIsRejected(t *testing.T) {
	for _, tt := range []struct {
		name, errorText string
		change          func(*fixture)
	}{
		{"arbitrary revision", "pinned previous clip", func(f *fixture) {
			f.doc.Clips[0].ReplayViewRevision = "foreign"
		}},
		{"missing prior proof", "requires checked asset proofs", func(f *fixture) {
			f.opts.PreviousReceiptPath, f.opts.PreviousReceiptSHA256 = "", ""
		}},
		{"mismatched receipt digest", "receipt SHA256 mismatch", func(f *fixture) {
			f.opts.PreviousReceiptSHA256 = strings.Repeat("f", 64)
		}},
		{"changed camera", "unchanged full scene bytes", func(f *fixture) {
			f.changeJSON(f.prefix+"scene.json", func(value map[string]any) {
				value["camera"].(map[string]any)["fovYDegrees"] = 45
			})
		}},
		{"changed lightweight model", "unchanged lite segment 0", func(f *fixture) {
			segment := &f.doc.Clips[0].Manifest.Representations[1].Segments[0]
			model := f.files[segment.URL]
			model[len(model)-1] ^= 1
			segment.SHA256 = hash(model)
		}},
		{"changed sample times", "unchanged full segment 1", func(f *fixture) {
			f.doc.Clips[0].Manifest.Representations[0].Segments[1].DurationSeconds += .0000001
		}},
	} {
		t.Run(tt.name, func(t *testing.T) {
			f := nextPreviewFixture(t)
			tt.change(f)
			f.save()
			if _, err := f.verify(); err == nil || !strings.Contains(err.Error(), tt.errorText) {
				t.Fatalf("expected %q, got %v", tt.errorText, err)
			}
		})
	}
}

func TestRemoteReplayReuseNeedsRemotelyVerifiedPriorAssets(t *testing.T) {
	f := nextPreviewFixture(t)
	ctx, cancel := context.WithTimeout(context.Background(), time.Second)
	defer cancel()
	origin, err := originURL(f.opts.Origin)
	if err != nil {
		t.Fatal(err)
	}
	_, err = verify(ctx, f.opts, origin, func(context.Context, string, Proof, string) ([]byte, error) {
		t.Fatal("must reject the local-only proof before requesting assets")
		return nil, nil
	})
	if err == nil || !strings.Contains(err.Error(), "verification scope") {
		t.Fatalf("expected a previous-proof scope error, got %v", err)
	}
}
