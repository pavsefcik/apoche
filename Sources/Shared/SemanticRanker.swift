import Foundation
import FoundationModels

/// Availability of Apple's on-device Foundation Models model, in the shape the
/// panels need: either it can rank or it carries the reason it cannot.
enum SemanticAvailability: Equatable {
    case available
    case unavailable(String)
}

/// Structured answer from the model: 1-based candidate numbers, most relevant
/// first. Only numbers come back — never sentences — so the panel can only
/// ever show saved entries, not model prose.
@Generable
struct SemanticRanking {
    @Guide(description: "1-based candidate numbers, most relevant first; empty when none fit")
    var indices: [Int]
}

/// English keywords/synonyms for a query, used when the query and the stored
/// entries are in different languages (for example German "Vater" → "father").
@Generable
struct SemanticExpansion {
    @Guide(description: "1 to 6 English keywords or synonyms that mean the same as the query")
    var keywords: [String]
}

/// Asks the on-device Foundation Models model which saved entries fit a plain
/// language query.
///
/// Two things this type exists to prevent:
/// - **Concurrent requests on one session.** `LanguageModelSession` rejects a
///   second `respond` while one is running (`concurrentRequests`, which surfaces
///   as "too many requests"), and actor reentrancy would let that happen. A
///   fresh session is created per request and an explicit busy gate admits one
///   request at a time.
/// - **Transcript growth.** Reusing a session across queries appends every
///   prompt and candidate list to its transcript, making each later request
///   slower and larger. A fresh session per call keeps every request the same
///   size.
actor SemanticRanker {
    static let shared = SemanticRanker()

    enum RankError: LocalizedError {
        case busy

        var errorDescription: String? {
            "model is busy"
        }
    }

    /// What the model is told once per request. Kept short: the whole
    /// conversation has to fit the model's small context window.
    private static let instructions = """
    You rank saved clipboard entries and copied file paths against a user's query. \
    Each candidate is numbered. The query and the candidates may be in different languages: \
    match by meaning, not spelling (for example German 'Vater' matches English 'father', \
    'Sohn' matches 'son'). Return only the numbers of candidates that genuinely fit, \
    most relevant first. Never invent candidates; return an empty list when none fit.
    """

    private static let expansionInstructions = """
    Translate the user's search query into 1 to 4 English keywords or synonyms that would \
    appear in a matching text. Output keywords only. For example German 'Vater' -> 'father', \
    'Sohn' -> 'son', 'Rechnung' -> 'invoice'.
    """

    private var isBusy = false

    /// Availability from the current process. Cheap enough to read per query.
    nonisolated static var availability: SemanticAvailability {
        switch SystemLanguageModel.default.availability {
        case .available:
            return .available
        case .unavailable(let reason):
            return .unavailable(reason.shortDescription)
        @unknown default:
            return .unavailable("unknown")
        }
    }

    /// English keywords for a query that had no literal match in the entries
    /// (e.g. German "Vater" → "father"), so the caller can find matching
    /// entries that are old, long, or outside the recent-candidate window.
    /// Returns an empty list when the model offers nothing usable.
    func expand(prompt: String) async throws -> [String] {
        guard !prompt.isEmpty else { return [] }
        guard !isBusy else { throw RankError.busy }
        isBusy = true
        defer { isBusy = false }

        try Task.checkCancellation()

        let session = LanguageModelSession(instructions: Self.expansionInstructions)
        let response = try await session.respond(to: prompt, generating: SemanticExpansion.self)

        try Task.checkCancellation()

        var seen = Set<String>()
        var result: [String] = []
        for raw in response.content.keywords {
            let word = AskQuery.fold(raw)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard word.count >= 2, word.count <= 40, !word.contains(" ") else { continue }
            guard seen.insert(word).inserted else { continue }
            result.append(word)
            if result.count == 6 { break }
        }
        return result
    }

    /// Returns 0-based candidate indices, most relevant first, validated against
    /// `candidates.count` and deduplicated. The caller maps them back to rows.
    /// Throws `RankError.busy` without waiting when another request is running.
    func rank(prompt: String, candidates: [String], keywords: [String] = []) async throws -> [Int] {
        guard !candidates.isEmpty else { return [] }
        guard !isBusy else { throw RankError.busy }
        isBusy = true
        defer { isBusy = false }

        try Task.checkCancellation()

        let numbered = candidates.enumerated()
            .map { "\($0.offset + 1). \($0.element)" }
            .joined(separator: "\n")
        let related = keywords.isEmpty ? "" : "\nRelated terms: \(keywords.joined(separator: ", "))"
        let request = """
        Query: \(prompt)\(related)

        Candidates:
        \(numbered)

        Numbers of the candidates that fit the query, most relevant first:
        """

        let session = LanguageModelSession(instructions: Self.instructions)
        let response = try await session.respond(to: request, generating: SemanticRanking.self)

        try Task.checkCancellation()

        var seen = Set<Int>()
        var result: [Int] = []
        for number in response.content.indices {
            let index = number - 1
            guard candidates.indices.contains(index), seen.insert(index).inserted else { continue }
            result.append(index)
        }
        return result
    }
}

private extension SystemLanguageModel.Availability.UnavailableReason {
    /// A short, user-facing cause for the search field's status line.
    var shortDescription: String {
        switch self {
        case .deviceNotEligible: return "device not eligible"
        case .appleIntelligenceNotEnabled: return "Apple Intelligence off"
        case .modelNotReady: return "model not ready"
        @unknown default: return "unavailable"
        }
    }
}
