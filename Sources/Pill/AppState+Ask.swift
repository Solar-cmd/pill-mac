import AppKit

/// Questions that bring extra context: screenshots, copied images, the last chat.
extension AppState {
    func askAboutScreen(_ question: String) {
        lastTurnWasWork = false
        guard isOnline else { error = "/screen needs Claude, and you're offline."; return }
        guard ScreenGrab.hasPermission else {
            CGRequestScreenCaptureAccess()   // shows macOS's prompt and lists Pill in System Settings
            error = "/screen needs Screen Recording permission. Allow Pill in System Settings → Privacy & Security → Screen & System Audio Recording, then reopen Pill."
            return
        }
        isLoading = true
        let request = requestID
        Task { @MainActor in
            do {
                let jpeg = try await ScreenGrab.capture()
                // Cancelled, closed or replaced by a newer message while capturing: drop it.
                guard self.isLoading, self.requestID == request else { return }
                self.askWithImage(question, image: jpeg, note: "with screenshot", label: "[shared a screenshot] ")
            } catch {
                guard self.requestID == request else { return }
                self.finish("Couldn't capture the screen: \(error.localizedDescription)")
            }
        }
    }

    /// Sends an image (screenshot or copied picture) with the question. Images need Claude.
    func askWithImage(_ question: String, image: Data, note: String, label: String) {
        lastTurnWasWork = false
        guard isOnline else { error = "Images need Claude, and you're offline."; return }
        isLoading = true
        footnote = note
        pendingQuestion = label + question
        claude.run(
            prompt: withHistory(question),
            image: image,
            model: model,
            onDelta: { [weak self] t in self?.appendDelta(t) },
            onResult: { [weak self] r in
                guard let self else { return }
                self.flushDeltas()
                if self.answer.isEmpty { self.answer = r }
            },
            onFinish: { [weak self] err in self?.finish(err) })
    }

    // MARK: Last chat

    func saveLastChat() { LastChat.save(history) }

    func restoreLastChat() {
        let turns = LastChat.load()
        guard let last = turns.last else {
            isCommandOutput = true
            input = ""
            answer = "No earlier conversation yet."
            return
        }
        history = turns
        // A /work chat comes back with its tag, so a reply continues the task.
        let workGoal = last.user.hasPrefix("/work ") ? String(last.user.dropFirst("/work ".count)) : nil
        lastTurnWasWork = workGoal != nil
        chip = workGoal == nil ? nil : "work"
        input = workGoal ?? last.user
        lastSubmitted = input
        answer = last.assistant
        isCommandOutput = false
        footnote = "Last chat · \(turns.count) message\(turns.count == 1 ? "" : "s")"
        selectMessage()   // type to reply and keep going
        prepare()
    }

}
