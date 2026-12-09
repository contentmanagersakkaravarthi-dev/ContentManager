import SwiftUI

struct Connect: View {
    @EnvironmentObject private var store: ContentStore
    @State private var address = UserDefaults.standard.string(forKey: "workspaceURL") ?? ""
    @State private var apiKey = ""
    @State private var busy = false
    @State private var error: String?

    private let bundledOrigin = ServerOrigin.bundled
    private var origin: URL? { bundledOrigin ?? ServerOrigin.parse(address) }
    private var cleanKey: String { apiKey.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var valid: Bool { origin != nil && ContentConnection.isApplicationKey(cleanKey) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
                    HStack(spacing: 10) {
                        BrandMark()
                        Text("Content Manager").font(.headline)
                    }
                    .padding(.bottom, 16)
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Connect Content Manager")
                            .font(.system(.largeTitle, design: .serif, weight: .medium))
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityAddTraits(.isHeader)
                        Text("Enter your application API key to open your profiles. The key is stored in this iPhone’s Keychain.")
                            .font(.body).foregroundStyle(Ink.sub)
                    }
                    VStack(alignment: .leading, spacing: 9) {
                        if bundledOrigin == nil {
                            Text("Server address").font(.subheadline.weight(.semibold))
                            TextField("https://your-content-manager.vercel.app", text: $address)
                                .keyboardType(.URL).textInputAutocapitalization(.never)
                                .autocorrectionDisabled().modifier(FieldStyle())
                                .accessibilityIdentifier("connect.origin")
                                .padding(.bottom, 9)
                        }
                        Text("Application API key").font(.subheadline.weight(.semibold))
                        SecureField("cm_app_…", text: $apiKey)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                            .privacySensitive().modifier(FieldStyle())
                            .accessibilityIdentifier("connect.key")
                        if let error {
                            Text(error).font(.footnote).foregroundStyle(.orange)
                                .accessibilityIdentifier("connect.error")
                        }
                    }
                    .disabled(busy)

                    VStack(spacing: 12) {
                        Button { Task { await submit() } } label: {
                            if busy { ProgressView().tint(Ink.canvas).accessibilityLabel("Connecting") }
                            else { Text("Connect") }
                        }
                        .buttonStyle(ActionButtonStyle()).disabled(busy || !valid)
                        .opacity(valid ? 1 : 0.55)
                        .accessibilityIdentifier("connect.submit")
                        Button("Explore example profiles") { store.openExample() }
                            .buttonStyle(ActionButtonStyle(primary: false))
                            .accessibilityIdentifier("connect.demo").disabled(busy)
                    }
                }
                .safeAreaInset(edge: .bottom) {
                    if let origin {
                        HStack(spacing: 22) {
                            Link("Privacy policy", destination: origin.appendingPathComponent("privacy"))
                            Link("Support", destination: origin.appendingPathComponent("support"))
                        }
                        .font(.footnote).padding(.top)
                    }
                }
                .padding(24)
                .frame(maxWidth: 500, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .background(Ink.canvas.ignoresSafeArea())
            .foregroundStyle(Ink.text)
        }
    }

    @MainActor private func submit() async {
        guard !busy, let origin, valid else { return }
        busy = true
        error = nil
        defer { busy = false }
        do {
            try await store.connect(base: origin, apiKey: cleanKey)
            apiKey = ""
        } catch { self.error = error.localizedDescription }
    }
}
