import ARKit
import SceneKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: the list of recordings

struct Shelf: View {
    let close: () -> Void
    @State private var items = Recording.all()
    @State private var path: [Recording] = []
    @State private var record = false
    @State private var remove: Recording?
    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if items.isEmpty {
                    VStack(spacing: 14) {
                        Image(systemName: "cube.transparent").font(.system(size: 52, weight: .light)).foregroundStyle(Color.bright)
                        Text("Record a place in 3D").font(.title2.weight(.semibold))
                        Text("Sightline saves the video together with real distances and the phone’s path. Use it for a 3D scan, to add CG objects, or in Blender.").foregroundStyle(Color.dim).multilineTextAlignment(.center)
                    }.padding(32).frame(maxHeight: .infinity)
                } else {
                    List(items) { r in
                        NavigationLink(value: r) {
                            HStack(spacing: 14) {
                                Thumb(rec: r)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(r.info.name).font(.body.weight(.semibold))
                                    Text("\(length(r)) · \(r.info.front ? "Front, TrueDepth" : r.has("mesh.ply") ? "Back, LiDAR" : "Back")").font(.subheadline).foregroundStyle(Color.dim)
                                }
                            }
                        }.listRowBackground(Color.paper)
                        .swipeActions { Button("Delete", role: .destructive) { remove = r } }
                    }.listStyle(.plain)
                }
            }
            .frame(maxWidth: .infinity).background(Color.paper)
            .safeAreaInset(edge: .bottom) { Button { record = true } label: { Label("Record in 3D", systemImage: "record.circle") }.buttonStyle(Big()).padding(16).background(Color.paper) }
            .navigationTitle("3D").toolbar { ToolbarItem(placement: .topBarLeading) { Button("Photos", systemImage: "camera", action: close).labelStyle(.titleAndIcon) } }
            .navigationDestination(for: Recording.self) { Detail(rec: $0) }
        }
        .fullScreenCover(isPresented: $record) { RecordScreen { r in record = false; items = Recording.all(); if let r { path = [r] } } }
        .confirmationDialog("Delete this recording? This can’t be undone.", isPresented: .init(get: { remove != nil }, set: { if !$0 { remove = nil } }), titleVisibility: .visible) {
            Button("Delete", role: .destructive) { remove?.delete(); items = Recording.all() }
        }
        #if DEBUG
        .task {
            let a = CommandLine.arguments
            guard a.contains("-demo") else { return }
            if items.isEmpty, let r = try? await Demo.make() { items = [r] }
            if a.contains("-open"), let r = items.first { path = [r] }
            if a.contains("-record") { record = true }
        }
        #endif
    }
    private func length(_ r: Recording) -> String { let s = Int((Double(r.info.frames) / r.info.fps).rounded()); return s < 60 ? "\(s) s" : "\(s / 60) min \(s % 60) s" }
}

struct Thumb: View {
    let rec: Recording
    @State private var img: CGImage?
    var body: some View {
        ZStack { Color.raised; if let img { Image(decorative: img, scale: 1).resizable().scaledToFill() } }
            .frame(width: 60, height: 76).clipShape(.rect(cornerRadius: 8)).task { img = try? await rec.still(0, maxSide: 240) }
    }
}

// MARK: recording

struct ARPreview: UIViewRepresentable {
    let rec: Recorder
    func makeUIView(context: Context) -> ARSCNView {
        let v = ARSCNView(); v.session = rec.session; v.delegate = rec; v.automaticallyUpdatesLighting = false; v.rendersCameraGrain = false
        rec.session.delegate = rec          // the view must not take over the frames
        return v
    }
    func updateUIView(_ v: ARSCNView, context: Context) {}
}

struct RecordScreen: View {
    let done: (Recording?) -> Void
    @StateObject private var rec = Recorder()
    @Environment(\.scenePhase) private var phase
    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            ARPreview(rec: rec).ignoresSafeArea()
            VStack(spacing: 12) {
                HStack {
                    Button { done(nil) } label: { Image(systemName: "xmark").font(.title3.weight(.semibold)).frame(width: 48, height: 48).background(.black.opacity(0.55), in: .circle) }.accessibilityLabel("Close").opacity(rec.recording ? 0 : 1).disabled(rec.recording)
                    Spacer()
                    Text(rec.recording ? String(format: "%d:%02d", rec.seconds / 60, rec.seconds % 60) : rec.front ? "Front, TrueDepth" : Recorder.hasLidar ? "Back, LiDAR" : "Back, no LiDAR")
                        .font(.subheadline.weight(.semibold).monospacedDigit()).padding(.horizontal, 14).frame(height: 36).background(rec.recording ? Color.red : .black.opacity(0.55), in: .capsule)
                    Spacer(); Color.clear.frame(width: 48, height: 48)
                }
                Spacer()
                if let t = rec.problem ?? rec.hint ?? (rec.recording ? nil : tip) {
                    Text(t).font(.subheadline.weight(.medium)).multilineTextAlignment(.center).padding(.horizontal, 16).padding(.vertical, 10).background(.black.opacity(0.65), in: .rect(cornerRadius: 12))
                }
                HStack {
                    Color.clear.frame(width: 56, height: 56)
                    Spacer()
                    Button { rec.toggle() } label: {
                        ZStack { Circle().stroke(.white, lineWidth: 5).frame(width: 78, height: 78); RoundedRectangle(cornerRadius: rec.recording ? 8 : 32).fill(.red).frame(width: rec.recording ? 32 : 64, height: rec.recording ? 32 : 64) }
                    }.accessibilityLabel(rec.recording ? "Stop" : "Record").animation(.snappy(duration: 0.2), value: rec.recording)
                    Spacer()
                    Button { rec.flip() } label: { Image(systemName: "arrow.triangle.2.circlepath.camera").font(.title2).frame(width: 56, height: 56).background(.black.opacity(0.55), in: .circle) }
                        .accessibilityLabel("Switch camera").opacity(rec.recording || !Recorder.hasTrueDepth ? 0 : 1).disabled(rec.recording || !Recorder.hasTrueDepth)
                }
            }.padding(16).foregroundStyle(.white)
        }
        .statusBarHidden().onAppear { rec.run() }.onDisappear { rec.pause() }
        .onChange(of: rec.saved) { if let r = rec.saved { done(r) } }
        .onChange(of: phase) { if phase == .background { rec.stop() } }
    }
    private var tip: String? { rec.front ? "Best within about 1 metre." : Recorder.hasLidar ? "Walk slowly. LiDAR reaches about 5 metres; lines show what has been scanned." : "This phone has no LiDAR, so only the camera path is recorded." }
}

// MARK: one recording

struct Detail: View {
    let rec: Recording
    enum Tab: String, CaseIterable { case scene = "3D scene", cg = "Add CG", export = "Export" }
    @State private var tab: Tab = {
        #if DEBUG
        if CommandLine.arguments.contains("-cg") { return .cg }
        if CommandLine.arguments.contains("-export") { return .export }
        #endif
        return .scene
    }()
    var body: some View {
        VStack(spacing: 0) {
            Picker("View", selection: $tab) { ForEach(Tab.allCases, id: \.self) { Text($0.rawValue) } }.pickerStyle(.segmented).padding(.horizontal, 16).padding(.vertical, 8)
            switch tab { case .scene: SceneTab(rec: rec); case .cg: CGTab(rec: rec); case .export: ExportTab(rec: rec) }
        }
        .background(Color.paper).navigationTitle(rec.info.name).navigationBarTitleDisplayMode(.inline)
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
struct Working: View {
    let text: String, value: Double
    var body: some View { VStack(spacing: 10) { ProgressView(value: value); Text("\(text), \(Int(value * 100))%").font(.subheadline.monospacedDigit()).foregroundStyle(Color.dim) }.padding(24) }
}

struct SceneTab: View {
    let rec: Recording
    @StateObject private var job = Job()
    @State private var scene: SCNScene?
    @State private var surface = false
    var body: some View {
        ZStack(alignment: .bottom) {
            if let scene {
                SceneView(scene: scene, pointOfView: scene.rootNode.childNode(withName: "eye", recursively: false), options: [.allowsCameraControl]).ignoresSafeArea(edges: .bottom).accessibilityLabel("3D scene. Drag to turn, pinch to zoom, two fingers to move.")
                if rec.has("scan.ply") {
                    Picker("Show", selection: $surface) { Text("Points").tag(false); Text("Surface").tag(true) }.pickerStyle(.segmented).frame(width: 220).padding(10).background(.black.opacity(0.5), in: .rect(cornerRadius: 14)).padding(.bottom, 12)
                }
            } else if let p = job.progress { Working(text: "Building the 3D scene", value: p).frame(maxHeight: .infinity) }
            else if let e = job.error { Text(e).foregroundStyle(Color.dim).multilineTextAlignment(.center).padding(32).frame(maxHeight: .infinity) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear(perform: load).onChange(of: surface) { scene = nil; load() }
    }
    private func load() {
        let rec = rec, surface = surface
        job.run({ p in
            if !rec.has("points.ply") { try buildScan(rec, progress: p) }
            return Held(try viewer(rec, try Mesh(ply: rec.file(surface ? "scan.ply" : "points.ply"))))
        }) { scene = $0.value }
    }
}
struct Held<T>: @unchecked Sendable { let value: T; init(_ v: T) { value = v } }

/// The scan, the path the phone took, and a camera that starts just behind where recording began.
func viewer(_ rec: Recording, _ mesh: Mesh) throws -> SCNScene {
    let s = SCNScene(); s.background.contents = UIColor(Color.paper)
    let col = mesh.c.map { $0.linear }
    let colours = SCNGeometrySource(data: col.withUnsafeBytes { Data($0) }, semantic: .color, vectorCount: col.count, usesFloatComponents: true, componentsPerVector: 3, bytesPerComponent: 4, dataOffset: 0, dataStride: MemoryLayout<V3>.stride)
    let v = SCNGeometrySource(data: mesh.v.withUnsafeBytes { Data($0) }, semantic: .vertex, vectorCount: mesh.v.count, usesFloatComponents: true, componentsPerVector: 3, bytesPerComponent: 4, dataOffset: 0, dataStride: MemoryLayout<V3>.stride)
    let e: SCNGeometryElement
    if mesh.f.isEmpty {
        e = SCNGeometryElement(indices: Array(0..<UInt32(mesh.v.count)), primitiveType: .point)
        e.pointSize = rec.info.front ? 0.004 : 0.016; e.minimumPointScreenSpaceRadius = 1; e.maximumPointScreenSpaceRadius = 12
    } else { e = SCNGeometryElement(indices: mesh.f, primitiveType: .triangles) }
    let g = SCNGeometry(sources: [v, colours], elements: [e]), m = SCNMaterial(); m.lightingModel = .constant; m.isDoubleSided = true; g.materials = [m]
    s.rootNode.addChildNode(SCNNode(geometry: g))

    let path = stride(from: 0, to: rec.frames.count, by: max(1, rec.frames.count / 400)).map { SCNVector3(rec.shot($0).position) }
    if path.count > 1 {
        let l = SCNGeometry(sources: [SCNGeometrySource(vertices: path)], elements: [SCNGeometryElement(indices: (0..<UInt32(path.count - 1)).flatMap { [$0, $0 + 1] }, primitiveType: .line)]), lm = SCNMaterial()
        lm.lightingModel = .constant; lm.diffuse.contents = UIColor.orange; l.materials = [lm]
        s.rootNode.addChildNode(SCNNode(geometry: l))
    }
    let first = rec.shot(0).turned(rec.info.turns), eye = SCNNode(), cam = SCNCamera()
    cam.zNear = 0.01; cam.zFar = 200; cam.fieldOfView = 60; eye.camera = cam; eye.name = "eye"
    let ahead = V3(first.m.columns.2.x, first.m.columns.2.y, first.m.columns.2.z), dist: Float = rec.info.front ? 0.25 : 0.8
    eye.simdPosition = first.position + ahead * dist + V3(0, dist * 0.5, 0)
    eye.simdLook(at: first.position - ahead * (rec.info.front ? 0.4 : 1.5), up: V3(0, 1, 0), localFront: V3(0, 0, -1))
    s.rootNode.addChildNode(eye)
    return s
}

// MARK: adding CG

struct CGTab: View {
    let rec: Recording
    @StateObject private var job = Job()
    @StateObject private var model: CGModel
    @State private var file: URL?
    @State private var importing = false
    init(rec: Recording) { self.rec = rec; _model = StateObject(wrappedValue: CGModel(rec)) }
    var body: some View {
        VStack(spacing: 10) {
            GeometryReader { g in
                ZStack {
                    if let i = model.image {
                        Image(decorative: i, scale: 1).resizable().scaledToFit().frame(width: g.size.width, height: g.size.height)
                            .contentShape(.rect).gesture(DragGesture(minimumDistance: 0).onChanged { place($0.location, g.size, i) }.onEnded { place($0.location, g.size, i) })
                            .accessibilityLabel("Video frame. Tap where the object should stand.")
                    } else if let e = model.error { Text(e).foregroundStyle(Color.dim).multilineTextAlignment(.center).padding(32) } else { ProgressView("Reading the light in your video") }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            if let p = job.progress { Working(text: "Making the video", value: p); Button("Cancel") { job.cancel() }.buttonStyle(Big(strong: false)).padding(.horizontal, 16) }
            else {
                Slider(value: .init(get: { Double(model.n) }, set: { model.n = Int($0); model.refresh() }), in: 0...Double(max(1, rec.frames.count - 1))).padding(.horizontal, 16).accessibilityLabel("Moment in the video")
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(Compositor.builtIn, id: \.self) { k in chip(k.capitalized, "plus") { model.add(k) } }
                        chip("3D file", "square.and.arrow.down") { importing = true }
                        ForEach(model.look.props) { p in
                            Button { model.chosen = p.id } label: { Text(p.kind.hasSuffix("usdz") ? "Model" : p.kind.capitalized).font(.subheadline.weight(.semibold)).padding(.horizontal, 14).frame(height: 44).background(model.chosen == p.id ? Color.bright : .raised, in: .capsule).foregroundStyle(model.chosen == p.id ? Color.ink : .chalk) }
                        }
                    }.padding(.horizontal, 16)
                }
                if model.chosen != nil {
                    Grid(alignment: .leading, verticalSpacing: 2) {
                        row("Size", $model.size, 0.02...2, "\(Int(model.size * 100)) cm"); row("Turn", $model.turn, 0...360, "\(Int(model.turn))°")
                        row("Light", $model.sun, -180...180, "\(Int(model.sun))°"); row("Shadow", $model.shadow, 0...1, "\(Int(model.shadow * 100))%")
                    }.padding(.horizontal, 16)
                } else if model.image != nil { Text("Add an object, then tap where it should stand.").font(.subheadline).foregroundStyle(Color.dim) }
                if let e = job.error ?? model.importProblem { Text(e).font(.subheadline).foregroundStyle(.orange) }
                HStack(spacing: 10) {
                    if model.chosen != nil { Button { model.remove() } label: { Image(systemName: "trash") }.buttonStyle(Big(strong: false)).frame(width: 60).accessibilityLabel("Remove this object") }
                    if let file { ShareLink(item: file) { Label("Save or share", systemImage: "square.and.arrow.up") }.buttonStyle(Big()) }
                    else { Button("Make the video") { let r = rec, l = model.look; job.run({ p in try await exportCG(r, l, progress: p) }) { file = $0 } }.buttonStyle(Big()).disabled(model.look.props.isEmpty).opacity(model.look.props.isEmpty ? 0.4 : 1) }
                }.padding(.horizontal, 16)
            }
        }.padding(.bottom, 10)
        .onChange(of: model.look) { file = nil }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.usdz, .usd, UTType(filenameExtension: "obj")!, UTType(filenameExtension: "scn")!]) { if case .success(let u) = $0 { model.bring(u) } }
    }
    private func chip(_ t: String, _ i: String, _ f: @escaping () -> Void) -> some View {
        Button(action: f) { Label(t, systemImage: i).font(.subheadline.weight(.semibold)).padding(.horizontal, 12).frame(height: 44).overlay(Capsule().stroke(Color.dim.opacity(0.5))).foregroundStyle(Color.chalk) }.disabled(model.image == nil)
    }
    private func row(_ t: String, _ v: Binding<Float>, _ r: ClosedRange<Float>, _ s: String) -> some View {
        GridRow { Text(t); Slider(value: v, in: r).accessibilityLabel(t); Text(s).monospacedDigit().frame(width: 60, alignment: .trailing) }.font(.subheadline).foregroundStyle(Color.dim)
    }
    private func place(_ p: CGPoint, _ box: CGSize, _ i: CGImage) {
        let k = min(box.width / CGFloat(i.width), box.height / CGFloat(i.height)), w = CGFloat(i.width) * k, h = CGFloat(i.height) * k
        let x = (p.x - (box.width - w) / 2) / w, y = (p.y - (box.height - h) / 2) / h
        if (0...1).contains(x), (0...1).contains(y) { model.move(Float(x), Float(y)) }
    }
}

@MainActor final class CGModel: ObservableObject {
    let rec: Recording
    @Published var image: CGImage?
    @Published var error: String?
    @Published var chosen: UUID?
    @Published var look: Look { didSet { try? JSONEncoder().encode(look).write(to: rec.file("cg.json"), options: .atomic); if look != oldValue { refresh() } } }
    var n = 0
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
                if CommandLine.arguments.contains("-cg"), let s = self, s.look.props.isEmpty { s.add("ball"); s.move(0.35, 0.72); s.add("vase"); s.move(0.68, 0.7) }
                #endif
            }
        }
    }
    /// Redraws the current moment; calls while one is being drawn collapse into one more.
    func refresh() {
        guard let comp else { return }
        if busy { again = true; return }
        busy = true
        let n = n, look = look, rec = rec, old = photo
        Task {
            do {
                let p: CGImage = if let old, old.n == n { old.img } else { try await rec.still(n) }
                photo = (n, p)
                image = await withCheckedContinuation { k in q.async { comp.value.set(look); k.resume(returning: comp.value.render(n, over: p)) } } ?? image
            } catch { self.error = error.localizedDescription }
            busy = false
            if again { again = false; refresh() }
        }
    }
    private var i: Int? { look.props.firstIndex { $0.id == chosen } }
    private func value(_ k: WritableKeyPath<Prop, Float>, _ d: Float) -> Float { i.map { look.props[$0][keyPath: k] } ?? d }
    var size: Float { get { value(\.size, 0.3) } set { if let i { look.props[i].size = newValue } } }
    var turn: Float { get { value(\.turn, 0) } set { if let i { look.props[i].turn = newValue } } }
    var sun: Float { get { look.sun ?? 0 } set { look.sun = newValue } }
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

// MARK: exporting

struct ExportTab: View {
    let rec: Recording
    @StateObject private var job = Job()
    @State private var depth = false
    @State private var training = false
    @State private var file: URL?
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("One zip for Blender, Unreal, After Effects and others.").font(.title3.weight(.semibold))
                Text("It holds the upright video, the tracked camera with the scan in one scene file, coloured points, and tracking data for every frame. A read-me inside explains the Blender steps.").foregroundStyle(Color.dim)
                Toggle(isOn: $depth) { VStack(alignment: .leading) { Text("Depth pictures"); Text("One 16-bit image per frame, for compositing").font(.subheadline).foregroundStyle(Color.dim) } }
                Toggle(isOn: $training) { VStack(alignment: .leading) { Text("Splat training pictures"); Text("Up to 200 photos with cameras, for Nerfstudio").font(.subheadline).foregroundStyle(Color.dim) } }
                if let e = job.error { Text(e).foregroundStyle(.orange) }
                if let p = job.progress { Working(text: "Exporting", value: p) }
                else if let file { ShareLink(item: file) { Label("Save or share the zip", systemImage: "square.and.arrow.up") }.buttonStyle(Big()) }
                else { Button("Make the zip") { let r = rec, d = depth, t = training; job.run({ p in try await exportScene(r, depthPictures: d, trainingImages: t, progress: p) }) { file = $0 } }.buttonStyle(Big()) }
            }.padding(20)
        }.onChange(of: depth) { file = nil }.onChange(of: training) { file = nil }
    }
}
