import Foundation
import SwiftUI

/// Drives word-to-word highlighting between the source text and translation.
///
/// Design rules (3.0.0 (55) section 4.3 + QA fixes #8):
/// 1. First tap on a pair of texts asks the AI once (`APIClient.ask` + `WordPairs.instructions`)
///    and caches the AI result; subsequent taps are instant (0.13s stagger on the opposite side).
/// 2. Tapping another word while the first request is still in flight shares that single
///    request and highlights the latest tapped word when it returns (no duplicate API call).
/// 3. Failed requests and keyless fallback runs are NOT cached, so retrying or adding an API
///    key later will properly ask AI.
/// 4. If a tapped word has no individual counterpart, the corresponding sentence on the
///    opposite side receives a soft 30% orange highlight.
/// 5. Tapping an already-highlighted word turns both sides off.
@MainActor
final class WordPairController: ObservableObject {
    struct Highlight: Equatable {
        var sourceWords: [Range<Int>] = []
        var targetWords: [Range<Int>] = []
        var sourceSentence: Range<Int>? = nil
        var targetSentence: Range<Int>? = nil

        var isEmpty: Bool {
            sourceWords.isEmpty && targetWords.isEmpty && sourceSentence == nil && targetSentence == nil
        }
    }

    struct CacheKey: Hashable {
        let source: String
        let target: String
        let sourceSlice: Range<Int>
        let targetSlice: Range<Int>
    }

    private struct PendingTap {
        let generation: Int
        let offset: Int
        let side: WordPairs.Side
        let source: String
        let target: String
        let ownFallback: Range<Int>
        let key: CacheKey
    }

    private enum FetchOutcome {
        case ai(WordPairs)
        case fallback(WordPairs)
    }

    typealias Fetcher = @Sendable (_ sourceSlice: String, _ targetSlice: String, _ settings: AppSettings, _ key: String) async throws -> String

    @Published private(set) var highlight = Highlight()
    @Published private(set) var isWaiting = false
    /// Total AI pair requests issued by this controller.
    private(set) var requestCount = 0

    /// Only successful AI pair responses are stored here; failures and keyless fallbacks are never cached.
    private var cache: [CacheKey: WordPairs] = [:]
    private var inFlightKey: CacheKey? = nil
    private var inFlightTask: Task<Void, Never>? = nil
    private var staggerTask: Task<Void, Never>? = nil
    private var pendingTap: PendingTap? = nil
    private var tapGeneration = 0
    private let fetcher: Fetcher

    init(fetcher: Fetcher? = nil) {
        self.fetcher = fetcher ?? Self.defaultFetch
    }

    private static let defaultFetch: Fetcher = { sourceSlice, targetSlice, settings, key in
        let client: APIClient
        #if DEBUG
        client = DebugFixtures.enabled ? DebugFixtures.client() : APIClient()
        #else
        client = APIClient()
        #endif
        let input = WordPairs.input(source: sourceSlice, target: targetSlice)
        return try await client.ask(input, instructions: WordPairs.instructions, settings: settings, apiKey: key, timeout: 25)
    }

    func clear() {
        tapGeneration &+= 1
        staggerTask?.cancel()
        staggerTask = nil
        inFlightTask?.cancel()
        inFlightTask = nil
        inFlightKey = nil
        pendingTap = nil
        isWaiting = false
        SplitStageCoordinator.shared.setPersistentGlow(false, reason: "wordPairs")
        if !highlight.isEmpty { highlight = Highlight() }
    }

    /// Handles a tap at UTF-16 `offset` on `side` (`source` or `target`).
    func tap(
        at offset: Int,
        on side: WordPairs.Side,
        source: String,
        target: String,
        store: SettingsStore,
        reduceMotion: Bool
    ) {
        let ownText = side == .source ? source : target
        let otherText = side == .source ? target : source
        let ownLength = (ownText as NSString).length
        let otherLength = (otherText as NSString).length
        guard offset >= 0, offset < ownLength, otherLength > 0 else {
            clear()
            return
        }

        // Tapping an already highlighted word turns the highlight off.
        let currentlyLit = side == .source ? highlight.sourceWords : highlight.targetWords
        if currentlyLit.contains(where: { $0.contains(offset) }) {
            clear()
            return
        }

        // Ignore taps on pure whitespace / punctuation with no word at that offset.
        guard let initialOwnRange = Self.wordRange(at: offset, in: ownText) else {
            clear()
            return
        }

        tapGeneration &+= 1
        let generation = tapGeneration
        staggerTask?.cancel()
        staggerTask = nil

        guard let scope = WordPairs.scope(source: source, target: target, offset: offset, on: side) else {
            cancelInFlight()
            applySingleSideFirst(ownRanges: [initialOwnRange], side: side)
            applyOpposite(pairs: WordPairs(alikeIn: source, and: target), offset: offset, side: side, source: source, target: target, ownFallback: initialOwnRange)
            return
        }

        let key = CacheKey(source: source, target: target, sourceSlice: scope.source, targetSlice: scope.target)

        // Cached AI result: instant own highlight, 0.13s stagger on opposite side.
        if let cached = cache[key] {
            cancelInFlight()
            let ownRanges = cached.group(at: offset, on: side)?[side] ?? [initialOwnRange]
            applySingleSideFirst(ownRanges: ownRanges, side: side)
            scheduleOpposite(pairs: cached, generation: generation, offset: offset, side: side, source: source, target: target, ownFallback: initialOwnRange, reduceMotion: reduceMotion)
            return
        }

        // Light up the tapped word immediately while waiting or falling back.
        applySingleSideFirst(ownRanges: [initialOwnRange], side: side)

        // No API key: compute alike fallback on the fly without caching it.
        let credentials = try? store.credentials()
        guard let credentials else {
            cancelInFlight()
            let fallback = WordPairs(alikeIn: source, and: target)
            scheduleOpposite(pairs: fallback, generation: generation, offset: offset, side: side, source: source, target: target, ownFallback: initialOwnRange, reduceMotion: reduceMotion)
            return
        }

        // Record the latest tap so an in-flight request for the same slice will light THIS word.
        pendingTap = PendingTap(
            generation: generation,
            offset: offset,
            side: side,
            source: source,
            target: target,
            ownFallback: initialOwnRange,
            key: key
        )

        // Reuse the existing in-flight request if it covers the exact same text slice!
        if inFlightKey == key, inFlightTask != nil {
            isWaiting = true
            SplitStageCoordinator.shared.setPersistentGlow(true, reason: "wordPairs")
            return
        }

        // Different slice: cancel any stale request and launch a single new request.
        inFlightTask?.cancel()
        inFlightKey = key
        isWaiting = true
        SplitStageCoordinator.shared.setPersistentGlow(true, reason: "wordPairs")
        requestCount += 1

        let sourceSlice = (source as NSString).substring(with: NSRange(scope.source))
        let targetSlice = (target as NSString).substring(with: NSRange(scope.target))
        let fetch = fetcher

        inFlightTask = Task { [weak self] in
            let outcome: FetchOutcome
            do {
                let reply = try await fetch(sourceSlice, targetSlice, credentials.0, credentials.1)
                let parsed = WordPairs(reply: reply, source: sourceSlice, target: targetSlice)
                    .moved(source: scope.source.lowerBound, target: scope.target.lowerBound)
                if parsed.groups.isEmpty {
                    let alike = WordPairs(alikeIn: sourceSlice, and: targetSlice)
                        .moved(source: scope.source.lowerBound, target: scope.target.lowerBound)
                    outcome = .fallback(alike)
                } else {
                    outcome = .ai(parsed)
                }
            } catch {
                let alike = WordPairs(alikeIn: sourceSlice, and: targetSlice)
                    .moved(source: scope.source.lowerBound, target: scope.target.lowerBound)
                outcome = .fallback(alike)
            }

            guard !Task.isCancelled else { return }
            guard let self, self.inFlightKey == key else { return }
            self.inFlightTask = nil
            self.inFlightKey = nil
            self.isWaiting = false
            SplitStageCoordinator.shared.setPersistentGlow(false, reason: "wordPairs")

            let pairs: WordPairs
            switch outcome {
            case .ai(let resolved):
                self.cache[key] = resolved
                pairs = resolved
            case .fallback(let alike):
                // Do not cache failed/empty responses so the next tap can ask AI again.
                pairs = alike
            }

            guard let latest = self.pendingTap, latest.key == key, latest.generation == self.tapGeneration else { return }
            self.pendingTap = nil
            self.applyOpposite(
                pairs: pairs,
                offset: latest.offset,
                side: latest.side,
                source: latest.source,
                target: latest.target,
                ownFallback: latest.ownFallback
            )
        }
    }

    private func cancelInFlight() {
        inFlightTask?.cancel()
        inFlightTask = nil
        inFlightKey = nil
        pendingTap = nil
        isWaiting = false
        SplitStageCoordinator.shared.setPersistentGlow(false, reason: "wordPairs")
    }

    private func scheduleOpposite(
        pairs: WordPairs,
        generation: Int,
        offset: Int,
        side: WordPairs.Side,
        source: String,
        target: String,
        ownFallback: Range<Int>,
        reduceMotion: Bool
    ) {
        if reduceMotion {
            applyOpposite(pairs: pairs, offset: offset, side: side, source: source, target: target, ownFallback: ownFallback)
        } else {
            staggerTask = Task { [weak self] in
                do { try await Task.sleep(for: .milliseconds(130)) } catch { return }
                guard let self, self.tapGeneration == generation else { return }
                self.applyOpposite(pairs: pairs, offset: offset, side: side, source: source, target: target, ownFallback: ownFallback)
            }
        }
    }

    private func applySingleSideFirst(ownRanges: [Range<Int>], side: WordPairs.Side) {
        var next = Highlight()
        if side == .source {
            next.sourceWords = ownRanges
        } else {
            next.targetWords = ownRanges
        }
        highlight = next
    }

    private func applyOpposite(
        pairs: WordPairs,
        offset: Int,
        side: WordPairs.Side,
        source: String,
        target: String,
        ownFallback: Range<Int>
    ) {
        var next = Highlight()
        if let group = pairs.group(at: offset, on: side) {
            next.sourceWords = group.source
            next.targetWords = group.target
        } else {
            if side == .source {
                next.sourceWords = [ownFallback]
                next.targetSentence = Self.partnerSentence(at: offset, in: source, opposite: target)
            } else {
                next.targetWords = [ownFallback]
                next.sourceSentence = Self.partnerSentence(at: offset, in: target, opposite: source)
            }
        }
        highlight = next
    }

    /// Finds the word containing UTF-16 `offset`, returning nil for pure punctuation / whitespace.
    static func wordRange(at offset: Int, in text: String) -> Range<Int>? {
        let ns = text as NSString
        guard offset >= 0, offset < ns.length else { return nil }
        let words = WordPairs.words(in: text)
        if let hit = words.first(where: { $0.contains(offset) }) {
            return hit
        }
        if let scalar = Unicode.Scalar(ns.character(at: offset)),
           CharacterSet.alphanumerics.contains(scalar) || scalar.properties.isIdeographic {
            return offset..<(offset + 1)
        }
        return nil
    }

    /// Returns the partner sentence range in `opposite` corresponding to the sentence containing `offset` in `own`.
    static func partnerSentence(at offset: Int, in own: String, opposite: String) -> Range<Int>? {
        let ownSentences = WordPairs.sentences(in: own)
        let otherSentences = WordPairs.sentences(in: opposite)
        guard !ownSentences.isEmpty, !otherSentences.isEmpty else {
            let len = (opposite as NSString).length
            return len > 0 ? 0..<len : nil
        }
        let index = ownSentences.firstIndex(where: { $0.contains(offset) })
            ?? ownSentences.indices.min(by: { abs(ownSentences[$0].lowerBound - offset) < abs(ownSentences[$1].lowerBound - offset) })
            ?? 0
        guard let partnerIndex = WordPairs.partner(of: index, among: ownSentences.count, in: otherSentences.count) else {
            return otherSentences.first
        }
        return otherSentences[partnerIndex]
    }

    /// Extracts the full sentence containing UTF-16 `range` (for passing context to 词条页).
    static func sentence(containing range: NSRange, in text: String) -> String? {
        let sentences = WordPairs.sentences(in: text)
        let ns = text as NSString
        if let hit = sentences.first(where: { $0.contains(range.location) }) {
            let trimmed = ns.substring(with: NSRange(hit)).trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
