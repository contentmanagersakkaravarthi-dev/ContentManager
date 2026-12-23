import Foundation

enum XThread {
    private static let limit = 280
    private static let linkDetector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

    private enum Boundary: Int {
        case none, word, sentence, paragraph

        var minimumFill: Int {
            switch self {
            case .none: 101
            case .word: 85
            case .sentence: 75
            case .paragraph: 65
            }
        }
    }

    private struct Unit {
        let end: String.Index
        let weight: Int
        let boundary: Boundary
        let whitespace: Bool
    }

    static func parts(for text: String) -> [String] {
        let units = units(in: text)
        if units.reduce(0, { $0 + $1.weight }) <= limit { return [text] }
        if let first = units.firstIndex(where: { !$0.whitespace }),
           let last = units.lastIndex(where: { !$0.whitespace }),
           units[first...last].reduce(0, { $0 + $1.weight }) <= limit {
            let lower = first == 0 ? text.startIndex : units[first - 1].end
            let body = String(text[lower..<units[last].end])
            if weight(of: body) <= limit { return [body] }
        }

        // Recalculate when the denominator gains digits. The part number also changes
        // the available space as it grows (9/10 and 10/10 use different capacities).
        var denominatorDigits = 1
        while denominatorDigits <= String(units.count).count {
            guard let bodies = split(text, units: units, denominatorDigits: denominatorDigits) else {
                // An indivisible oversized grapheme cannot be represented in an X thread.
                // Keep the complete original available to the caller instead of dropping it.
                return [text]
            }
            if bodies.isEmpty { return [text] }
            if bodies.count == 1 { return bodies }
            let requiredDigits = String(bodies.count).count
            if requiredDigits <= denominatorDigits {
                return bodies.enumerated().map { index, body in "\(index + 1)/\(bodies.count) " + body }
            }
            denominatorDigits = requiredDigits
        }
        return [text]
    }

    static func weight(of text: String) -> Int {
        units(in: text).reduce(0) { $0 + $1.weight }
    }

    private static func split(_ text: String, units: [Unit], denominatorDigits: Int) -> [String]? {
        var bodies: [String] = []
        var start = 0
        let totalPlaceholder = String(repeating: "9", count: denominatorDigits)

        while start < units.count {
            while start < units.count && units[start].whitespace { start += 1 }
            if start == units.count { break }
            let prefix = "\(bodies.count + 1)/\(totalPlaceholder) "
            let capacity = limit - prefix.count
            var used = 0
            var end = start
            var preferredEnd = start
            var preferredBoundary = Boundary.none
            var lastWhitespace = start
            while end < units.count && used + units[end].weight <= capacity {
                used += units[end].weight
                let boundary = units[end].boundary
                end += 1
                if units[end - 1].whitespace { lastWhitespace = end }
                if boundary.rawValue >= preferredBoundary.rawValue && used * 100 >= capacity * boundary.minimumFill {
                    preferredEnd = end
                    preferredBoundary = boundary
                }
            }
            if end < units.count {
                if preferredEnd > start {
                    end = preferredEnd
                } else if lastWhitespace > start && lastWhitespace < end && !units[end].whitespace {
                    // Even an earlier word boundary is preferable to breaking a word
                    // that would fit intact in the next post.
                    let nextCapacity = limit - "\(bodies.count + 2)/\(totalPlaceholder) ".count
                    var wordEnd = lastWhitespace
                    var wordWeight = 0
                    while wordEnd < units.count && !units[wordEnd].whitespace && wordWeight <= nextCapacity {
                        wordWeight += units[wordEnd].weight
                        wordEnd += 1
                    }
                    if wordWeight <= nextCapacity { end = lastWhitespace }
                }
            }

            let lower = start == 0 ? text.startIndex : units[start - 1].end
            // Detected URLs can change at the new text boundaries. Validate the actual
            // composed post before accepting the cut, keeping every unit intact.
            while end > start {
                var trimmedEnd = end
                while trimmedEnd > start && units[trimmedEnd - 1].whitespace { trimmedEnd -= 1 }
                if trimmedEnd > start {
                    let body = String(text[lower..<units[trimmedEnd - 1].end])
                    if weight(of: prefix + body) <= limit {
                        bodies.append(body)
                        break
                    }
                }
                end = trimmedEnd - 1
            }
            guard end > start else { return nil }
            start = end
        }
        return bodies
    }

    private static func units(in text: String) -> [Unit] {
        let links = linkRanges(in: text)
        var units: [Unit] = []
        var index = text.startIndex
        var sentenceFinished = false

        while index < text.endIndex {
            if let end = links[index] {
                units.append(Unit(end: end, weight: 23, boundary: .none, whitespace: false))
                index = end
                sentenceFinished = false
                continue
            }

            let character = text[index]
            index = text.index(after: index)
            let boundary: Boundary
            if character.isNewline {
                boundary = .paragraph
            } else if character.isWhitespace {
                boundary = sentenceFinished ? .sentence : .word
            } else {
                sentenceFinished = ".!?…。！？".contains(character) ||
                    (sentenceFinished && "\"'”’»›)]}」』】）".contains(character))
                let followedBySpace = index == text.endIndex || text[index].isWhitespace
                boundary = sentenceFinished && (followedBySpace || "。！？".contains(character)) ? .sentence : .none
            }
            units.append(Unit(end: index, weight: characterWeight(character), boundary: boundary,
                              whitespace: character.isWhitespace))
        }
        return units
    }

    private static func linkRanges(in text: String) -> [String.Index: String.Index] {
        guard let linkDetector else { return [:] }
        let matches = linkDetector.matches(in: text, range: NSRange(text.startIndex..., in: text))
        if matches.isEmpty { return [:] }
        var boundaries = Set(text.indices)
        boundaries.insert(text.endIndex)
        var ranges: [String.Index: String.Index] = [:]
        for match in matches {
            guard let url = match.url, let scheme = url.scheme?.lowercased(),
                  scheme == "http" || scheme == "https", url.host?.isEmpty == false,
                  let range = Range(match.range, in: text), !range.isEmpty,
                  boundaries.contains(range.lowerBound), boundaries.contains(range.upperBound) else { continue }
            ranges[range.lowerBound] = range.upperBound
        }
        return ranges
    }

    private static func characterWeight(_ character: Character) -> Int {
        if character.asciiValue != nil && character.unicodeScalars.count == 1 { return 1 }
        let scalars = String(character).precomposedStringWithCanonicalMapping.unicodeScalars
        if isEmojiSequence(scalars) { return 2 }

        // X's v3 weighted character ranges, after NFC normalization.
        return scalars.reduce(0) { total, scalar in
            switch scalar.value {
            case 0...4351, 8192...8205, 8208...8223, 8242...8247: total + 1
            default: total + 2
            }
        }
    }

    private static func isEmojiSequence(_ scalars: String.UnicodeScalarView) -> Bool {
        // Recognize keycaps, flags, presentation selectors, skin tones and joined emoji.
        // Limit the shape check to ordinary emoji sequences, not arbitrary combining text.
        guard let first = scalars.first, first.properties.isEmoji, scalars.count <= 16 else { return false }
        if scalars.count == 1 { return first.properties.isEmojiPresentation }

        if scalars.last?.value == 0x20E3, first.value == 35 || first.value == 42 || (48...57).contains(first.value) {
            return scalars.count == 2 || (scalars.count == 3 && scalars.dropFirst().first?.value == 0xFE0F)
        }
        if scalars.count == 2 && scalars.allSatisfy({ (0x1F1E6...0x1F1FF).contains($0.value) }) {
            return true
        }
        if first.value == 0x1F3F4, scalars.last?.value == 0xE007F {
            return scalars.dropFirst().dropLast().allSatisfy { (0xE0061...0xE007A).contains($0.value) }
        }

        let components = scalars.split(omittingEmptySubsequences: false) { $0.value == 0x200D }
        return components.allSatisfy { component in
            guard let base = component.first, base.value > 127, base.properties.isEmoji,
                  !base.properties.isEmojiModifier else { return false }
            var suffix = component.dropFirst()
            if suffix.first?.value == 0xFE0F { suffix = suffix.dropFirst() }
            if suffix.first?.properties.isEmojiModifier == true && base.properties.isEmojiModifierBase {
                suffix = suffix.dropFirst()
            }
            return suffix.isEmpty
        }
    }
}
