import SwiftUI

@main
struct ContentManagerApp: App {
    @StateObject private var workspace = Workspace()

    var body: some Scene {
        WindowGroup {
            Group {
                if workspace.session != nil || workspace.isExample {
                    DraftInbox()
                } else {
                    SignIn()
                }
            }
            .environmentObject(workspace)
            .preferredColorScheme(.dark)
            .tint(Ink.accent)
            .alert("Workspace", isPresented: Binding(get: { workspace.errorMessage != nil },
                                                    set: { if !$0 { workspace.errorMessage = nil } })) {
                Button("OK") { workspace.errorMessage = nil }
            } message: { Text(workspace.errorMessage ?? "") }
        }
    }
}

enum Ink {
    static let canvas = Color(red: 0.060, green: 0.062, blue: 0.106)
    static let paper = Color(red: 0.105, green: 0.110, blue: 0.162)
    static let line = Color(white: 0.30)
    static let text = Color(red: 0.95, green: 0.96, blue: 0.92)
    static let sub = Color(red: 0.71, green: 0.71, blue: 0.77)
    static let accent = Color(red: 1.00, green: 0.65, blue: 0.40)
}

struct ActionButtonStyle: ButtonStyle {
    var primary = true
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .multilineTextAlignment(.center)
            .foregroundStyle(primary ? Ink.canvas : Ink.text)
            .frame(maxWidth: .infinity, minHeight: 48)
            .padding(.horizontal, 12)
            .background(primary ? Ink.accent : Ink.paper)
            .clipShape(RoundedRectangle(cornerRadius: 13))
            .opacity(configuration.isPressed ? 0.75 : 1)
    }
}

struct BrandMark: View {
    var size: CGFloat = 38
    var body: some View {
        Image("BrandMark")
            .resizable().scaledToFit()
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: size * 0.23))
            .accessibilityHidden(true)
    }
}

struct FieldStyle: ViewModifier {
    func body(content: Content) -> some View {
        content.padding(14)
            .background(Ink.paper, in: RoundedRectangle(cornerRadius: 12))
            .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(Ink.line, lineWidth: 0.6) }
    }
}
