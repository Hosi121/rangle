package main

import (
	"log/slog"
	"net/http"
	"strings"

	"github.com/Hosi121/rangle/internal/generation"
	"github.com/Hosi121/rangle/internal/serverlimit"
)

func limitAPIRequests(next http.Handler, logger *slog.Logger) http.Handler {
	limited := serverlimit.New(next, logger)
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		p := r.URL.Path
		// Pilot reporting is bounded by a separate gate when its route is enabled.
		if (strings.HasPrefix(p, "/api/") && p != sharePilotPath) || p == generation.SyncPath {
			limited.ServeHTTP(w, r)
			return
		}
		// Health, UI, manifests, and immutable media keep their existing route,
		// range, conditional-request, and cache behavior outside the API gate.
		next.ServeHTTP(w, r)
	})
}
