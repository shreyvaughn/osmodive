import Foundation

/// Tells the owner's words from OsmoDive's own voice when the microphone hears both.
/// Echo cancelling does this in the sound, but it fails with some microphones, such as virtual ones, and macOS does not say so.
/// OsmoDive knows what it is saying, so the words tell: a run of them in the same order is the echo, and what is left is the owner.
public enum OwnVoice {
    /// The owner's words, as heard. Nil when there is only the echo, or too little else to be sure.
    /// `spoken` is what was said out loud around the time of these words.
    public static func rest(_ heard: String, spoken: String, words list: Spoken = .current) -> String? {
        let h = tokens(heard), s = tokens(spoken).map(\.key)
        guard !h.isEmpty else { return nil }
        guard !s.isEmpty else { return heard }
        // One word can be the owner's answer, or a piece of the echo that was heard badly. "Para" also means "to", so a word it is saying itself decides nothing.
        func decides(_ r: Range<Int>) -> Bool {
            let key = h[r].map(\.key).joined(separator: " ")
            // "No" is also an ordinary word in some languages, such as "in the" in Portuguese.
            return (key != "no" || list.stops == Spoken.language("en").stops) && !(" " + s.joined(separator: " ") + " ").contains(" " + key + " ") && (list.stops.contains(key) || list.refusals.contains(key) || list.approvals.contains(key))
        }
        let at = align(h.map(\.key), s), echo = runs(at, count: h.count)
        /// A voice from across the room is heard badly: "Abri o Notas" comes back as "Abreu no altar". The letters still show where it came from.
        let letters = Array(s.joined())
        func strange(_ r: Range<Int>) -> Bool { distance(Array(h[r].map(\.key).joined()), in: letters) > 0.45 }
        if echo.isEmpty { return strange(0..<h.count) || decides(0..<h.count) ? heard : nil }
        if let word = between(at.indices.filter { at[$0] != nil }.map { $0..<($0 + 1) }, h.count).first(where: decides) { return text(heard, h, word) }
        // A word or two between the echoes is the echo misheard.
        let own = between(echo, h.count).filter { $0.count > 2 && strange($0) }
        // "Eighty nine euros" is how a voice reads "€89", so a line with digits needs more of the owner's words.
        guard let first = own.first, var last = own.last, own.contains(where: { $0.count > 3 }) || !spoken.contains(where: \.isNumber) else { return nil }
        // The owner may use the same words: "please open the last one". Its voice stops when the owner talks, so only a long run after that is echo.
        if let tail = echo.last, tail.lowerBound == last.upperBound, tail.count <= 4 { last = last.lowerBound..<tail.upperBound }
        return text(heard, h, first.lowerBound..<last.upperBound)
    }

    /// How far a piece is from the closest part of the line, letter by letter. 0 is the same, 1 is nothing alike.
    static func distance(_ piece: [Character], in line: [Character]) -> Double {
        guard !piece.isEmpty else { return 0 }
        var row = [Int](repeating: 0, count: line.count + 1)
        for i in piece.indices {
            var corner = row[0]; row[0] = i + 1
            for j in line.indices { let up = row[j + 1]; row[j + 1] = piece[i] == line[j] ? corner : min(corner, up, row[j]) + 1; corner = up }
        }
        return Double(row.min()!) / Double(piece.count)
    }

    /// Two reads in a row agree on three words of the owner's, or on all of them. A badly heard echo changes with every read.
    public static func steady(_ a: String, _ b: String) -> Bool {
        let x = tokens(a).map(\.key), y = tokens(b).map(\.key)
        guard !x.isEmpty, !y.isEmpty else { return false }
        return x == y || x.count > 2 && (0...(x.count - 3)).contains { i in y.count > 2 && (0...(y.count - 3)).contains { x[i..<(i + 3)] == y[$0..<($0 + 3)] } }
    }

    /// What is left around `parts`.
    private static func between(_ parts: [Range<Int>], _ count: Int) -> [Range<Int>] {
        var out: [Range<Int>] = [], from = 0
        for r in parts + [count..<count] { if r.lowerBound > from { out.append(from..<r.lowerBound) }; from = r.upperBound }
        return out
    }

    private typealias Token = (key: String, raw: Range<String.Index>)

    /// The words as they were written, with the mark that ends the sentence.
    private static func text(_ heard: String, _ h: [Token], _ r: Range<Int>) -> String {
        let end = r.upperBound == h.count ? heard.endIndex : h[r.upperBound - 1].raw.upperBound
        return heard[h[r.lowerBound].raw.lowerBound..<end].trimmingCharacters(in: .whitespaces)
    }

    private static let word = try! NSRegularExpression(pattern: #"[\p{L}\p{N}]+"#)
    private static func tokens(_ s: String) -> [Token] {
        word.matches(in: s, range: NSRange(s.startIndex..., in: s)).compactMap { Range($0.range, in: s) }.map { (Words.fold(String(s[$0])).lowercased(), $0) }
    }

    /// Words in the same order as the line, close together in both. Two are enough at either end, where the echo begins or is cut off. In the middle it takes three.
    private static func runs(_ at: [Int?], count: Int) -> [Range<Int>] {
        var out: [(range: Range<Int>, words: Int)] = [], last: (heard: Int, said: Int)?
        for i in at.indices {
            guard let said = at[i] else { continue }
            if let l = last, let run = out.last, i - l.heard <= 3, said - l.said <= 5 { out[out.count - 1] = (run.range.lowerBound..<(i + 1), run.words + 1) } else { out.append((i..<(i + 1), 1)) }
            last = (i, said)
        }
        return out.filter { $0.words >= ($0.range.lowerBound == 0 || $0.range.upperBound == count ? 2 : 3) || $0.range.count == count }.map(\.range)
    }

    /// Which spoken word each heard word is, in order. Nil for words that were not spoken. The longest piece they share comes first, then what is before and after it.
    private static func align(_ h: [String], _ s: [String]) -> [Int?] {
        let same = h.map { a in s.map { near(a, $0) } }
        var out = [Int?](repeating: nil, count: h.count), todo = [(h.indices, s.indices)]
        while let (hs, ss) = todo.popLast() {
            var best = (i: 0, j: 0, n: 0), row = [Int](repeating: 0, count: s.count + 1)
            for i in hs {
                var corner = 0
                for j in ss { let up = row[j + 1]; row[j + 1] = same[i][j] ? corner + 1 : 0; corner = up; if row[j + 1] > best.n { best = (i, j, row[j + 1]) } }
            }
            guard best.n > 0 else { continue }
            for k in 0..<best.n { out[best.i - k] = best.j - k }
            todo.append((hs.lowerBound..<(best.i - best.n + 1), ss.lowerBound..<(best.j - best.n + 1)))
            todo.append(((best.i + 1)..<hs.upperBound, (best.j + 1)..<ss.upperBound))
        }
        return out
    }

    /// The same word, or a longer one the recogniser got a letter or two wrong.
    private static func near(_ a: String, _ b: String) -> Bool {
        if a == b { return true }
        let x = Array(a), y = Array(b), most = min(x.count, y.count) / 3
        guard min(x.count, y.count) >= 4, abs(x.count - y.count) <= most else { return false }
        var row = Array(0...y.count)
        for i in x.indices {
            var corner = row[0]; row[0] = i + 1
            for j in y.indices { let up = row[j + 1]; row[j + 1] = x[i] == y[j] ? corner : min(corner, up, row[j]) + 1; corner = up }
        }
        return row[y.count] <= most
    }
}
