import SwiftUI

struct SignIn: View {
    @EnvironmentObject private var workspace: Workspace
    @State private var address = UserDefaults.standard.string(forKey: "workspaceURL")
        ?? (Bundle.main.object(forInfoDictionaryKey: "ContentManagerServerURL") as? String) ?? ""
    @State private var email = ""
    @State private var code = ""
    @State private var sentTo: URL?
    @State private var busy = false
    @State private var error: String?
    @FocusState private var focusCode: Bool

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
                        Text(sentTo == nil ? "Open your\nworkspace." : "Check your\ninbox.")
                            .font(.system(.largeTitle, design: .serif, weight: .medium))
                            .fixedSize(horizontal: false, vertical: true)
                        Text(sentTo == nil ? "Sign in to review and share drafts created in ChatGPT." : "Enter the sign-in code sent to " + email + ".")
                            .font(.body).foregroundStyle(Ink.sub)
                    }
                    VStack(alignment: .leading, spacing: 9) {
                        if sentTo == nil {
                            Text("Workspace address").font(.subheadline.weight(.semibold))
                            TextField("https://your-workspace.vercel.app", text: $address)
                                .keyboardType(.URL).textInputAutocapitalization(.never)
                                .autocorrectionDisabled().modifier(FieldStyle())
                            Text("Email").font(.subheadline.weight(.semibold)).padding(.top, 9)
                            TextField("you@example.com", text: $email)
                                .keyboardType(.emailAddress).textContentType(.emailAddress)
                                .textInputAutocapitalization(.never).autocorrectionDisabled().modifier(FieldStyle())
                        } else {
                            Text("Email code").font(.subheadline.weight(.semibold))
                            TextField("Enter code", text: $code)
                                .focused($focusCode).keyboardType(.numberPad).textContentType(.oneTimeCode)
                                .modifier(FieldStyle())
                        }
                        if let error { Text(error).font(.footnote).foregroundStyle(.orange).padding(.top, 5) }
                    }
                    VStack(spacing: 12) {
                        Button { Task { await submit() } } label: {
                            if busy { ProgressView().tint(Ink.canvas) }
                            else { Text(sentTo == nil ? "Send sign-in code" : "Open inbox") }
                        }
                        .buttonStyle(ActionButtonStyle()).disabled(busy || !valid)
                        .opacity(valid ? 1 : 0.55)
                        if sentTo != nil {
                            Button("Change email or resend code") { sentTo = nil; code = ""; error = nil }
                                .font(.subheadline).padding(5).disabled(busy)
                        } else {
                            Button("Explore example inbox") { workspace.openExample() }
                                .buttonStyle(ActionButtonStyle(primary: false))
                                .accessibilityIdentifier("signIn.demo").disabled(busy)
                        }
                    }
                }
                .safeAreaInset(edge: .bottom) {
                    if let base = WorkspaceURL.parse(address) {
                        HStack(spacing: 22) {
                            Link("Privacy policy", destination: base.appendingPathComponent("privacy"))
                            Link("Support", destination: base.appendingPathComponent("support"))
                        }.font(.footnote).padding(.top)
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

    private var valid: Bool {
        if sentTo != nil { return (6...10).contains(code.count) && code.allSatisfy { $0.isNumber } }
        return !address.isEmpty && email.contains("@")
    }

    @MainActor private func submit() async {
        guard !busy else { return }
        busy = true
        error = nil
        defer { busy = false }
        do {
            let cleanEmail = email.trimmingCharacters(in: .whitespacesAndNewlines)
            if let base = sentTo {
                try await workspace.signIn(base: base, email: cleanEmail, code: code)
            } else {
                guard let base = WorkspaceURL.parse(address) else { throw AppError.invalidHost }
                try await ContentAPI(base: base).start(email: cleanEmail)
                email = cleanEmail
                sentTo = base
                focusCode = true
            }
        } catch { self.error = error.localizedDescription }
    }
}
