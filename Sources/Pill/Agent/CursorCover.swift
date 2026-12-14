import AppKit

/// Whether another app's window is over the spot Claude's cursor is on. The cursor draws above
/// everything, so over a window that covers Claude's app it would look like it's acting there;
/// it turns translucent instead (see AgentCursor.watchCover).
enum CursorCover {
    /// How see-through the cursor is while covered.
    static let coveredAlpha: CGFloat = 0.2

    /// `windows`: on-screen windows front to back, as CGWindowListCopyWindowInfo gives them.
    /// The front-most ordinary window under `point` (global top-left) decides: covered when it
    /// belongs to another app than `owner`. Menus, the Dock, overlays and other non-ordinary
    /// layers, and invisible windows, are ignored.
    static func isCovered(_ point: CGPoint, owner: pid_t, windows: [[String: Any]]) -> Bool {
        for w in windows {
            guard (w[kCGWindowLayer as String] as? Int) == 0,
                  (w[kCGWindowAlpha as String] as? Double ?? 1) > 0.05,
                  let b = w[kCGWindowBounds as String] as? [String: Any],
                  let rect = CGRect(dictionaryRepresentation: b as CFDictionary),
                  rect.contains(point) else { continue }
            return (w[kCGWindowOwnerPID as String] as? Int).map { pid_t($0) != owner } ?? false
        }
        return false
    }

    static func isCovered(_ point: CGPoint, owner: pid_t) -> Bool {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        return isCovered(point, owner: owner, windows: list)
    }
}

extension AgentCursor {
    /// Checks a few times a second while the cursor shows; fades it in and out.
    func watchCover() {
        guard coverTimer == nil else { return }
        let t = Timer(timeInterval: 0.15, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateCover() }
        }
        RunLoop.main.add(t, forMode: .common)
        coverTimer = t
    }

    func stopWatchingCover() {
        coverTimer?.invalidate()
        coverTimer = nil
        covered = false
    }

    func updateCover() {
        guard let owner = ownerPID, let p = position else { return }
        let now = CursorCover.isCovered(p, owner: owner)
        guard now != covered else { return }
        covered = now
        setOverlaysAlpha(now ? CursorCover.coveredAlpha : 1)
    }
}
