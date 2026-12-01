import Foundation

@main
struct ShareContract {
    struct Inbox: Decodable { let drafts: [Draft] }
    struct Payload: Encodable {
        let composer: URL
        let text: String
        let image: URL?
    }
    enum Failure: Error { case missingDraftOrComposer }

    static func main() throws {
        let data = FileHandle.standardInput.readDataToEndOfFile()
        let inbox = try JSONDecoder().decode(Inbox.self, from: data)
        guard let draft = inbox.drafts.first, let composer = draft.xComposer else {
            throw Failure.missingDraftOrComposer
        }
        let payload = Payload(composer: composer, text: draft.shareText, image: draft.image)
        FileHandle.standardOutput.write(try JSONEncoder().encode(payload))
    }
}
