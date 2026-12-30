import SwiftUI

extension Color {
    static let paper = Color(red: 0x18 / 255, green: 0x21 / 255, blue: 0x1f / 255), raised = Color(red: 0x26 / 255, green: 0x32 / 255, blue: 0x2f / 255)
    static let chalk = Color(red: 0xee / 255, green: 0xf0 / 255, blue: 0xe6 / 255), dim = Color(red: 0xb3 / 255, green: 0xbe / 255, blue: 0xb6 / 255)
    static let bright = Color(red: 1, green: 0xe3 / 255, blue: 0xa1 / 255), ink = Color(red: 0x1b / 255, green: 0x1a / 255, blue: 0x12 / 255)
}
struct Big: ButtonStyle {
    var strong = true
    func makeBody(configuration c: Configuration) -> some View {
        c.label.font(.body.weight(.semibold)).padding(.horizontal, 18).frame(minHeight: 50).frame(maxWidth: .infinity)
            .background(strong ? Color.bright : .raised, in: .rect(cornerRadius: 14)).foregroundStyle(strong ? Color.ink : .chalk).opacity(c.isPressed ? 0.7 : 1)
    }
}

@main struct SightlineApp: App {
    var body: some Scene { WindowGroup { Root().preferredColorScheme(.dark).tint(.bright) } }
}

/// The photo camera and editor (the web app, bundled) with the 3D side on top when it is open.
struct Root: View {
    @State private var three = false
    @StateObject private var web = WebHost()
    var body: some View {
        ZStack {
            Color.paper.ignoresSafeArea()
            WebScreen(host: web).ignoresSafeArea()
            if three { Shelf(close: { three = false }).transition(.move(edge: .bottom)) }
        }
        .animation(.snappy(duration: 0.25), value: three)
        .onAppear {
            web.open3D = { three = true }
            #if DEBUG
            if CommandLine.arguments.contains("-demo") { three = true }
            #endif
        }
        .onChange(of: three) { web.camera(!three) }      // only one side can hold the camera
    }
}
