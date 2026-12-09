package publication

import "fmt"

func previousReplayProofs(opts Options, remote bool) (map[string]CheckedClip, error) {
	if opts.PreviousReceiptPath == "" && opts.PreviousReceiptSHA256 == "" {
		return nil, nil
	}
	if opts.PreviousCatalogPath == "" || opts.PreviousReceiptPath == "" || !validHash(opts.PreviousReceiptSHA256) {
		return nil, fmt.Errorf("previous receipt requires its exact SHA256 and a pinned previous catalog")
	}
	data, err := readDocument(opts.PreviousReceiptPath)
	if err != nil {
		return nil, fmt.Errorf("previous receipt: %w", err)
	}
	if hash(data) != opts.PreviousReceiptSHA256 {
		return nil, fmt.Errorf("previous receipt SHA256 mismatch")
	}
	var receipt Receipt
	if err := decode(data, &receipt); err != nil {
		return nil, fmt.Errorf("previous receipt: %w", err)
	}
	if receipt.Version != 1 || receipt.Verifier != "rangle-publish-v1" ||
		(receipt.Scope != "local-and-remote" && (remote || receipt.Scope != "local")) {
		return nil, fmt.Errorf("previous receipt has incompatible verifier or verification scope")
	}
	proofs := make(map[string]CheckedClip, len(receipt.Checked))
	for _, checked := range receipt.Checked {
		if _, already := proofs[checked.ClipID]; already {
			return nil, fmt.Errorf("previous receipt has duplicate checked clip %q", checked.ClipID)
		}
		proofs[checked.ClipID] = checked
	}
	return proofs, nil
}

// Reuse the public camera identity only for the same scene bytes, samples and
// model bytes. Preview bytes can change independently of the 3D replay.
func verifyReplayViewReuse(candidate, previous entry, approval Approval, checked CheckedClip) error {
	old := previous.Manifest
	next := candidate.Manifest
	replayRevision := previous.ReplayViewRevision
	if replayRevision == "" {
		replayRevision = old.Revision
	}
	if candidate.ReplayViewRevision != replayRevision || old.ClipID != next.ClipID {
		return fmt.Errorf("replay view revision does not match the pinned previous clip")
	}
	if checked.ClipID != old.ClipID || checked.Revision != old.Revision ||
		checked.EntrySHA256 != contentHash(previous) || checked.Approval.ClipID != old.ClipID ||
		checked.Approval.Revision != old.Revision || checked.Approval.Status != "approved" {
		return fmt.Errorf("replay view reuse requires checked asset proofs for the pinned previous entry")
	}
	if old.Codec != next.Codec || len(old.Representations) != len(next.Representations) {
		return fmt.Errorf("replay view reuse requires unchanged codec and renditions")
	}
	for i, rep := range next.Representations {
		history := old.Representations[i]
		before, after := checked.Approval.Files[history.InitURL], approval.Files[rep.InitURL]
		if history.ID != rep.ID || before.Bytes != history.InitSizeBytes ||
			!validHash(before.SHA256) || before != after {
			return fmt.Errorf("replay view reuse requires unchanged %s scene bytes", rep.ID)
		}
		if len(rep.Segments) != len(history.Segments) {
			return fmt.Errorf("replay view reuse requires unchanged %s segments", rep.ID)
		}
		for j, current := range rep.Segments {
			prior := history.Segments[j]
			current.URL = prior.URL
			if current != prior {
				return fmt.Errorf("replay view reuse requires unchanged %s segment %d", rep.ID, j)
			}
		}
	}
	return nil
}
