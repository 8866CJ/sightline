import ARKit
import SceneKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: recording. Laid out like the photo camera: same picture area, same shutter, same strip.

struct ARPreview: UIViewRepresentable {
    let rec: Recorder
    func makeUIView(context: Context) -> ARSCNView {
        let v = ARSCNView(); v.session = rec.session; v.delegate = rec; v.automaticallyUpdatesLighting = false; v.rendersCameraGrain = false; v.backgroundColor = .black; v.scene.background.contents = UIColor.black
        rec.session.delegate = rec          // the view must not take over the frames
        return v
    }
    func updateUIView(_ v: ARSCNView, context: Context) {}
}

struct RecordScreen: View {
    let photo: () -> Void, scans: () -> Void
    @StateObject private var rec = Recorder()
    @State private var fresh: Recording?
    @State private var latest = Recording.all().first
    @Environment(\.scenePhase) private var phase
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(rec.recording ? clock : rec.front ? "TrueDepth" : Recorder.hasLidar ? "LiDAR" : "No LiDAR").font(.subheadline.weight(.semibold).monospacedDigit())
                    .foregroundStyle(rec.recording ? Color.white : .dim).padding(.horizontal, 12).frame(height: 30).background(rec.recording ? Color.red : .clear, in: .capsule)
            }.frame(height: 46)
            GeometryReader { g in
                let w = min(g.size.width, g.size.height * 0.75)
                ZStack {
                    ARPreview(rec: rec)
                    Corners(closed: rec.recording ? 1 : 0).stroke(Color.bright, style: .init(lineWidth: rec.recording ? 4 : 3, lineCap: .round, lineJoin: .round)).padding(rec.recording ? 3 : 14).opacity(rec.ready ? 1 : 0.35)
                        .animation(.timingCurve(0.65, 0, 0.35, 1, duration: 0.32), value: rec.recording).animation(.settle, value: rec.ready).accessibilityHidden(true)
                    if let m = rec.metres, rec.problem == nil {
                        VStack(spacing: 2) { Circle().fill(near(m) ? Color.bright : .orange).frame(width: 6, height: 6); Text(m < 1 ? "\(Int(m * 100)) cm" : String(format: "%.1f m", m)).font(.footnote.weight(.semibold).monospacedDigit()) }
                            .foregroundStyle(.white).shadow(color: .black.opacity(0.8), radius: 3).accessibilityLabel("Distance \(String(format: "%.1f", m)) metres")
                    }
                    VStack { Spacer(); if let t = message { Text(t).font(.subheadline.weight(.medium)).multilineTextAlignment(.center).padding(.horizontal, 14).padding(.vertical, 9).background(Color.paper.opacity(0.85), in: .rect(cornerRadius: 12)).padding(14).transition(.opacity) } }.animation(.settle, value: message)
                }
                .frame(width: w, height: w / 0.75).clipShape(.rect(cornerRadius: 4)).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Text(rec.recording ? "Walk slowly around it" : rec.front ? "Hold it within a metre" : Recorder.hasLidar ? "Points show what’s been scanned" : "Records video and the camera’s path").font(.subheadline).foregroundStyle(Color.dim).frame(height: 64)
            HStack {
                Button(action: scans) { ZStack { Color.raised; if let latest { Thumb(rec: latest) } else { Image(systemName: "cube.transparent").font(.title3) } }.frame(width: 54, height: 54).clipShape(.rect(cornerRadius: 13)) }.accessibilityLabel("Your scans").frame(maxWidth: .infinity)
                Button { rec.toggle() } label: {
                    ZStack { Circle().stroke(Color.chalk, lineWidth: 4).frame(width: 74, height: 74); RoundedRectangle(cornerRadius: rec.recording ? 7 : 31).fill(.red).frame(width: rec.recording ? 30 : 62, height: rec.recording ? 30 : 62) }.frame(width: 78, height: 78)
                }.buttonStyle(Shutter()).accessibilityLabel(rec.recording ? "Stop" : "Record").animation(.snappy(duration: 0.22), value: rec.recording)
                Button { rec.flip(); Feel.tap() } label: { Image(systemName: "arrow.triangle.2.circlepath").font(.title3.weight(.medium)).frame(width: 52, height: 52).background(Color.raised, in: .circle) }.accessibilityLabel("Switch camera").opacity(Recorder.hasTrueDepth ? 1 : 0).frame(maxWidth: .infinity)
            }.frame(maxWidth: 430).frame(height: 92).foregroundStyle(Color.chalk)
            HStack(spacing: 4) {
                Button("Photo", action: photo).foregroundStyle(Color.dim).frame(minWidth: 64, minHeight: 44)
                Text("3D").foregroundStyle(Color.bright).frame(minWidth: 64, minHeight: 44).accessibilityAddTraits(.isSelected)
            }.font(.system(size: 13, weight: .semibold)).frame(height: 40).opacity(rec.recording ? 0 : 1)
        }
        .background(Color.paper).foregroundStyle(Color.chalk)
        .gesture(DragGesture(minimumDistance: 40).onEnded { if !rec.recording, $0.translation.width > 80, abs($0.translation.height) < 60 { photo() } })
        .onAppear { rec.run() }.onDisappear { rec.pause() }
        .onChange(of: rec.saved) { if let r = rec.saved { fresh = r; latest = r; rec.pause() } }
        .onChange(of: phase) { if phase == .background { rec.stop() } }
        .fullScreenCover(item: $fresh, onDismiss: { rec.run() }) { r in NavigationStack { Detail(rec: r, gone: { latest = Recording.all().first }) } }
    }
    private var clock: String { String(format: "%d:%02d", rec.seconds / 60, rec.seconds % 60) }
    private func near(_ m: Float) -> Bool { rec.front ? m < 1.2 : m < 5 }
    private var message: String? {
        rec.problem ?? rec.hint ?? (rec.metres.map { near($0) } == false ? (rec.front ? "Come closer" : "Too far for LiDAR. Get within 5 metres") : nil)
    }
}
struct Shutter: ButtonStyle { func makeBody(configuration c: Configuration) -> some View { c.label.scaleEffect(c.isPressed ? 0.93 : 1).animation(.answer, value: c.isPressed) } }

// MARK: your scans

struct Scans: View {
    let camera: () -> Void, photos: () -> Void
    @State private var items = Recording.all()
    @State private var path: [Recording] = []
    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                if items.isEmpty { Empty().containerRelativeFrame(.vertical) { h, _ in h * 0.8 } } else {
                    // The newest scan leads; the rest follow as a contact sheet.
                    if let r = items.first { tile(r, 0.86).padding(.bottom, 3) }
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 3), GridItem(.flexible(), spacing: 3)], spacing: 3) {
                        ForEach(items.dropFirst()) { r in tile(r, 0.75) }
                    }
                }
            }
            .background(Color.paper)
            .safeAreaInset(edge: .top) {
                HStack(spacing: 8) { Text("Scans").font(.system(size: 28, weight: .bold)).tracking(-0.5).accessibilityAddTraits(.isHeader); Spacer(); Button("Camera", action: camera).buttonStyle(Pill()); Button("Photos", action: photos).buttonStyle(Pill()) }.padding(.horizontal, 12).padding(.vertical, 8).background(Color.paper)
            }
            .safeAreaInset(edge: .bottom) { if items.isEmpty { Button("Record your first", action: camera).buttonStyle(Big()).padding(16) } }
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: Recording.self) { r in Detail(rec: r, gone: { items = Recording.all() }) }
        }
        #if DEBUG
        .task {
            let a = CommandLine.arguments
            guard a.contains("-demo"), !a.contains("-empty") else { if a.contains("-empty") { items = [] }; return }
            if items.isEmpty, let r = try? await Demo.make() { items = [r] }
            if a.contains("-open"), let r = items.first { path = [r] }
        }
        #endif
    }
    private func tile(_ r: Recording, _ shape: CGFloat) -> some View {
        NavigationLink(value: r) {
            Color.raised.aspectRatio(shape, contentMode: .fit).overlay { Thumb(rec: r, side: 1000) }.clipped().overlay(alignment: .bottomLeading) {
                HStack(spacing: 6) { Image(systemName: r.info.front ? "face.smiling" : "cube.transparent"); Text(length(r)).monospacedDigit() }.font(.footnote.weight(.semibold)).foregroundStyle(.white).shadow(color: .black.opacity(0.9), radius: 4).padding(12)
            }
        }.buttonStyle(Shutter()).accessibilityLabel("\(r.info.name), \(length(r))")
        .contextMenu { Button("Delete", systemImage: "trash", role: .destructive) { r.delete(); withAnimation(.settle) { items = Recording.all() } } }
    }
}
private func length(_ r: Recording) -> String { let s = Int((Double(r.info.frames) / r.info.fps).rounded()); return String(format: "%d:%02d", s / 60, s % 60) }
struct Pill: ButtonStyle { func makeBody(configuration c: Configuration) -> some View { c.label.font(.subheadline.weight(.semibold)).foregroundStyle(Color.chalk).padding(.horizontal, 14).frame(height: 40).background(Color.raised, in: .capsule).contentShape(.rect.inset(by: -4)).scaleEffect(c.isPressed ? 0.96 : 1).animation(.answer, value: c.isPressed) } }

struct Thumb: View {
    let rec: Recording
    var side: CGFloat = 240
    @State private var img: CGImage?
    var body: some View {
        ZStack { Color.raised; if let img { Image(decorative: img, scale: 1).resizable().scaledToFill().transition(.opacity) } }.clipped().task(id: rec.id) { let i = try? await rec.still(0, maxSide: side); withAnimation(.settle) { img = i } }
    }
}

/// What the 3D side does, shown rather than told: a flat frame of dots lifts into a landscape, once.
struct Empty: View {
    @Environment(\.accessibilityReduceMotion) private var calm
    @State private var born = Date()
    var body: some View {
        VStack(spacing: 28) {
            TimelineView(.animation(paused: calm)) { t in
                let k = calm ? 1 : min(1, max(0, t.date.timeIntervalSince(born) - 0.7) / 2.2), e = 1 - pow(1 - k, 4)
                Canvas { g, s in
                    func at(_ x: Double, _ y: Double, _ z: Double) -> CGPoint {      // tips the sheet back and gives it height as e goes from 0 to 1
                        let a = e * 1.02, yy = y * cos(a) - z * e * sin(a), zz = y * sin(a) + z * e * cos(a), p = 3.4 / (3.4 - zz)
                        return CGPoint(x: s.width / 2 + x * p * s.width * 0.27, y: s.height / 2 - 20 + yy * p * s.width * 0.27)
                    }
                    for i in 0...34 { for j in 0...44 {
                        let x = Double(i) / 17 - 1, y = (Double(j) / 22 - 1) * 1.3, z = 0.42 * exp(-((x - 0.25) * (x - 0.25) + (y + 0.2) * (y + 0.2)) * 5) + 0.16 * sin(x * 4 + 1) * cos(y * 3)
                        let p = at(x, y, z), glow = 0.3 + max(0, z) * 1.6
                        g.fill(Path(ellipseIn: CGRect(x: p.x - 1.1, y: p.y - 1.1, width: 2.2, height: 2.2)), with: .color(.bright.opacity(min(1, glow))))
                    } }
                    for (x, y) in [(-1.0, -1.0), (1.0, -1.0), (1.0, 1.0), (-1.0, 1.0)] {
                        var c = Path(); c.move(to: at(x * 0.78, y * 1.42, 0)); c.addLine(to: at(x * 1.1, y * 1.42, 0)); c.addLine(to: at(x * 1.1, y * 1.1, 0))
                        g.stroke(c, with: .color(.bright), style: .init(lineWidth: 4, lineCap: .round, lineJoin: .round))
                    }
                }
            }.frame(height: 340).accessibilityHidden(true)
            VStack(spacing: 10) {
                Text("Walk around it.\nKeep the place.").font(.system(size: 34, weight: .bold)).tracking(-0.8).multilineTextAlignment(.center)
                Text("Video, real distances and your exact path, ready for CGI.").foregroundStyle(Color.dim).multilineTextAlignment(.center)
            }.padding(.horizontal, 24)
        }.foregroundStyle(Color.chalk)
    }
}

// MARK: one scan

struct Detail: View {
    let rec: Recording
    let gone: () -> Void
    @StateObject private var stage: Stage
    @StateObject private var job = Job()
    @State private var surface = false
    @State private var placing = false
    @State private var sending = false
    @State private var sure = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var calm
    init(rec: Recording, gone: @escaping () -> Void) { self.rec = rec; self.gone = gone; _stage = StateObject(wrappedValue: Stage(rec)) }
    var body: some View {
        ZStack {
            StageView(stage: stage).ignoresSafeArea().accessibilityLabel("3D scan. Drag to turn, pinch to zoom, two fingers to move.").opacity(job.progress == nil ? 1 : 0)
            if let p = job.progress { Working(text: "Working out the shape", value: p) }
            if let e = job.error { VStack(spacing: 8) { Text("No 3D scene here").font(.title3.weight(.semibold)); Text(e).foregroundStyle(Color.dim).multilineTextAlignment(.center) }.padding(32) }
            VStack(spacing: 14) {
                HStack(spacing: 8) {
                    Button { stage.end(); dismiss() } label: { Image(systemName: "chevron.left") }.accessibilityLabel("Back")
                    Spacer()
                    if rec.has("scan.ply"), stage.open { Button { surface.toggle(); stage.surface(surface); Feel.tick() } label: { Text(surface ? "Points" : "Surface").padding(.horizontal, 16) } }
                    Menu { Button("Delete scan", systemImage: "trash", role: .destructive) { sure = true } } label: { Image(systemName: "ellipsis").frame(width: 44, height: 44) }.modifier(Glass()).accessibilityLabel("More")
                }.buttonStyle(Floating())
                Spacer()
                if stage.open || job.error != nil {
                    VStack(spacing: 14) {
                        HStack(spacing: 12) {
                            Button { stage.play(); Feel.tap() } label: { Image(systemName: stage.playing ? "pause.fill" : "play.fill").frame(width: 48, height: 48) }.buttonStyle(Floating()).accessibilityLabel(stage.playing ? "Pause" : "Play the camera’s path")
                            FilmStrip(rec: rec, n: $stage.n)
                        }
                        HStack(spacing: 10) { Button("Export") { stage.end(); sending = true }.buttonStyle(Big(strong: false)); Button("Place an object") { stage.end(); placing = true }.buttonStyle(Big()) }
                    }.transition(.opacity.combined(with: .offset(y: calm ? 0 : 22)))
                }
            }.padding(.horizontal, 16).padding(.bottom, 8).animation(.settle, value: stage.open)
        }
        .background(Color.paper).foregroundStyle(Color.chalk).toolbar(.hidden, for: .navigationBar)
        .onAppear(perform: load)
        .fullScreenCover(isPresented: $placing) { Place(rec: rec) }
        .sheet(isPresented: $sending) { Export(rec: rec).presentationDetents([.medium, .large]).presentationBackground(Color.paper).presentationCornerRadius(28) }
        .confirmationDialog("Delete this scan and its video? This can’t be undone.", isPresented: $sure, titleVisibility: .visible) { Button("Delete", role: .destructive) { rec.delete(); gone(); dismiss() } }
    }
    private func load() {
        guard !stage.open else { return }
        let rec = rec
        job.run({ p in if !rec.has("points.ply") { try buildScan(rec, progress: p) }; return Held(try Mesh(ply: rec.file("points.ply"))) }) { m in
            Task { await stage.show(m.value, calm: calm)
                #if DEBUG
                if CommandLine.arguments.contains("-place") { placing = true }
                if CommandLine.arguments.contains("-send") { sending = true }
                #endif
            }
        }
    }
}
struct Held<T>: @unchecked Sendable { let value: T; init(_ v: T) { value = v } }

// MARK: placing objects. You handle the object itself; the dial is for precision.

struct Place: View {
    let rec: Recording
    @StateObject private var job = Job()
    @StateObject private var model: CGModel
    @State private var file: URL?
    @State private var importing = false
    @State private var tray = false
    @State private var icons: [String: CGImage] = [:]
    @State private var dial = Dial.size
    @State private var size0: Float?
    @State private var turn0: Float?
    @Environment(\.dismiss) private var dismiss
    enum Dial: String, CaseIterable { case size = "Size", turn = "Turn", sun = "Light", shadow = "Shadow" }
    init(rec: Recording) { self.rec = rec; _model = StateObject(wrappedValue: CGModel(rec)) }
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button { dismiss() } label: { Image(systemName: "chevron.left") }.accessibilityLabel("Back")
                Spacer()
                if model.chosen != nil, job.progress == nil { Button { model.remove(); Feel.tap() } label: { Image(systemName: "trash") }.accessibilityLabel("Remove this object") }
                Button { tray.toggle(); Feel.tick() } label: { Image(systemName: "plus").rotationEffect(.degrees(tray ? 45 : 0)) }.accessibilityLabel(tray ? "Close" : "Add an object").disabled(model.image == nil || job.progress != nil)
            }.buttonStyle(Floating()).padding(.horizontal, 16).frame(height: 52)
            GeometryReader { g in
                ZStack {
                    if let i = model.image { picture(i, g.size) }
                    else if let e = model.error { Text(e).foregroundStyle(Color.dim).multilineTextAlignment(.center).padding(32) }
                    else { VStack(spacing: 12) { ProgressView(); Text("Reading the light in your video").font(.subheadline).foregroundStyle(Color.dim) } }
                    if let p = job.progress { Color.paper.opacity(0.75); Working(text: "Rendering your video", value: p) }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            VStack(spacing: 12) {
                if job.progress != nil { Button("Cancel") { job.cancel() }.buttonStyle(Big(strong: false)) }
                else if tray { shelf }
                else {
                    FilmStrip(rec: rec, n: $model.n)
                    if model.chosen != nil {
                        HStack(spacing: 0) { ForEach(Dial.allCases, id: \.self) { d in Button { dial = d; Feel.tick() } label: { Text(d.rawValue).font(.subheadline.weight(.semibold)).foregroundStyle(dial == d ? Color.bright : .dim).frame(maxWidth: .infinity, minHeight: 44) }.accessibilityAddTraits(dial == d ? .isSelected : []) } }
                        ruler
                    }
                    if let e = job.error ?? model.importProblem { Text(e).font(.subheadline).foregroundStyle(.orange) }
                    if let file { ShareLink(item: file) { Text("Save or share the video") }.buttonStyle(Big()) }
                    else if model.look.props.isEmpty { Button("Add an object") { tray = true }.buttonStyle(Big()).disabled(model.image == nil) }
                    else { Button("Make the video") { let r = rec, l = model.look; job.run({ p in try await exportCG(r, l, progress: p) }) { file = $0; Feel.done() } }.buttonStyle(Big()) }
                }
            }.padding(.horizontal, 16).padding(.top, 10).padding(.bottom, 8).animation(.settle, value: tray).animation(.settle, value: model.chosen)
        }
        .background(Color.paper).foregroundStyle(Color.chalk)
        .onChange(of: model.look) { file = nil }
        .task { let r = rec; for k in Compositor.builtIn { let i = await Task.detached { Held(Compositor.icon(k, r)) }.value; icons[k] = i.value } }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.usdz, .usd, UTType(filenameExtension: "obj")!, UTType(filenameExtension: "scn")!]) { if case .success(let u) = $0 { model.bring(u); tray = false } }
    }
    @ViewBuilder private var ruler: some View {
        switch dial {
        case .size: Ruler(name: "Size", value: .init(get: { (model.size * 100).rounded() }, set: { model.size = $0 / 100 }), range: 2...200, step: 1, home: rec.info.front ? 8 : 30) { "\(Int($0)) cm" }
        case .turn: Ruler(name: "Turn", value: .init(get: { model.turn }, set: { model.turn = $0 }), range: -180...180, step: 3, home: 0) { "\(Int($0))°" }
        case .sun: Ruler(name: "Light direction", value: .init(get: { model.sun }, set: { model.sun = $0 }), range: -180...180, step: 3, home: 0) { "\(Int($0))°" }
        case .shadow: Ruler(name: "Shadow", value: .init(get: { (model.shadow * 100).rounded() }, set: { model.shadow = $0 / 100 }), range: 0...100, step: 2, home: 60) { "\(Int($0))%" }
        }
    }
    private var shelf: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(Compositor.builtIn, id: \.self) { k in tile(k.capitalized) { if let i = icons[k] { Image(decorative: i, scale: 1).resizable().scaledToFit() } } go: { model.add(k); tray = false; Feel.shot() } }
                tile("Your 3D file") { Image(systemName: "square.and.arrow.down").font(.title2) } go: { importing = true }
            }
        }.frame(height: 146).scrollClipDisabled()
    }
    private func tile(_ t: String, @ViewBuilder _ pic: () -> some View, go: @escaping () -> Void) -> some View {
        Button(action: go) { VStack(spacing: 8) { ZStack { Color.raised; pic().padding(10) }.frame(width: 108, height: 108).clipShape(.rect(cornerRadius: 18)); Text(t).font(.footnote.weight(.medium)).foregroundStyle(Color.dim) } }.buttonStyle(Shutter())
    }
    private func picture(_ i: CGImage, _ box: CGSize) -> some View {
        let k = min(box.width / CGFloat(i.width), box.height / CGFloat(i.height)), w = CGFloat(i.width) * k, h = CGFloat(i.height) * k
        return Image(decorative: i, scale: 1).resizable().frame(width: w, height: h)
            .overlay(alignment: .topLeading) {
                if let r = model.outline, job.progress == nil, file == nil { Corners(closed: 0, arm: 18).stroke(Color.bright, style: .init(lineWidth: 3, lineCap: .round, lineJoin: .round)).shadow(color: .black.opacity(0.5), radius: 2).frame(width: r.width * w, height: r.height * h).offset(x: r.minX * w, y: r.minY * h).allowsHitTesting(false) }
            }
            .clipShape(.rect(cornerRadius: 4)).contentShape(.rect)
            .gesture(DragGesture(minimumDistance: 0).onChanged { d in model.handling = true; let x = d.location.x / w, y = d.location.y / h; if (0...1).contains(x), (0...1).contains(y) { model.move(Float(x), Float(y)) } }.onEnded { _ in model.handling = false; model.refresh(); Feel.tap() })
            .simultaneousGesture(MagnifyGesture().onChanged { v in let s = size0 ?? model.size; size0 = s; model.size = min(2, max(0.02, s * Float(v.magnification))) }.onEnded { _ in size0 = nil })
            .simultaneousGesture(RotateGesture().onChanged { v in let s = turn0 ?? model.turn; turn0 = s; model.turn = remainder(s - Float(v.rotation.degrees), 360) }.onEnded { _ in turn0 = nil })
            .accessibilityLabel("Video frame. Drag to move the object, pinch to size it, twist to turn it.")
    }
}

/// Runs slow work off the main thread and keeps the screen informed.
@MainActor final class Job: ObservableObject {
    @Published var progress: Double?
    @Published var error: String?
    private var task: Task<Void, Never>?
    func run<T: Sendable>(_ work: @escaping @Sendable (@escaping (Double) -> Void) async throws -> T, then: @escaping @MainActor (T) -> Void) {
        guard progress == nil else { return }
        progress = 0; error = nil; UIApplication.shared.isIdleTimerDisabled = true
        task = Task {
            let inner = Task.detached(priority: .userInitiated) { try await work { p in Task { @MainActor in if self.progress != nil { self.progress = p } } } }
            do { then(try await withTaskCancellationHandler { try await inner.value } onCancel: { inner.cancel() }) }
            catch is CancellationError {} catch { self.error = error.localizedDescription }
            progress = nil; UIApplication.shared.isIdleTimerDisabled = false
        }
    }
    func cancel() { task?.cancel() }
}

@MainActor final class CGModel: ObservableObject {
    let rec: Recording
    @Published var image: CGImage?
    @Published var error: String?
    @Published var chosen: UUID?
    @Published var look: Look { didSet { try? JSONEncoder().encode(look).write(to: rec.file("cg.json"), options: .atomic); if look != oldValue { refresh() } } }
    @Published var n = 0 { didSet { if n != oldValue { refresh() } } }
    var handling = false                    // a finger is on it: draw smaller and faster
    private var comp: Held<Compositor>?, busy = false, again = false, photo: (n: Int, img: CGImage)?
    private let q = DispatchQueue(label: "sightline.preview", qos: .userInitiated)

    init(_ r: Recording) {
        rec = r
        look = (try? JSONDecoder().decode(Look.self, from: Data(contentsOf: r.file("cg.json")))) ?? Look()
        chosen = look.props.last?.id
        q.async { [weak self] in
            let c = Result { Held(try Compositor(r)) }
            Task { @MainActor in
                switch c { case .success(let v): self?.comp = v; self?.refresh(); case .failure(let e): self?.error = e.localizedDescription }
                #if DEBUG
                if CommandLine.arguments.contains("-place"), let s = self, s.look.props.isEmpty { s.add("ball"); s.move(0.35, 0.72); s.add("vase"); s.move(0.68, 0.7) }
                #endif
            }
        }
    }
    /// Redraws the current moment; calls while one is being drawn collapse into one more.
    func refresh() {
        guard let comp else { return }
        if busy { again = true; return }
        busy = true
        let n = n, look = look, rec = rec, old = photo, quick = handling
        Task {
            do {
                let p: CGImage = if let old, old.n == n { old.img } else { try await rec.still(n) }
                photo = (n, p)
                image = await withCheckedContinuation { k in q.async { comp.value.set(look); k.resume(returning: comp.value.render(n, over: p, quick: quick)) } } ?? image
            } catch { self.error = error.localizedDescription }
            busy = false
            if again { again = false; refresh() }
        }
    }
    private var i: Int? { look.props.firstIndex { $0.id == chosen } }
    private func value(_ k: WritableKeyPath<Prop, Float>, _ d: Float) -> Float { i.map { look.props[$0][keyPath: k] } ?? d }
    var size: Float { get { value(\.size, 0.3) } set { if let i { look.props[i].size = newValue } } }
    var turn: Float { get { value(\.turn, 0) } set { if let i { look.props[i].turn = newValue } } }
    var sun: Float { get { look.sun ?? comp?.value.brightest.rounded() ?? 0 } set { look.sun = newValue } }
    var shadow: Float { get { look.shadow } set { look.shadow = newValue } }

    func add(_ kind: String) {
        let at = surfacePoint(rec, n, x: 0.5, y: 0.65) ?? surfacePoint(rec, n, x: 0.5, y: 0.5)
        let c = rec.shot(n), fallback = c.position - V3(c.m.columns.2.x, c.m.columns.2.y, c.m.columns.2.z) * 1.5
        let p = at ?? fallback, prop = Prop(kind: kind, at: [p.x, p.y, p.z], size: rec.info.front ? 0.08 : 0.3)
        chosen = prop.id; look.props.append(prop)
    }
    func move(_ x: Float, _ y: Float) {
        guard let i else { return }
        if let p = surfacePoint(rec, n, x: x, y: y) { look.props[i].at = [p.x, p.y, p.z] }
    }
    /// Where the chosen object is in the picture, as fractions, for the corners around it.
    var outline: CGRect? {
        guard let i else { return nil }
        let p = look.props[i], s = rec.shot(n).turned(rec.info.turns), mid = V3(p.at[0], p.at[1] + p.size / 2, p.at[2])
        guard let q = s.project(mid, s.m.inverse) else { return nil }
        let r = CGFloat(s.fx * p.size * 0.66 / q.z), w = CGFloat(s.w), h = CGFloat(s.h)
        return CGRect(x: (CGFloat(q.u) - r) / w, y: (CGFloat(q.v) - r) / h, width: 2 * r / w, height: 2 * r / h)
    }
    func remove() { if let i { look.props.remove(at: i); chosen = look.props.last?.id } }
    func bring(_ u: URL) {
        importProblem = nil
        let ok = u.startAccessingSecurityScopedResource(); defer { if ok { u.stopAccessingSecurityScopedResource() } }
        let name = u.lastPathComponent
        do { try? FileManager.default.removeItem(at: rec.file(name)); try FileManager.default.copyItem(at: u, to: rec.file(name)); _ = try SCNScene(url: rec.file(name)); add(name) }
        catch { try? FileManager.default.removeItem(at: rec.file(name)); importProblem = "That file couldn’t be opened. Try a USDZ." }
    }
    @Published var importProblem: String?
}



// MARK: sending it to other programs

struct Export: View {
    let rec: Recording
    @StateObject private var job = Job()
    @State private var depth = false
    @State private var training = false
    @State private var file: URL?
    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text("Export").font(.system(size: 28, weight: .bold)).tracking(-0.5).accessibilityAddTraits(.isHeader)
            if let p = job.progress { Working(text: "Packing everything", value: p).frame(maxWidth: .infinity, maxHeight: .infinity) }
            else if let file { VStack(spacing: 10) { Image(systemName: "checkmark").font(.system(size: 34, weight: .semibold)).foregroundStyle(Color.bright); Text("Ready").font(.title3.weight(.semibold)); Text(size(file)).foregroundStyle(Color.dim) }.frame(maxWidth: .infinity, maxHeight: .infinity) }
            else {
                VStack(spacing: 0) {
                    line("Blender scene", "Tracked camera, scan, points and video", on: .constant(true)).allowsHitTesting(false).accessibilityHint("Always included")
                    line("Depth for each frame", "For compositing", on: $depth)
                    line("Splat training set", "Photos and cameras for Nerfstudio", on: $training)
                }
                if let e = job.error { Text(e).font(.subheadline).foregroundStyle(.orange) }
                Spacer(minLength: 0)
            }
            if let file { ShareLink(item: file) { Text("Save or share") }.buttonStyle(Big()) }
            else if job.progress == nil { Button("Export") { let r = rec, d = depth, t = training; job.run({ p in try await exportScene(r, depthPictures: d, trainingImages: t, progress: p) }) { file = $0; Feel.done() } }.buttonStyle(Big()) }
        }.padding(20).padding(.top, 8).foregroundStyle(Color.chalk)
    }
    private func line(_ t: String, _ s: String, on: Binding<Bool>) -> some View {
        Button { on.wrappedValue.toggle(); Feel.tick() } label: {
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 2) { Text(t).font(.body.weight(.semibold)).foregroundStyle(Color.chalk); Text(s).font(.subheadline).foregroundStyle(Color.dim) }
                Spacer(); Image(systemName: on.wrappedValue ? "checkmark.circle.fill" : "circle").font(.title2).foregroundStyle(on.wrappedValue ? Color.bright : .dim)
            }.frame(minHeight: 64).contentShape(.rect)
        }.buttonStyle(.plain).accessibilityAddTraits(on.wrappedValue ? .isSelected : [])
    }
    private func size(_ u: URL) -> String { ByteCountFormatter.string(fromByteCount: Int64((try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0), countStyle: .file) }
}
