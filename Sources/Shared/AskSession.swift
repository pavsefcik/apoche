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
    /// Produces the ranked entry ids for a prompt. Runs on the main actor but
    /// awaits the ranker, so the model work stays off the main thread.
    typealias Work = @MainActor (String) async throws -> [String]

    /// Called with the prompt that was ranked and the ranked entry ids, in
    /// relevance order. A prompt that was superseded or cancelled never fires.
    var onResult: ((String, [String]) -> Void)?
    /// Called when a request failed twice in a row.
    var onFailure: ((String, Error) -> Void)?
    /// Called when the ranking state flips, so the field can show "Ranking…".
    var onRankingChange: ((Bool) -> Void)?

    private(set) var isRanking = false

    private struct Request {
        let prompt: String
        let work: Work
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
    func submit(prompt: String, immediate: Bool = false, work: @escaping Work) {
        debounceWork?.cancel()
        debounceWork = nil
        retryWork?.cancel()
        retryWork = nil

        guard !prompt.isEmpty else {
            cancel()
            return
        }

        let request = Request(prompt: prompt, work: work, attempt: 0)
        if immediate {
            pending = request
            pump()
        } else {
            let item = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.pending = request
                self.pump()
            }
            debounceWork = item
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.debounceDelay, execute: item)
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
                let ids = try await request.work(request.prompt)
                guard let self else { return }
                self.inFlight = false
                guard self.generation == gen else {
                    self.finish()
                    return
                }
                self.setRanking(false)
                self.onResult?(request.prompt, ids)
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
                // One retry handles transient failures (model busy from another
                // face, interrupted generation) without bothering the user.
                AppDelegate.log("ask retry after: \(error.localizedDescription)")
                var retry = request
                retry.attempt = 1
                let item = DispatchWorkItem { [weak self] in
                    guard let self, self.generation == gen else { return }
                    self.pending = retry
                    self.pump()
                }
                retryWork = item
                DispatchQueue.main.asyncAfter(deadline: .now() + Self.retryDelay, execute: item)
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
