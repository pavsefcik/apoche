import Foundation

/// Single-flight driver for ask mode, shared by the three list faces.
///
/// Guarantees that the on-device model is never asked two questions at once:
/// the newest prompt always wins, a running request finishes (or is superseded)
/// before the next one starts, and intermediate prompts typed while the model
/// is busy are coalesced into one pending request instead of queued up as
/// separate model calls. That is what used to produce "too many requests".
///
/// Timing: typing waits `debounceDelay` (0.8 s) after the last keystroke before
/// a request is sent, so a sentence can be finished in peace. A failed request
/// is retried once after `retryDelay` before the caller is told it failed.
@MainActor
final class AskSession {
    /// Called with the prompt that was ranked and the ranked entry ids, in
    /// relevance order. A prompt that was superseded or cancelled never fires.
    var onResult: ((String, [String]) -> Void)?
    /// Called when a request failed twice in a row (or with no candidates).
    var onFailure: ((String, Error) -> Void)?
    /// Called when the ranking state flips, so the field can show "Ranking…".
    var onRankingChange: ((Bool) -> Void)?

    private(set) var isRanking = false

    private struct Request {
        let prompt: String
        let ids: [String]
        let texts: [String]
        var attempt: Int
    }

    /// How long after the last keystroke the model is asked. Long enough to
    /// finish a sentence; the byte filter stays instant.
    static let debounceDelay: TimeInterval = 0.8
    private static let retryDelay: TimeInterval = 0.4

    private var debounceWork: DispatchWorkItem?
    private var retryWork: DispatchWorkItem?
    private var pending: Request?
    private var inFlight = false
    private var generation = 0

    /// Submits the latest prompt. While a request is running this replaces the
    /// pending slot; the running request's result is still delivered unless the
    /// session was cancelled or a newer prompt has already launched.
    func submit(prompt: String, ids: [String], texts: [String], immediate: Bool = false) {
        debounceWork?.cancel()
        debounceWork = nil
        retryWork?.cancel()
        retryWork = nil

        guard !prompt.isEmpty, !ids.isEmpty, ids.count == texts.count else {
            cancel()
            return
        }

        let request = Request(prompt: prompt, ids: ids, texts: texts, attempt: 0)
        if immediate {
            pending = request
            pump()
        } else {
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.pending = request
                self.pump()
            }
            debounceWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.debounceDelay, execute: work)
        }
    }

    /// Drops everything pending. An in-flight request keeps running until the
    /// model returns, but its result is ignored.
    func cancel() {
        debounceWork?.cancel()
        debounceWork = nil
        retryWork?.cancel()
        retryWork = nil
        pending = nil
        generation += 1
        setRanking(false)
    }

    private func pump() {
        guard !inFlight, let request = pending else { return }
        pending = nil
        inFlight = true
        generation += 1
        let gen = generation
        setRanking(true)

        Task { [weak self] in
            do {
                let indices = try await SemanticRanker.shared.rank(
                    prompt: request.prompt,
                    candidates: request.texts
                )
                let ranked = indices.compactMap { index in
                    request.ids.indices.contains(index) ? request.ids[index] : nil
                }
                guard let self else { return }
                self.inFlight = false
                guard self.generation == gen else {
                    self.finish()
                    return
                }
                self.setRanking(false)
                self.onResult?(request.prompt, ranked)
                self.finish()
            } catch {
                guard let self else { return }
                self.inFlight = false
                guard self.generation == gen, !(error is CancellationError) else {
                    self.finish()
                    return
                }
                guard request.attempt == 0 else {
                    AppDelegate.log("ask failed: \(error.localizedDescription)")
                    self.setRanking(false)
                    self.onFailure?(request.prompt, error)
                    self.finish()
                    return
                }
                AppDelegate.log("ask retry after: \(error.localizedDescription)")
                // One retry handles transient failures (model busy from another
                // face, interrupted generation) without bothering the user.
                var retry = request
                retry.attempt = 1
                let work = DispatchWorkItem { [weak self] in
                    guard let self, self.generation == gen else { return }
                    self.pending = retry
                    self.pump()
                }
                retryWork = work
                DispatchQueue.main.asyncAfter(deadline: .now() + Self.retryDelay, execute: work)
            }
        }
    }

    /// A newer prompt may have arrived while the previous request was running.
    private func finish() {
        if !inFlight, pending != nil {
            pump()
        }
    }

    private func setRanking(_ value: Bool) {
        guard isRanking != value else { return }
        isRanking = value
        onRankingChange?(value)
    }
}
