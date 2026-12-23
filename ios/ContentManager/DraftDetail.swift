import SwiftUI
import ImageIO
import Photos
import UIKit

private struct SharePayload: Identifiable {
    let id = UUID()
    let items: [Any]
    let actions: [UIActivity]

    init(text: String, image: UIImage? = nil, actions: [UIActivity] = []) {
        items = image.map { [$0, text] } ?? [text]
        self.actions = actions
    }
}

struct ShareResult {
    let activity: UIActivity.ActivityType?
    let completed: Bool
    let failed: Bool

    static let cancelled = ShareResult(activity: nil, completed: false, failed: false)

    func shouldMarkShared(_ draft: Draft, profile: ContentProfile?) -> Bool {
        guard completed, !failed, draft.status == .ready, profile?.isX == true else { return false }
        // UIKit's built-in posting activity and the exact Twitter share extension identifier.
        return activity == .postToTwitter || activity?.rawValue == "com.atebits.Tweetie2.ShareExtension"
    }
}

// Present the activity controller as a UIKit modal. Embedding it in a SwiftUI
// sheet can produce a second presentation on newer iOS versions.
private struct SharePresenter: UIViewControllerRepresentable {
    @Binding var payload: SharePayload?
    var onFinish: (ShareResult) -> Void = { _ in }

    final class Host: UIViewController, UIAdaptivePresentationControllerDelegate {
        private var showing: UUID?
        private var onFinish: ((ShareResult) -> Void)?

        func show(_ prepared: SharePayload, onFinish: @escaping (ShareResult) -> Void) {
            guard showing == nil, viewIfLoaded?.window != nil else { return }
            showing = prepared.id
            self.onFinish = onFinish
            let controller = UIActivityViewController(activityItems: prepared.items, applicationActivities: prepared.actions)
            controller.modalPresentationStyle = .pageSheet
            if let sheet = controller.sheetPresentationController {
                sheet.detents = [.medium(), .large()]
                sheet.selectedDetentIdentifier = .medium
                sheet.prefersGrabberVisible = true
            }
            controller.presentationController?.delegate = self
            controller.completionWithItemsHandler = { [weak self] activity, completed, _, error in
                let result = ShareResult(activity: activity, completed: completed, failed: error != nil)
                DispatchQueue.main.async { self?.finish(result) }
            }
            present(controller, animated: true)
        }

        func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
            finish(.cancelled)
        }

        private func finish(_ result: ShareResult) {
            guard showing != nil else { return }
            showing = nil
            let callback = onFinish
            onFinish = nil
            callback?(result)
        }
    }

    func makeUIViewController(context: Context) -> Host {
        let host = Host()
        host.view.backgroundColor = .clear
        return host
    }

    func updateUIViewController(_ host: Host, context: Context) {
        guard let prepared = payload else { return }
        host.show(prepared) { result in
            payload = nil
            onFinish(result)
        }
    }
}

enum DraftSharing {
    @MainActor static func openX(_ composer: URL?, completion: @escaping (Bool) -> Void) {
        guard let url = composer else {
            completion(false)
            return
        }
        UIApplication.shared.open(url, options: [.universalLinksOnly: true]) { opened in
            if opened { completion(true) }
            else { UIApplication.shared.open(url, options: [:], completionHandler: completion) }
        }
    }

    static func includesImage(_ draft: Draft, example: Bool) -> Bool {
        draft.imageURL != nil || (example && draft.id == "example-1")
    }

    @MainActor static func saveImageToPhotos(_ image: UIImage) async throws {
        var access = PHPhotoLibrary.authorizationStatus(for: .addOnly)
        if access == .notDetermined {
            access = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        }
        guard access == .authorized || access == .limited else { throw PhotoSaveError.accessDenied }
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetChangeRequest.creationRequestForAsset(from: image)
        }
    }

    @MainActor static func loadImage(_ draft: Draft, store: ContentStore) async throws -> UIImage {
        if store.isExample && draft.id == "example-1" {
            guard let image = UIImage(named: "ModelCardExample") else { throw AppError.attachment }
            return image
        }
        guard let url = draft.image else { throw AppError.attachment }
        return try await store.loadImage(url)
    }
}

private enum PhotoSaveError: Error {
    case accessDenied
}

private final class MarkDraftSharedActivity: UIActivity {
    override var activityType: UIActivity.ActivityType? {
        UIActivity.ActivityType("ContentManager.MarkShared")
    }

    override var activityTitle: String? { "Mark as shared" }
    override var activityImage: UIImage? { UIImage(systemName: "checkmark.circle") }

    override func canPerform(withActivityItems activityItems: [Any]) -> Bool { !activityItems.isEmpty }

    override func perform() { activityDidFinish(true) }
}

extension View {
    func draftShareFlow(draft: Binding<Draft?>, profile: ContentProfile) -> some View {
        modifier(ProfileDraftShare(draft: draft, profile: profile))
    }
}

private struct ProfileDraftShare: ViewModifier {
    private enum Prompt {
        case attachment(Draft)
        case markShared(Draft)
        case failed(String)

        var title: String {
            switch self {
            case .attachment: "Image unavailable"
            case .markShared: "Mark draft as shared?"
            case .failed: "Couldn’t complete the action"
            }
        }
    }

    @Binding var draft: Draft?
    let profile: ContentProfile
    @EnvironmentObject private var store: ContentStore
    @State private var preparing: Draft?
    @State private var sharing: Draft?
    @State private var payload: SharePayload?
    @State private var prompt: Prompt?
    @State private var changingStatus = false

    func body(content: Content) -> some View {
        content
            .background(SharePresenter(payload: $payload, onFinish: finish).frame(width: 0, height: 0))
            .overlay(alignment: .bottom) {
                if preparing != nil {
                    HStack(spacing: 16) {
                        ProgressView("Preparing share…")
                        Button("Cancel") { preparing = nil }
                    }
                    .padding(16).background(Ink.paper, in: RoundedRectangle(cornerRadius: 14))
                    .padding()
                }
            }
            .onChange(of: draft) {
                guard let requested = draft else { return }
                draft = nil
                guard preparing == nil, sharing == nil, prompt == nil, !changingStatus else { return }
                prepare(requested)
            }
            .task(id: preparing?.id) {
                guard let draft = preparing else { return }
                do {
                    let image = try await DraftSharing.loadImage(draft, store: store)
                    try Task.checkCancellation()
                    present(draft, image: image)
                } catch {
                    guard !Task.isCancelled else { return }
                    prompt = .attachment(draft)
                }
                preparing = nil
            }
            .alert(prompt?.title ?? "", isPresented: Binding(get: { prompt != nil },
                                                              set: { if !$0 { prompt = nil } }), presenting: prompt) { prompt in
                switch prompt {
                case .attachment(let draft):
                    Button("Retry") { prepare(draft) }
                    Button("Share text only") { present(draft) }
                    Button("Cancel", role: .cancel) {}
                case .markShared(let draft):
                    Button("Mark as shared") { Task { await markShared(draft) } }
                        .accessibilityIdentifier("profile.confirm-shared")
                    Button("Keep Ready", role: .cancel) {}
                case .failed:
                    Button("OK", role: .cancel) {}
                }
            } message: { prompt in
                switch prompt {
                case .attachment: Text("Retry the image or share the post text and source link.")
                case .markShared: Text("Confirm that you finished posting this draft in the destination app.")
                case .failed(let message): Text(message)
                }
            }
    }

    private func prepare(_ draft: Draft) {
        if DraftSharing.includesImage(draft, example: store.isExample) {
            preparing = draft
        } else {
            present(draft)
        }
    }

    private func present(_ draft: Draft, image: UIImage? = nil) {
        let actions = draft.status == .ready ? [MarkDraftSharedActivity()] : []
        sharing = draft
        payload = SharePayload(text: draft.shareText, image: image, actions: actions)
    }

    private func finish(_ result: ShareResult) {
        guard let draft = sharing else { return }
        sharing = nil
        if result.failed {
            prompt = .failed("The destination couldn’t be opened. Try sharing again or choose another app.")
            return
        }
        if result.shouldMarkShared(draft, profile: profile) {
            Task { await markShared(draft, afterSharing: true) }
            return
        }
        guard draft.status == .ready, result.completed, let activity = result.activity,
              ![.copyToPasteboard, .saveToCameraRoll, .print, .addToReadingList, .assignToContact].contains(activity) else { return }
        prompt = .markShared(draft)
    }

    @MainActor private func markShared(_ draft: Draft, afterSharing: Bool = false) async {
        guard !changingStatus else { return }
        changingStatus = true
        defer { changingStatus = false }
        do { try await store.setStatus(.shared, for: draft, afterSharing: afterSharing) }
        catch { prompt = .failed(error.localizedDescription) }
    }
}

enum ImageAttachment {
    static func load(_ url: URL, token: String? = nil) async throws -> UIImage {
        let limit = 12 * 1024 * 1024
        var request = URLRequest(url: url)
        if let token { request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
        let (bytes, response) = try await ContentAPI.session.bytes(for: request)
        if (response as? HTTPURLResponse)?.statusCode == 401, token != nil { throw AppError.service(401, nil) }
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              http.mimeType?.lowercased().hasPrefix("image/") == true,
              http.expectedContentLength <= limit else { throw AppError.attachment }
        var data = Data()
        data.reserveCapacity(max(0, Int(http.expectedContentLength)))
        for try await byte in bytes {
            guard data.count < limit else { throw AppError.attachment }
            data.append(byte)
        }
        try Task.checkCancellation()
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { throw AppError.attachment }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 2400
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { throw AppError.attachment }
        return UIImage(cgImage: cg)
    }
}

struct DraftDetail: View {
    let draft: Draft
    let profile: ContentProfile?
    private let parts: [String]
    @AppStorage private var threadPosition: Int
    @EnvironmentObject private var store: ContentStore
    @Environment(\.dismiss) private var dismiss
    @State private var payload: SharePayload?
    @State private var image: UIImage?
    @State private var imageError = false
    @State private var imageAttempt = 0
    @State private var savedImageToPhotos = false
    @State private var savingImageToPhotos = false
    @State private var statusPrompt: DraftStatus?
    @State private var changingStatus = false
    @State private var copied = false
    @State private var showingReply = false
    @State private var previousPostLink = ""
    @State private var error: String?

    init(draft: Draft, profile: ContentProfile?) {
        self.draft = draft
        self.profile = profile
        parts = profile?.isX == true ? XThread.parts(for: draft.shareText) : []
        _threadPosition = AppStorage(wrappedValue: 0, "xThread.\(draft.profileID).\(draft.id).\(draft.updatedAt)")
    }

    private var forX: Bool { profile?.isX == true }
    private var isThread: Bool { parts.count > 1 }
    private var partIndex: Int { parts.indices.contains(threadPosition) ? threadPosition : 0 }
    private var shareText: String { forX ? parts[partIndex] : draft.shareText }
    private var firstComposer: URL? {
        guard let first = parts.first, XThread.weight(of: first) <= 280 else { return nil }
        return first == draft.shareText ? draft.xComposer : Draft.xComposer(text: first)
    }
    private var photoRequested: Bool { DraftSharing.includesImage(draft, example: store.isExample) }
    private var imageAvailable: Bool { image != nil }
    private var canShareAttachment: Bool { !photoRequested || imageAvailable }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                VStack(alignment: .leading, spacing: 9) {
                    Text(profile?.platformName ?? "Draft").font(.caption.weight(.bold)).foregroundStyle(Ink.accent)
                    Text(draft.title).font(.system(.largeTitle, design: .serif, weight: .medium))
                        .fixedSize(horizontal: false, vertical: true)
                    Text([profile?.name, profile?.handle, draft.status.title].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.subheadline).foregroundStyle(Ink.sub)
                        .accessibilityIdentifier("detail.metadata")
                }
                if isThread {
                    threadPanel
                } else {
                    originalDraft
                    shareActions
                }

                if draft.status == .ready && (!isThread || partIndex == parts.count - 1) {
                    Divider().overlay(Ink.line)
                    Button { statusPrompt = .shared } label: {
                        Label("Mark as shared", systemImage: "checkmark.circle")
                    }
                    .buttonStyle(ActionButtonStyle(primary: false)).disabled(changingStatus)
                    .accessibilityIdentifier("detail.markShared")
                }
            }
            .frame(maxWidth: 620, alignment: .leading).frame(maxWidth: .infinity)
            .padding(.horizontal, 20).padding(.vertical, 12)
        }
        .background(Ink.canvas.ignoresSafeArea()).foregroundStyle(Ink.text)
        .navigationTitle(isThread ? "X thread" : "Draft").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    if isThread {
                        Button("Share full draft…", systemImage: "square.and.arrow.up") {
                            payload = SharePayload(text: draft.shareText, image: image)
                        }
                        .disabled(!canShareAttachment)
                        Button("Copy full draft", systemImage: "doc.on.doc") {
                            UIPasteboard.general.string = draft.shareText
                            copied = false
                        }
                        if partIndex > 0 {
                            Button("Go to first part", systemImage: "backward.end") { selectPart(0) }
                        }
                    }
                    if draft.status != .archived {
                        Button("Archive draft") { statusPrompt = .archived }
                    }
                    if draft.status != .ready {
                        Button("Move to ready") { statusPrompt = .ready }
                    }
                } label: { Image(systemName: "ellipsis.circle") }
                .accessibilityLabel("Draft options").disabled(changingStatus || savingImageToPhotos)
            }
        }
        .background(SharePresenter(payload: $payload, onFinish: finishSharing).frame(width: 0, height: 0))
        .task(id: imageAttempt) {
            guard photoRequested else { return }
            imageError = false
            do {
                let item = try await DraftSharing.loadImage(draft, store: store)
                if !Task.isCancelled { image = item }
            } catch { if !Task.isCancelled { imageError = true } }
        }
        .alert("Reply in X", isPresented: $showingReply) {
            TextField("https://x.com/…/status/…", text: $previousPostLink)
                .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
            Button("Open reply") {
                guard let postID = Draft.xPostID(from: previousPostLink) else { return }
                DraftSharing.openX(Draft.xComposer(text: shareText, replyingTo: postID), completion: didOpenX)
            }
            .disabled(Draft.xPostID(from: previousPostLink) == nil)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Paste the link to your previous X post to open this part as a reply.")
        }
        .alert(promptTitle, isPresented: Binding(get: { statusPrompt != nil },
                                               set: { if !$0 { statusPrompt = nil } }), presenting: statusPrompt) { status in
            Button(status == .shared ? "Mark as shared" : "Confirm") { Task { await change(status) } }
                .accessibilityIdentifier(status == .shared ? "detail.confirmShared" : "detail.confirmStatus")
            Button("Cancel", role: .cancel) {}
        } message: { status in
            if status == .shared {
                Text(isThread ? "Confirm that you posted every part of this thread in X." : "Confirm that you finished posting this draft in the destination app.")
            } else { Text("This draft will move to " + status.title.lowercased() + ".") }
        }
        .alert("Draft", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK") { error = nil }
        } message: { Text(error ?? "") }
    }

    private var originalDraft: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(draft.body).font(.body).lineSpacing(5).textSelection(.enabled)
            if let source = draft.source {
                Link(destination: source) {
                    HStack(spacing: 8) {
                        Image(systemName: "link")
                        Text(source.host ?? "View source").lineLimit(1)
                        Image(systemName: "arrow.up.right").font(.caption2)
                    }.font(.subheadline.weight(.medium))
                }.accessibilityLabel("Open source " + (source.host ?? "link"))
            }
            if photoRequested { attachment }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(18).background(Ink.paper, in: RoundedRectangle(cornerRadius: 17))
    }

    private var shareActions: some View {
        VStack(alignment: .leading, spacing: 11) {
            if forX && firstComposer == nil {
                Text("One character sequence is too long for an X post. Copy the draft to edit it before posting.")
                    .font(.footnote).foregroundStyle(Ink.sub)
            } else if forX && !photoRequested {
                xButton(primary: true)
                shareButton(title: "Share to another app", primary: false)
            } else if forX {
                saveImageAndOpenXButton
                Text("In X, tap the photo icon and choose the saved image from Recents.")
                    .font(.footnote).foregroundStyle(Ink.sub)
                shareButton(title: "Share draft with image", primary: false)
                xButton(primary: false)
            } else {
                shareButton(title: photoRequested ? "Share draft with image" : "Share draft", primary: true)
                if photoRequested && !canShareAttachment {
                    Button("Share text only") { presentShare() }
                        .buttonStyle(ActionButtonStyle(primary: false))
                }
                Text("Choose a destination in the iOS share sheet. If the app leaves out the caption, copy the text and paste it there.")
                    .font(.footnote).foregroundStyle(Ink.sub)
            }
            Button {
                UIPasteboard.general.string = draft.shareText
                copied = true
            } label: {
                Label(copied ? "Text copied" : "Copy post text",
                      systemImage: copied ? "checkmark" : "doc.on.doc")
                    .font(.subheadline.weight(.medium))
            }.padding(.vertical, 8)
        }
    }

    private var threadPanel: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Button { selectPart(partIndex - 1) } label: {
                        Image(systemName: "chevron.left").frame(width: 44, height: 44)
                    }
                    .accessibilityLabel("Previous part")
                    .disabled(partIndex == 0)
                    .opacity(partIndex == 0 ? 0.3 : 1)
                    Spacer()
                    Text("Part \(partIndex + 1) of \(parts.count)")
                        .font(.headline.monospacedDigit())
                        .accessibilityIdentifier("thread.position")
                    Spacer()
                    Button { selectPart(partIndex + 1) } label: {
                        Image(systemName: "chevron.right").frame(width: 44, height: 44)
                    }
                    .accessibilityLabel("Next part")
                    .disabled(partIndex == parts.count - 1)
                    .opacity(partIndex == parts.count - 1 ? 0.3 : 1)
                }
                .padding(.horizontal, -10)
                ProgressView(value: Double(partIndex + 1), total: Double(parts.count))
                    .accessibilityHidden(true)
                Text(verbatim: shareText)
                    .font(.body).lineSpacing(4).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("thread.text")
                HStack {
                    Button { copyPart(at: partIndex) } label: {
                        Label(copied ? "Part \(partIndex + 1) copied" : "Copy part \(partIndex + 1)",
                              systemImage: copied ? "checkmark" : "doc.on.doc")
                            .font(.subheadline.weight(.medium)).frame(minHeight: 44)
                    }
                    .accessibilityIdentifier("thread.copy")
                    Spacer()
                    Text("\(XThread.weight(of: shareText)) / 280")
                        .font(.footnote.monospacedDigit()).foregroundStyle(Ink.sub)
                        .accessibilityIdentifier("thread.count")
                }
            }
            .padding(.horizontal, 18).padding(.vertical, 6)
            .background(Ink.paper, in: RoundedRectangle(cornerRadius: 17))

            if partIndex == 0 {
                if photoRequested {
                    saveImageAndOpenXButton
                    Text("Choose the saved image from Recents on your first post in X.")
                        .font(.footnote).foregroundStyle(Ink.sub)
                }
                xButton(primary: !photoRequested)
            }

            if partIndex + 1 < parts.count {
                Button {
                    copyPart(at: partIndex + 1)
                } label: {
                    Label("Copy next part", systemImage: "doc.on.doc")
                }
                .buttonStyle(ActionButtonStyle(primary: partIndex > 0))
                .accessibilityIdentifier("thread.copyNext")
            }
            Text("In X, tap + and paste each next part. If you’ve already posted, reply to your last post instead.")
                .font(.footnote).foregroundStyle(Ink.sub)
            if partIndex > 0 {
                Button {
                    previousPostLink = ""
                    showingReply = true
                } label: {
                    Label("Open as reply in X", systemImage: "arrowshape.turn.up.left")
                }
                .buttonStyle(ActionButtonStyle(primary: false))
                .accessibilityIdentifier("thread.reply")
            }
            if partIndex == 0 && photoRequested {
                attachment
                shareButton(title: "Share first part with image", primary: false)
            }
            DisclosureGroup("Full draft") {
                Text(draft.shareText).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 8)
            }
            .font(.subheadline)
        }
        .disabled(savingImageToPhotos || changingStatus)
    }

    private func selectPart(_ index: Int) {
        guard parts.indices.contains(index) else { return }
        threadPosition = index
        copied = false
    }

    private func copyPart(at index: Int) {
        guard parts.indices.contains(index) else { return }
        threadPosition = index
        UIPasteboard.general.string = parts[index]
        copied = true
    }

    private var promptTitle: String {
        switch statusPrompt {
        case .shared: "Mark draft as shared?"
        case .archived: "Archive this draft?"
        default: "Move draft to ready?"
        }
    }

    @ViewBuilder private var attachment: some View {
        if let image {
            Image(uiImage: image).resizable().scaledToFit().frame(maxWidth: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: 8)).accessibilityLabel("Draft image")
        } else if imageError {
            HStack {
                Label("Image unavailable", systemImage: "photo").font(.subheadline).foregroundStyle(Ink.sub)
                Spacer()
                if draft.image != nil { Button("Retry") { imageAttempt += 1 } }
            }
        } else {
            ProgressView("Loading image").font(.footnote)
        }
    }

    private func xButton(primary: Bool) -> some View {
        Button {
            DraftSharing.openX(firstComposer, completion: didOpenX)
        } label: {
            Label(photoRequested ? "Open X with text only" : (isThread ? "Open first post in X" : "Open X composer"),
                  systemImage: "arrow.up.right")
        }
        .buttonStyle(ActionButtonStyle(primary: primary))
        .disabled(savingImageToPhotos)
        .accessibilityIdentifier("detail.openX")
    }

    private var saveImageAndOpenXButton: some View {
        Button {
            guard let image, !savingImageToPhotos else { return }
            if savedImageToPhotos {
                DraftSharing.openX(firstComposer, completion: didOpenX)
                return
            }
            savingImageToPhotos = true
            Task { @MainActor in
                defer { savingImageToPhotos = false }
                do {
                    try await DraftSharing.saveImageToPhotos(image)
                    savedImageToPhotos = true
                    DraftSharing.openX(firstComposer, completion: didOpenX)
                } catch PhotoSaveError.accessDenied {
                    error = "Allow Content Manager to add photos in Settings, or use Share draft with image."
                } catch {
                    self.error = "The image couldn’t be saved to Photos. Try again or use Share draft with image."
                }
            }
        } label: {
            if savingImageToPhotos {
                ProgressView("Saving image…")
            } else {
                Label(savedImageToPhotos ? "Reopen X composer" : "Save image & open X", systemImage: "arrow.up.right")
            }
        }
        .buttonStyle(ActionButtonStyle(primary: true))
        .disabled(!imageAvailable || savingImageToPhotos)
        .accessibilityIdentifier("detail.saveImageAndOpenX")
    }

    private func shareButton(title: String, primary: Bool) -> some View {
        Button {
            presentShare(image: image)
        } label: {
            Label(title, systemImage: "square.and.arrow.up")
        }
        .buttonStyle(ActionButtonStyle(primary: primary))
        .disabled(!canShareAttachment || savingImageToPhotos)
        .opacity(canShareAttachment ? 1 : 0.6)
        .accessibilityIdentifier("detail.share")
    }

    private func presentShare(image: UIImage? = nil) {
        payload = SharePayload(text: shareText, image: image)
    }

    private func didOpenX(_ opened: Bool) {
        if !opened { error = "The X composer could not open. Copy the text and paste it into X." }
    }

    private func finishSharing(_ result: ShareResult) {
        guard !isThread, result.shouldMarkShared(draft, profile: profile) else { return }
        Task { await change(.shared, afterSharing: true) }
    }

    @MainActor private func change(_ status: DraftStatus, afterSharing: Bool = false) async {
        guard !changingStatus else { return }
        changingStatus = true
        defer { changingStatus = false }
        do {
            try await store.setStatus(status, for: draft, afterSharing: afterSharing)
            if isThread { threadPosition = 0 }
            dismiss()
        }
        catch { self.error = error.localizedDescription }
    }
}
