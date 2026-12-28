import Foundation
import NaturalLanguage

/// Which words of a text and of its translation say the same thing, so that a
/// tap on one lights the other (3.0.0 (55)). All positions are UTF-16 offsets,
/// as text views count them.
///
/// The model copies the words from both sides and the app finds where they
/// stand. Asking it for word numbers instead went wrong: the app would have to
/// cut Japanese and Chinese into words first, and it cuts them differently.
struct WordPairs: Codable, Equatable, Sendable {
    struct Group: Codable, Equatable, Sendable {
        var source: [Range<Int>]
        var target: [Range<Int>]
    }
    var groups: [Group] = []

    enum Side: Equatable, Sendable {
        case source, target
        var other: Side { self == .source ? .target : .source }
    }

    func group(at offset: Int, on side: Side) -> Group? {
        groups.first { group in group[side].contains { $0.contains(offset) } }
    }

    /// The same pairs with their place in the whole texts, for a part of them.
    func moved(source: Int, target: Int) -> WordPairs {
        WordPairs(groups: groups.map { group in
            Group(source: group.source.map { $0.lowerBound + source..<$0.upperBound + source },
                  target: group.target.map { $0.lowerBound + target..<$0.upperBound + target })
        })
    }
}

extension WordPairs.Group {
    subscript(_ side: WordPairs.Side) -> [Range<Int>] { side == .source ? source : target }
}

// MARK: - Asking the model

extension WordPairs {
    /// No example words in here: with English ones, a Japanese text and its
    /// Chinese translation came back paired with English.
    static let instructions = """
    列出两段互译文字里词和词的对应，每行一组：左边的词=右边的词。
    等号左边照抄左边那段，等号右边照抄右边那段，一字不差，按左边的先后写。同一个词出现几次就写几次。
    一组一个意思：名词、动词、日期、时间、数量各自一组，不要整句一组。
    助词、语尾、冠词、介词不单独成组，跟着它前后的词一起写。
    对应的词不连着时用 / 隔开。没有对应的不写。只写这些行。
    """

    static func input(source: String, target: String) -> String { "左：" + source + "\n右：" + target }

    /// Reads the model's lines and finds each word in its text. A line whose
    /// words are not there, on either side, is left out.
    init(reply: String, source: String, target: String) {
        let left = TextFinder(source), right = TextFinder(target)
        var usedLeft: [Range<Int>] = [], usedRight: [Range<Int>] = []
        var groups: [Group] = []
        for line in reply.split(whereSeparator: \.isNewline) {
            let sides = line.replacingOccurrences(of: "＝", with: "=").split(separator: "=", omittingEmptySubsequences: false)
            guard sides.count == 2 else { continue }
            let words = sides.map { side in
                side.split(separator: "/").map { $0.trimmingCharacters(in: Self.trimmed) }.filter { !$0.isEmpty }
            }
            var x: [Range<Int>] = [], y: [Range<Int>] = []
            for word in words[0] { if let found = left.find(word, avoiding: usedLeft + x) { x.append(found) } }
            for word in words[1] { if let found = right.find(word, avoiding: usedRight + y) { y.append(found) } }
            // Two words with one translation join the group that already has it.
            func owner(_ parts: [String], _ finder: TextFinder, _ side: Side) -> Int? {
                for part in parts {
                    guard let found = finder.find(part, avoiding: []) else { continue }
                    if let index = groups.firstIndex(where: { $0[side].contains { $0.overlaps(found) } }) { return index }
                }
                return nil
            }
            if !x.isEmpty, y.isEmpty, let index = owner(words[1], right, .target) {
                groups[index].source += x; usedLeft += x; continue
            }
            if !y.isEmpty, x.isEmpty, let index = owner(words[0], left, .source) {
                groups[index].target += y; usedRight += y; continue
            }
            guard !x.isEmpty, !y.isEmpty else { continue }
            usedLeft += x; usedRight += y
            groups.append(Group(source: x, target: y))
        }
        self.groups = groups
    }

    private static let trimmed = CharacterSet(charactersIn: " 、。，,.\t「」“”\"")
}

/// Finds words in one text; in languages with spaces, whole words only.
private struct TextFinder {
    let text: NSString
    init(_ value: String) { text = value as NSString }

    func find(_ part: String, avoiding used: [Range<Int>], options: NSString.CompareOptions = [.literal]) -> Range<Int>? {
        var from = 0
        while from < text.length {
            let found = text.range(of: part, options: options, range: NSRange(location: from, length: text.length - from))
            guard found.location != NSNotFound, found.length > 0 else { return nil }
            let range = found.location..<NSMaxRange(found)
            let cutsBefore = range.lowerBound > 0 && isWord(range.lowerBound - 1) && isWord(range.lowerBound)
            let cutsAfter = range.upperBound < text.length && isWord(range.upperBound - 1) && isWord(range.upperBound)
            if !cutsBefore, !cutsAfter, !used.contains(where: { $0.overlaps(range) }) { return range }
            from = found.location + 1
        }
        return nil
    }

    private func isWord(_ index: Int) -> Bool {
        guard let scalar = Unicode.Scalar(text.character(at: index)) else { return false }
        // Latin, Greek, Cyrillic and digits: scripts that put spaces between words.
        return scalar.value < 0x530 && CharacterSet.alphanumerics.contains(scalar)
    }
}

// MARK: - Without the model

extension WordPairs {
    /// What can be paired by looking: numbers and dates, names left as they
    /// are, and words written with the same characters. For a phone without an
    /// AI key, or when the request fails.
    init(alikeIn source: String, and target: String) {
        let left = source as NSString
        // 図書館 stays apart, but 圖書館 and 图书馆 are the same word.
        let plain = Self.simplified(source) as NSString, other = Self.simplified(target)
        guard plain.length == left.length, (other as NSString).length == (target as NSString).length else { return }
        let finder = TextFinder(other)
        var used: [Range<Int>] = [], taken: [Range<Int>] = []
        func pair(_ range: Range<Int>) -> Bool {
            guard !taken.contains(where: { $0.overlaps(range) }) else { return false }
            let word = plain.substring(with: NSRange(range))
            guard let found = finder.find(word, avoiding: used, options: [.caseInsensitive]) else { return false }
            used.append(found); taken.append(range)
            groups.append(Group(source: [range], target: [found]))
            return true
        }
        let whole = NSRange(location: 0, length: plain.length)
        // 12月31日, 9:30, 2,900 … whole first, then the numbers in them.
        for pattern in [#"\d+(?:[.:,/\-年月日時时点分]\d+)*[年月日時时点分%％℃]?"#, #"\d+(?:[.:,]\d+)*"#] {
            guard let expression = try? NSRegularExpression(pattern: pattern) else { continue }
            for match in expression.matches(in: plain as String, range: whole) { _ = pair(match.range.lowerBound..<match.range.upperBound) }
        }
        // Match longest shared runs of 2+ ideographs first (e.g. 年末年始, 圖書館↔图书馆)
        // so NLTokenizer splitting compounds into single kanji never drops valid pairs.
        if let hanRegex = try? NSRegularExpression(pattern: #"\p{Han}{2,}"#) {
            for match in hanRegex.matches(in: plain as String, range: whole) {
                let runStart = match.range.location
                let runEnd = NSMaxRange(match.range)
                var cursor = runStart
                while cursor + 2 <= runEnd {
                    var matchedLen = 0
                    for end in stride(from: runEnd, through: cursor + 2, by: -1) {
                        if pair(cursor..<end) {
                            matchedLen = end - cursor
                            break
                        }
                    }
                    cursor += max(1, matchedLen)
                }
            }
        }
        for word in Self.words(in: source) {
            let value = plain.substring(with: NSRange(word))
            let latin = value.unicodeScalars.allSatisfy { $0.value < 0x530 }
            // One kanji alone (日, 本) turns up in other words too often to say anything.
            let han = value.unicodeScalars.allSatisfy { $0.properties.isIdeographic }
            if (latin && value.count > 1) || (han && value.count > 1) { _ = pair(word) }
        }
        groups.sort { $0.source[0].lowerBound < $1.source[0].lowerBound }
    }

    private static func simplified(_ text: String) -> String {
        text.applyingTransform(StringTransform("Hant-Hans"), reverse: false) ?? text
    }
}

// MARK: - Words and sentences

extension WordPairs {
    /// The words of a text, for taps. Japanese and Chinese are cut by the system.
    static func words(in text: String) -> [Range<Int>] {
        let tokenizer = NLTokenizer(unit: .word)
        tokenizer.string = text
        var words: [Range<Int>] = []
        tokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { range, _ in
            let place = NSRange(range, in: text)
            words.append(place.lowerBound..<place.upperBound)
            return true
        }
        return words
    }

    /// Sentences and lines. A full stop inside a number or a name ends nothing.
    static func sentences(in text: String) -> [Range<Int>] {
        let value = text as NSString
        var result: [Range<Int>] = [], start = 0
        func close(_ end: Int) {
            var from = start, to = end
            let space = CharacterSet.whitespacesAndNewlines
            func isSpace(_ index: Int) -> Bool { Unicode.Scalar(value.character(at: index)).map(space.contains) ?? false }
            while from < to, isSpace(from) { from += 1 }
            while to > from, isSpace(to - 1) { to -= 1 }
            if from < to { result.append(from..<to) }
            start = end
        }
        var index = 0
        while index < value.length {
            let unit = value.character(at: index)
            index += 1
            switch unit {
            case 0x0A, 0x0D, 0x2028, 0x2029: close(index)
            case 0x3002, 0xFF01, 0xFF1F: // 。！？
                while index < value.length, [0x300D, 0x300F, 0x201D, 0xFF09].contains(value.character(at: index)) { index += 1 }
                close(index)
            case 0x2E, 0x21, 0x3F: // . ! ?
                if index == value.length || value.character(at: index) == 0x20 || value.character(at: index) == 0x0A { close(index) }
            default: break
            }
        }
        close(value.length)
        return result
    }

    /// The sentence of the other text that stands where sentence `index` of
    /// `count` does: the same number when there are as many, else as far along.
    static func partner(of index: Int, among count: Int, in other: Int) -> Int? {
        guard count > 0, other > 0, index < count else { return nil }
        if count == other { return index }
        return min(other - 1, Int((Double(index) * Double(other - 1) / Double(max(1, count - 1))).rounded()))
    }

    /// The part of both texts one question to the model is about. A short text
    /// is asked about once, whole; of a long one only the line or the sentences
    /// around the tap, so that one tap never costs more than a short text.
    static func scope(source: String, target: String, offset: Int, on side: Side, limit: Int = 500) -> (source: Range<Int>, target: Range<Int>)? {
        let whole = (0..<(source as NSString).length, 0..<(target as NSString).length)
        guard !whole.0.isEmpty, !whole.1.isEmpty else { return nil }
        if whole.0.count <= limit, whole.1.count <= limit { return whole }
        let lines = (Self.lines(in: source), Self.lines(in: target))
        if lines.0.count == lines.1.count, lines.0.count > 1 {
            let own = side == .source ? lines.0 : lines.1
            if let index = own.firstIndex(where: { $0.lowerBound <= offset && offset < $0.upperBound }),
               lines.0[index].count <= limit, lines.1[index].count <= limit { return (lines.0[index], lines.1[index]) }
        }
        let sentences = (Self.sentences(in: source), Self.sentences(in: target))
        let own = side == .source ? sentences.0 : sentences.1, other = side == .source ? sentences.1 : sentences.0
        guard let index = own.firstIndex(where: { $0.lowerBound <= offset && offset < $0.upperBound }),
              let match = partner(of: index, among: own.count, in: other.count) else { return nil }
        // With as many sentences on both sides they answer one another; if not, the neighbours come along.
        let around = own.count == other.count ? 0 : 1
        let from = max(0, match - around), to = min(other.count - 1, match + around)
        var opposite = other[from].lowerBound..<other[to].upperBound
        if opposite.count > limit { opposite = other[match] }
        guard own[index].count <= limit, opposite.count <= limit else { return nil }
        return side == .source ? (own[index], opposite) : (opposite, own[index])
    }

    private static func lines(in text: String) -> [Range<Int>] {
        let value = text as NSString
        var lines: [Range<Int>] = []
        value.enumerateSubstrings(in: NSRange(location: 0, length: value.length), options: [.byLines, .substringNotRequired]) { _, range, _, _ in
            let line = value.substring(with: range)
            if !line.trimmingCharacters(in: .whitespaces).isEmpty { lines.append(range.lowerBound..<range.upperBound) }
        }
        return lines
    }
}
