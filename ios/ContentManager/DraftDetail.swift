import SwiftUI
import ImageIO
import UIKit

private struct SharePayload: Identifiable {
    let id = UUID()
    let items: [Any]
}

// Present the activity controller as a UIKit modal. Embedding it in a SwiftUI
// sheet can produce a second presentation on newer iOS versions.
private struct SharePresenter: UIViewControllerRepresentable {
    @Binding var payload: SharePayload?

    final class Host: UIViewController, UIAdaptivePresentationControllerDelegate {
        private var showing: UUID?
        private var onFinish: (() -> Void)?

        func show(_ prepared: SharePayload, onFinish: @escaping () -> Void) {
            guard showing == nil, viewIfLoaded?.window != nil else { return }
            showing = prepared.id
            self.onFinish = onFinish
            let controller = UIActivityViewController(activityItems: prepared.items, applicationActivities: nil)
            controller.modalPresentationStyle = .pageSheet
            if let sheet = controller.sheetPresentationController {
                sheet.detents = [.medium(), .large()]
                sheet.selectedDetentIdentifier = .medium
                sheet.prefersGrabberVisible = true
            }
            controller.presentationController?.delegate = self
            controller.completionWithItemsHandler = { [weak self] _, _, _, _ in
                DispatchQueue.main.async { self?.finish() }
            }
            present(controller, animated: true)
        }

        func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
            finish()
        }

        private func finish() {
            guard showing != nil else { return }
            showing = nil
            let callback = onFinish
            onFinish = nil
            callback?()
        }
    }

    func makeUIViewController(context: Context) -> Host {
        let host = Host()
        host.view.backgroundColor = .clear
        return host
    }

    func updateUIViewController(_ host: Host, context: Context) {
        guard let prepared = payload else { return }
        host.show(prepared) { payload = nil }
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
    @EnvironmentObject private var workspace: Workspace
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var payload: SharePayload?
    @State private var image: UIImage?
    @State private var imageError = false
    @State private var imageAttempt = 0
    @State private var statusPrompt: DraftStatus?
    @State private var changingStatus = false
    @State private var copied = false
    @State private var error: String?

    private var forX: Bool { ["x", "twitter"].contains(profile?.platform.lowercased() ?? "") }
    private var exampleImage: Bool { workspace.isExample && draft.id == "example-1" }
    private var photoRequested: Bool { exampleImage || draft.imageURL != nil }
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

                VStack(alignment: .leading, spacing: 11) {
                    if forX && !photoRequested {
                        xButton(primary: true)
                        shareButton(title: "Share to another app", primary: false)
                    } else {
                        shareButton(title: photoRequested ? "Share draft with image" : "Share draft", primary: true)
                        if forX { xButton(primary: false) }
                        if photoRequested && !canShareAttachment {
                            Button("Share text only") { payload = SharePayload(items: [draft.shareText]) }
                                .buttonStyle(ActionButtonStyle(primary: false))
                        }
                    }
                    if photoRequested || !forX {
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

                if draft.status == .ready {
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
        .navigationTitle("Draft").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    if draft.status != .archived {
                        Button("Archive draft") { statusPrompt = .archived }
                    }
                    if draft.status != .ready {
                        Button("Move to ready") { statusPrompt = .ready }
                    }
                } label: { Image(systemName: "ellipsis.circle") }
                .accessibilityLabel("Draft options").disabled(changingStatus)
            }
        }
        .background(SharePresenter(payload: $payload).frame(width: 0, height: 0))
        .task(id: imageAttempt) {
            guard photoRequested else { return }
            if exampleImage {
                image = UIImage(named: "ModelCardExample")
                imageError = image == nil
                return
            }
            guard let url = draft.image else { imageError = true; return }
            imageError = false
            do {
                let item = try await workspace.loadImage(url)
                if !Task.isCancelled { image = item }
            } catch { if !Task.isCancelled { imageError = true } }
        }
        .alert(promptTitle, isPresented: Binding(get: { statusPrompt != nil },
                                               set: { if !$0 { statusPrompt = nil } }), presenting: statusPrompt) { status in
            Button(status == .shared ? "Mark as shared" : "Confirm") { Task { await change(status) } }
                .accessibilityIdentifier(status == .shared ? "detail.confirmShared" : "detail.confirmStatus")
            Button("Cancel", role: .cancel) {}
        } message: { status in
            if status == .shared { Text("Confirm that you finished posting this draft in the destination app.") }
            else { Text("This draft will move to " + status.title.lowercased() + ".") }
        }
        .alert("Draft", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK") { error = nil }
        } message: { Text(error ?? "") }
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
            guard let url = draft.xComposer else { return }
            openURL(url) { ok in
                if !ok { error = "The X composer could not open. Use the share sheet or copy the post text." }
            }
        } label: {
            Label(photoRequested ? "Open X with text only" : "Open X composer", systemImage: "arrow.up.right")
        }
        .buttonStyle(ActionButtonStyle(primary: primary)).accessibilityIdentifier("detail.openX")
    }

    private func shareButton(title: String, primary: Bool) -> some View {
        Button {
            var items: [Any] = [draft.shareText]
            if let image { items.append(image) }
            payload = SharePayload(items: items)
        } label: {
            Label(title, systemImage: "square.and.arrow.up")
        }
        .buttonStyle(ActionButtonStyle(primary: primary))
        .disabled(!canShareAttachment)
        .opacity(canShareAttachment ? 1 : 0.6)
        .accessibilityIdentifier("detail.share")
    }

    @MainActor private func change(_ status: DraftStatus) async {
        guard !changingStatus else { return }
        changingStatus = true
        defer { changingStatus = false }
        do { try await workspace.setStatus(status, for: draft.id); dismiss() }
        catch { self.error = error.localizedDescription }
    }
}
