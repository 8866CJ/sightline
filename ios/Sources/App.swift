import SwiftUI

@main struct SightlineApp: App {
    var body: some Scene { WindowGroup { Root().preferredColorScheme(.dark).tint(.bright) } }
}

/// Two modes of one camera. Photo is the bundled web app; 3D is native. The shutter, corners and mode strip sit in the same place in both.
struct Root: View {
    enum Side { case photo, three, scans }
    @State private var side: Side = {
        #if DEBUG
        let a = CommandLine.arguments
        if a.contains("-record") { return .three }
        if a.contains("-demo") { return .scans }
        #endif
        return .photo
    }()
    @StateObject private var web = WebHost()
    @Environment(\.accessibilityReduceMotion) private var calm
    var body: some View {
        ZStack {
            Color.paper.ignoresSafeArea()
            WebScreen(host: web).ignoresSafeArea().opacity(side == .photo ? 1 : 0).accessibilityHidden(side != .photo)
            if side == .three { RecordScreen(photo: { go(.photo) }, scans: { go(.scans) }).transition(.opacity) }
            if side == .scans { Scans(camera: { go(.three) }, photos: { web.openPhotos(); go(.photo) }).transition(calm ? .opacity : .move(edge: .bottom)) }
        }
        .animation(.settle, value: side)
        .onAppear { web.open = { go($0 == "3d" ? .three : .scans) } }
        .onChange(of: side) { web.camera(side == .photo) }      // only one side can hold the camera
    }
    private func go(_ s: Side) { if s != side { Feel.tick(); side = s } }
}
