import Foundation

@main
struct XThreadContract {
    struct Failure: Error, CustomStringConvertible {
        let description: String
    }

    static func expect(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        if !condition() { throw Failure(description: message) }
    }

    static func expectSingle(_ text: String, _ label: String) throws {
        let parts = XThread.parts(for: text)
        try expect(parts.count == 1 && parts[0].utf8.elementsEqual(text.utf8),
                   "\(label) should be returned as one unmodified part.")
    }

    static func graphemeBytes(_ text: String) -> [[UInt8]] {
        Array(text).filter { !$0.isWhitespace }.map { Array(String($0).utf8) }
    }

    @discardableResult
    static func expectNumbered(_ text: String, _ label: String) throws -> [String] {
        let parts = XThread.parts(for: text)
        try expect(parts.count > 1, "\(label) should have multiple parts.")
        var bodies: [String] = []
        for (index, part) in parts.enumerated() {
            let prefix = "\(index + 1)/\(parts.count) "
            try expect(part.hasPrefix(prefix), "\(label) has an incorrect prefix on part \(index + 1).")
            try expect(XThread.weight(of: part) <= 280, "\(label) exceeds X's limit on part \(index + 1).")
            let body = String(part.dropFirst(prefix.count))
            let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
            try expect(!trimmed.isEmpty,
                       "\(label) has an empty post at part \(index + 1).")
            try expect(body == trimmed, "\(label) retained whitespace at the edge of part \(index + 1).")
            bodies.append(body)
        }
        // Compare each part's characters separately so a split inside an emoji fails,
        // even when joining the pieces would assemble the original emoji again.
        try expect(bodies.flatMap(graphemeBytes) == graphemeBytes(text),
                   "\(label) lost, duplicated, reordered or split a non-whitespace grapheme.")
        return bodies
    }

    static func fixtureDraft(body: String, source: String) -> Draft {
        Draft(id: "thread-fixture", profileID: "profile-fixture", title: "A long draft",
              body: body, sourceURL: source, imageURL: nil, status: .ready,
              createdAt: "2026-12-23T10:00:00Z", updatedAt: "2026-12-23T10:00:00Z")
    }

    static func testWeightsAndBoundaries() throws {
        let url = "https://example.com/research/" + String(repeating: "topic-2026/", count: 60) + "?item=42"
        let weights: [(String, Int)] = [
            ("Hello, world!", 13),
            ("東京서울中文", 12),
            ("café", 4),
            ("cafe\u{0301}", 4),
            ("👾", 2),
            ("🙋🏽", 2),
            ("👨‍🎤", 2),
            ("👨‍👩‍👧‍👦", 2),
            ("🇮🇳", 2),
            ("A👋B", 4),
            ("example.com", 23),
            ("https://example.com", 23),
            (url, 23),
            ("Read https://example.com/path.", 29)
        ]
        for (value, wanted) in weights {
            try expect(XThread.weight(of: value) == wanted, "Incorrect weight \(XThread.weight(of: value)) for \(value). Expected \(wanted).")
        }

        try expectSingle("", "Empty text")
        try expectSingle("  Short draft.\n\n", "Original formatting")
        try expectSingle(String(repeating: "a", count: 280), "280 ASCII characters")
        try expectNumbered(String(repeating: "a", count: 281), "281 ASCII characters")
        try expectSingle(String(repeating: "漢", count: 140), "140 CJK characters")
        try expectNumbered(String(repeating: "漢", count: 141), "141 CJK characters")
        try expectSingle(String(repeating: "🙋🏽", count: 140), "140 emoji")
        try expectNumbered(String(repeating: "🙋🏽", count: 141), "141 emoji")
        try expectSingle(String(repeating: "x", count: 256) + " " + url, "280 after URL shortening")
        try expectNumbered(String(repeating: "x", count: 257) + " " + url, "281 after URL shortening")
    }

    static func testLongDraftsAndSources() throws {
        let source = "https://example.org/research/" + String(repeating: "detail-section/", count: 45) + "?id=a%2Bb"
        let reference = "https://example.net/articles/agent"
        let body = """
            AI agents are increasingly useful for long-running software tasks. They need a clear objective, reliable tools and a way to check the work before they hand it back.

            Start with a reproducible example and isolate the inputs that matter. A good integration keeps credentials away from untrusted content and recovers safely from transient failures.

            Important distinctions for builders:
            • Tool results can be incomplete, especially when a request times out.
            • Keep durable state so a retry cannot repeat an irreversible action.
            • Test with realistic inputs, including Unicode and source links.

            இந்தியாவில் உள்ள அணிகள் கூட இந்த அணுகுமுறையைப் பயன்படுத்தலாம். 👨‍👩‍👧‍👦
            Ask what the system did, what it verified, and what still needs a decision. \(reference)
            """
        let draft = fixtureDraft(body: body, source: source)
        let parts = try expectNumbered(draft.shareText, "Multi-paragraph draft with source")
        try expect(parts.filter { $0.contains(source) }.count == 1, "Source URL must stay intact in one part.")
        try expect(parts.filter { $0.contains(reference) }.count == 1, "An inline reference must stay intact in one part.")
        try expect(parts.map { $0.components(separatedBy: source).count - 1 }.reduce(0, +) == 1,
                   "Source URL should appear exactly once.")

        let alreadyCited = fixtureDraft(body: body + "\n\n" + source, source: source)
        try expect(alreadyCited.shareText == draft.shareText, "A source already present in the draft should not be appended again.")
        let existingParts = try expectNumbered(alreadyCited.shareText, "Draft that already contains its source")
        try expect(existingParts.filter { $0.contains(source) }.count == 1, "Existing source URL must stay intact.")

        let emojiAndCombiningMarks = String(repeating: "A👨‍👩‍👧‍👦B🙋🏽C🇮🇳De\u{0301}", count: 105)
        try expectNumbered(emojiAndCombiningMarks, "Unspaced emoji and decomposed Unicode")
        let paragraph = String(repeating: "Engine checks are useful. ", count: 9)
        let nextParagraph = String(repeating: "Later check the output. ", count: 8)
        let paragraphParts = try expectNumbered(paragraph + "\n\n" + nextParagraph, "Natural paragraph break")
        try expect(paragraphParts.first?.trimmingCharacters(in: .whitespacesAndNewlines) ==
                   paragraph.trimmingCharacters(in: .whitespacesAndNewlines),
                   "A paragraph ending near the post limit should form a natural split.")
        let intro = "Short introduction.\n\nA second short paragraph.\n\n"
        let introParts = try expectNumbered(intro + String(repeating: "b", count: 370), "Internal paragraph formatting")
        try expect(introParts.first?.hasPrefix(intro) == true, "Paragraph breaks inside the same post should stay intact.")
        let padded = String(repeating: " ", count: 290) + String(repeating: "s", count: 560) + String(repeating: "\n", count: 350)
        try expectNumbered(padded, "Long draft with padding")
        try expect(XThread.parts(for: String(repeating: " ", count: 600)).count <= 1,
                   "Whitespace alone should not produce a numbered thread.")
        let manyParts = try expectNumbered(String(repeating: "abcdefghijklmnopqrstuvwxyz", count: 125),
                                           "Long unspaced text with double-digit numbering")
        try expect(manyParts.count >= 10, "Double-digit numbering needs at least ten parts.")
        let digitBoundary = try expectNumbered(String(repeating: "n", count: 9 * 276 + 1),
                                              "Post count crossing from nine to ten")
        try expect(digitBoundary.count >= 10, "A tenth post is needed when nine numbered posts are full.")
    }

    static func testComposerAndReplyLinks() throws {
        let validPostLinks: [(String, String)] = [
            ("https://x.com/i/status/123", "123"),
            ("https://x.com/name/status/123?s=20", "123"),
            ("https://twitter.com/name/status/1876543210987654321", "1876543210987654321"),
            ("https://www.twitter.com/name/status/456?s=21", "456")
        ]
        for (url, id) in validPostLinks {
            try expect(Draft.xPostID(from: url) == id, "Could not extract the numeric post ID from \(url).")
        }
        let invalidPostLinks = [
            "https://example.com/name/status/123",
            "https://x.com.example.org/name/status/123",
            "https://x.com@evil.example/name/status/123",
            "http://x.com/name/status/123",
            "https://x.com/name/status/abc",
            "https://x.com/name/status/123abc",
            "https://x.com/name/status/-123",
            "https://x.com/name/status/0",
            "https://x.com/name/status/18446744073709551616",
            "https://x.com/name/status/１２３",
            "https://x.com/name/status/"
        ]
        for url in invalidPostLinks {
            try expect(Draft.xPostID(from: url) == nil, "Accepted an invalid post link \(url).")
        }

        let draft = fixtureDraft(body: "Original C++ draft text.", source: "https://example.org/source")
        guard let legacyComposer = draft.xComposer, let oldParts = URLComponents(url: legacyComposer, resolvingAgainstBaseURL: false) else {
            throw Failure(description: "Existing draft compose action returned no URL.")
        }
        try expect(oldParts.queryItems?.first { $0.name == "text" }?.value == draft.body, "Legacy composer should preserve the original body.")
        try expect(oldParts.queryItems?.first { $0.name == "url" }?.value == draft.sourceURL, "Legacy composer should preserve the source URL.")

        let selected = "2/3 C++ is useful. Use 2+2 & 100%."
        let id = Draft.xPostID(from: validPostLinks[0].0)
        guard let reply = Draft.xComposer(text: selected, replyingTo: id),
              let parts = URLComponents(url: reply, resolvingAgainstBaseURL: false) else {
            throw Failure(description: "Selected thread reply returned no composer URL.")
        }
        try expect(parts.scheme == "https" && parts.host == "x.com" && parts.path == "/intent/tweet",
                   "Selected reply should open X's post composer.")
        try expect(parts.queryItems?.first { $0.name == "text" }?.value == selected,
                   "Selected reply should contain exactly the chosen part.")
        try expect(parts.queryItems?.first { $0.name == "in_reply_to" }?.value == "123",
                   "Selected reply should reference the preceding post ID.")
        try expect(Set(parts.queryItems?.map(\.name) ?? []) == Set(["text", "in_reply_to"]),
                   "Selected reply should not append another source URL or other query fields.")
        try expect(parts.percentEncodedQuery?.contains("%2B") == true && parts.percentEncodedQuery?.contains("+") == false,
                   "Literal plus signs must be encoded for form-style query parsers.")

        guard let newPost = Draft.xComposer(text: selected),
              let newParts = URLComponents(url: newPost, resolvingAgainstBaseURL: false) else {
            throw Failure(description: "The first thread post returned no composer URL.")
        }
        try expect(newParts.queryItems == [URLQueryItem(name: "text", value: selected)],
                   "Unreplied composer should use only the selected part.")
    }

    static func main() throws {
        try testWeightsAndBoundaries()
        try testLongDraftsAndSources()
        try testComposerAndReplyLinks()
        print("X thread and composer contracts passed.")
    }
}
