package main

import (
	"fmt"
	"net/http"
	"path"
	"regexp"
	"strings"

	"github.com/Hosi121/rangle/internal/catalog"
)

var withdrawnClipID = regexp.MustCompile(`^[A-Za-z0-9_-]{1,64}$`)

type withdrawnClips struct {
	ids         map[string]bool
	legacyPaths map[string]bool
}

func configuredWithdrawals(configured string, clips *catalog.Catalog) (withdrawnClips, error) {
	if configured == "" {
		return withdrawnClips{}, nil
	}
	if clips == nil {
		return withdrawnClips{}, fmt.Errorf("clip withdrawal requires a catalog")
	}
	values := strings.Split(configured, ",")
	if len(values) > 30 {
		return withdrawnClips{}, fmt.Errorf("clip withdrawal accepts at most 30 clip IDs")
	}
	result := withdrawnClips{ids: make(map[string]bool, len(values)), legacyPaths: make(map[string]bool)}
	for _, value := range values {
		id := strings.TrimSpace(value)
		if !withdrawnClipID.MatchString(id) || result.ids[id] {
			return withdrawnClips{}, fmt.Errorf("clip withdrawal requires distinct clip IDs")
		}
		result.ids[id] = true
		entry, exists := clips.Metadata(id)
		if !exists {
			continue // The clip may already have been omitted from a newer catalog.
		}
		for _, media := range []string{entry.PreviewURL, entry.SceneURL} {
			if strings.HasPrefix(media, "/") {
				result.legacyPaths[media] = true
			}
		}
	}
	if len(result.legacyPaths) != 0 {
		for _, manifest := range clips.Manifests() {
			if !result.ids[manifest.ClipID] {
				entry, _ := clips.Metadata(manifest.ClipID)
				delete(result.legacyPaths, entry.PreviewURL)
				delete(result.legacyPaths, entry.SceneURL)
			}
		}
	}
	return result, nil
}

func (withdrawn withdrawnClips) servesGone(w http.ResponseWriter, r *http.Request) bool {
	if len(withdrawn.ids) == 0 {
		return false
	}
	clean := path.Clean(r.URL.Path)
	switch clean {
	case "/demo", "/demo/index.html":
		for _, id := range r.URL.Query()["clip"] {
			if withdrawn.ids[id] {
				w.Header().Set("Cache-Control", "no-store")
				w.Header().Set("Content-Type", "text/html; charset=utf-8")
				w.Header().Set("X-Content-Type-Options", "nosniff")
				w.WriteHeader(http.StatusGone)
				if r.Method == http.MethodGet {
					_, _ = fmt.Fprint(w, `<!doctype html><html lang="ja"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>公開を終了しました | RANGLE</title><h1>このハイライトは公開を終了しました</h1><a href="/demo/">フィードを見る</a></html>`)
				}
				return true
			}
		}
	}
	if !withdrawn.hidesPath(clean) {
		return false
	}
	w.Header().Set("Cache-Control", "no-store")
	http.Error(w, "clip no longer available", http.StatusGone)
	return true
}

func (withdrawn withdrawnClips) hidesPath(clean string) bool {
	if withdrawn.legacyPaths[clean] ||
		strings.HasPrefix(clean, "/demo/") && withdrawn.legacyPaths[strings.TrimPrefix(clean, "/demo")] {
		return true
	}
	for _, prefix := range []string{"/assets/", "/manifests/", "/api/v1/clips/", "/demo/share/", "/demo/manifests/"} {
		if tail, ok := strings.CutPrefix(clean, prefix); ok {
			id, _, _ := strings.Cut(tail, "/")
			return withdrawn.ids[id]
		}
	}
	if tail, ok := strings.CutPrefix(clean, "/demo/assets/"); ok {
		id, rest, _ := strings.Cut(tail, "/")
		// Clip files use id/revision/representation/file. Flutter also has
		// ordinary resource directories below /demo/assets/.
		if withdrawn.ids[id] && strings.Count(rest, "/") == 2 {
			return true
		}
	}
	return false
}
