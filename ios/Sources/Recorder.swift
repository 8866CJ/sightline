import ARKit
import AVFoundation
import SwiftUI

/// Records video, sound, depth and the phone's path. Back: LiDAR. Front: TrueDepth, with the back camera tracking the room.
final class Recorder: NSObject, ObservableObject, ARSessionDelegate, ARSCNViewDelegate {
    @Published var front = false
    @Published var recording = false
    @Published var seconds = 0
    @Published var hint: String?
    @Published var problem: String?
    @Published var saved: Recording?
    @Published var metres: Float?           // to whatever is in the middle of the picture
    @Published var ready = false            // tracking is solid

    let session = ARSession()
    static var hasLidar: Bool { ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth) }
    static var hasTrueDepth: Bool { ARFaceTrackingConfiguration.isSupported }

    private let q = DispatchQueue(label: "sightline.record", qos: .userInitiated)
    private let fps = 30.0
    // Everything below is touched only on q.
    private var take: Take?
    private var sound = false

    private final class Take {
        let dir: URL, writer: AVAssetWriter, video: AVAssetWriterInput, audio: AVAssetWriterInput?, adaptor: AVAssetWriterInputPixelBufferAdaptor
        let lines: FileHandle, depth: FileHandle
        var info: Info, start = 0.0, last = -1.0, offset = 0, started = false, pending = false, meshes: [ARMeshAnchor] = []
        init(front: Bool, frame: ARFrame, fps: Double, sound: Bool) throws {
            let stamp = Date(), f = DateFormatter()
            f.dateFormat = "yyyy-MM-dd HH.mm.ss"
            dir = Recording.root.appending(path: f.string(from: stamp))
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let px = frame.capturedImage
            info = Info(created: stamp, name: (front ? "Front " : "Scan ") + f.string(from: stamp).suffix(8), front: front, w: CVPixelBufferGetWidth(px), h: CVPixelBufferGetHeight(px), fps: fps)
            writer = try AVAssetWriter(outputURL: dir.appending(path: "video.mov"), fileType: .mov)
            writer.movieFragmentInterval = CMTime(seconds: 5, preferredTimescale: 600)   // a crash loses seconds, not the take
            video = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.hevc, AVVideoWidthKey: info.w, AVVideoHeightKey: info.h,
                AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: info.w * info.h * 12, AVVideoAllowFrameReorderingKey: false]])
            video.expectsMediaDataInRealTime = true
            adaptor = .init(assetWriterInput: video, sourcePixelBufferAttributes: nil)
            writer.add(video)
            if sound {
                let a = AVAssetWriterInput(mediaType: .audio, outputSettings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44100, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 128_000])
                a.expectsMediaDataInRealTime = true; writer.add(a); audio = a
            } else { audio = nil }
            for n in ["frames.jsonl", "depth.bin"] { FileManager.default.createFile(atPath: dir.appending(path: n).path, contents: nil) }
            lines = try FileHandle(forWritingTo: dir.appending(path: "frames.jsonl")); depth = try FileHandle(forWritingTo: dir.appending(path: "depth.bin"))
            guard writer.startWriting() else { throw writer.error ?? Trouble("The recording couldn't start.") }
        }
    }

    override init() { super.init(); session.delegate = self; session.delegateQueue = q }

    // MARK: running

    func run() {
        guard ARWorldTrackingConfiguration.isSupported else { problem = "This device can't track its position."; return }
        AVCaptureDevice.requestAccess(for: .video) { ok in
            guard ok else { return DispatchQueue.main.async { self.problem = "Camera access is off. Turn it on in Settings, Privacy & Security, Camera, Sightline." } }
            AVCaptureDevice.requestAccess(for: .audio) { mic in
                DispatchQueue.main.async { self.q.async { self.sound = mic }; self.start(mic: mic) }
            }
        }
    }
    private func start(mic: Bool) {
        problem = nil
        let c: ARConfiguration
        if front {
            guard Self.hasTrueDepth else { front = false; return start(mic: mic) }
            let f = ARFaceTrackingConfiguration()
            if ARFaceTrackingConfiguration.supportsWorldTracking { f.isWorldTrackingEnabled = true }
            f.maximumNumberOfTrackedFaces = 1
            // The depth picture is 4:3, so use a video format of the same shape: the two then cover the same view.
            if let v = ARFaceTrackingConfiguration.supportedVideoFormats.filter({ abs($0.imageResolution.width / $0.imageResolution.height - 4 / 3) < 0.01 }).max(by: { $0.imageResolution.width < $1.imageResolution.width }) { f.videoFormat = v }
            c = f
        } else {
            let w = ARWorldTrackingConfiguration()
            if Self.hasLidar { w.frameSemantics = .sceneDepth }
            if ARWorldTrackingConfiguration.supportsSceneReconstruction(.mesh) { w.sceneReconstruction = .mesh }
            c = w
        }
        c.providesAudioData = mic
        session.run(c, options: [.resetTracking, .removeExistingAnchors, .resetSceneReconstruction])
        UIApplication.shared.isIdleTimerDisabled = true
    }
    func pause() { stop(); q.async { self.session.pause() }; UIApplication.shared.isIdleTimerDisabled = false }
    func flip() { guard !recording else { return }; front.toggle(); run() }

    func toggle() { recording ? stop() : begin() }
    private func begin() {
        if let free = try? Recording.root.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage, free < 1_000_000_000 {
            problem = "Your phone is almost full. Free up at least 1 GB to record."; return
        }
        let side = front
        q.async {
            guard self.take == nil, let f = self.session.currentFrame else { return }
            do {
                self.take = try Take(front: side, frame: f, fps: self.fps, sound: self.sound)
                DispatchQueue.main.async { self.recording = true; self.seconds = 0; UIImpactFeedbackGenerator(style: .medium).impactOccurred() }
            } catch { self.fail(error) }
        }
    }
    func stop() {
        q.async {
            guard let t = self.take else { return }
            self.take = nil
            let mesh = (self.session.currentFrame?.anchors ?? []).compactMap { $0 as? ARMeshAnchor }
            try? t.lines.close(); try? t.depth.close()
            t.video.markAsFinished(); t.audio?.markAsFinished()
            DispatchQueue.main.async { self.recording = false; UIImpactFeedbackGenerator(style: .light).impactOccurred() }
            guard t.started, t.info.frames > 5 else { t.writer.cancelWriting(); try? FileManager.default.removeItem(at: t.dir); return self.fail(Trouble("That was too short to keep.")) }
            let raw = Mesh(anchors: t.info.front ? [] : mesh)
            t.writer.finishWriting {
                do {
                    guard t.writer.status == .completed else { throw t.writer.error ?? Trouble("The recording couldn't be saved.") }
                    if !raw.f.isEmpty { try raw.write(to: t.dir.appending(path: "mesh.ply")) }
                    try JSONEncoder().encode(t.info).write(to: t.dir.appending(path: "info.json"))
                    let r = Recording(dir: t.dir)
                    DispatchQueue.main.async { self.saved = r }
                } catch { self.fail(error) }
            }
        }
    }
    private func fail(_ e: Error) { DispatchQueue.main.async { self.problem = e.localizedDescription; self.recording = false } }

    // MARK: frames

    func session(_ s: ARSession, didUpdate f: ARFrame) {
        let say: String? = switch f.camera.trackingState {
        case .limited(.excessiveMotion): "Move slower"
        case .limited(.insufficientFeatures): "Not enough detail here. Point at something with texture."
        case .limited(.initializing): "Getting its bearings. Move the phone a little."
        case .limited(.relocalizing): "Finding its place again"
        case .notAvailable: "Starting"
        default: nil
        }
        if say != hintNow { hintNow = say; DispatchQueue.main.async { self.hint = say } }
        if f.timestamp - lastLook > 0.12 {
            lastLook = f.timestamp
            let m = f.sceneDepth.flatMap { Self.middle($0.depthMap) } ?? f.capturedDepthData.flatMap { Self.middle($0.converting(toDepthDataType: kCVPixelFormatType_DepthFloat32).depthDataMap) }
            DispatchQueue.main.async { if m != nil || !self.front { self.metres = m }; if self.ready != (say == nil) { self.ready = say == nil } }
        }
        guard let t = take, f.timestamp - t.last > 1 / fps - 0.006, t.video.isReadyForMoreMediaData else { return }   // the camera can run at 60; keep 30
        if !t.started {
            t.started = true; t.start = f.timestamp
            t.writer.startSession(atSourceTime: Self.time(f.timestamp))
            t.info.turns = Shot(fx: 1, fy: 1, cx: 0, cy: 0, w: 1, h: 1, m: f.camera.transform).turnsToUpright
        }
        guard t.adaptor.append(f.capturedImage, withPresentationTime: Self.time(f.timestamp)) else { let e = t.writer.error; stop(); return fail(e ?? Trouble("The recording stopped. The phone may be full.")) }
        t.last = f.timestamp
        let k = f.camera.intrinsics
        var ok = false
        if case .normal = f.camera.trackingState { ok = true }
        var meta = FrameMeta(t: f.timestamp - t.start, k: [k[0][0], k[1][1], k[2][0], k[2][1]], m: f.camera.transform.flat, ok: ok)
        if let face = f.anchors.lazy.compactMap({ $0 as? ARFaceAnchor }).first(where: \.isTracked) {
            meta.face = face.transform.flat
            meta.shapes = Dictionary(uniqueKeysWithValues: face.blendShapes.map { ($0.key.rawValue, ($0.value.floatValue * 1000).rounded() / 1000) })
        }
        do {
            if let d = f.sceneDepth.flatMap({ Self.read($0.depthMap, $0.confidenceMap) }) ?? f.capturedDepthData.flatMap({ Self.read($0.converting(toDepthDataType: kCVPixelFormatType_DepthFloat32).depthDataMap, nil) }) {
                let p = d.packed()
                try t.depth.write(contentsOf: p)
                meta.d = [t.offset, p.count]; t.offset += p.count
            }
            try t.lines.write(contentsOf: JSONEncoder().encode(meta) + Data([10]))
        } catch { stop(); return fail(Trouble("The recording stopped. The phone may be full.")) }
        t.info.frames += 1
        let s = Int(f.timestamp - t.start)
        if s != secondsNow { secondsNow = s; DispatchQueue.main.async { self.seconds = s } }
    }
    private var hintNow: String?, secondsNow = 0, lastLook = 0.0
    static func middle(_ d: CVPixelBuffer) -> Float? {
        CVPixelBufferLockBaseAddress(d, .readOnly); defer { CVPixelBufferUnlockBaseAddress(d, .readOnly) }
        guard let b = CVPixelBufferGetBaseAddress(d) else { return nil }
        let v = (b + CVPixelBufferGetHeight(d) / 2 * CVPixelBufferGetBytesPerRow(d)).assumingMemoryBound(to: Float32.self)[CVPixelBufferGetWidth(d) / 2]
        return v.isFinite && v > 0 ? v : nil
    }

    func session(_ s: ARSession, didOutputAudioSampleBuffer b: CMSampleBuffer) {
        guard let t = take, t.started, let a = t.audio, a.isReadyForMoreMediaData, CMSampleBufferGetPresentationTimeStamp(b).seconds >= t.start else { return }
        if a.append(b) { t.info.audio = true }
    }
    func session(_ s: ARSession, didFailWithError e: Error) { stop(); fail(e) }
    func sessionWasInterrupted(_ s: ARSession) { stop() }     // a call or another app: keep what there is

    private static func time(_ t: Double) -> CMTime { CMTime(seconds: t, preferredTimescale: 600_000) }

    static func read(_ d: CVPixelBuffer, _ c: CVPixelBuffer?) -> DepthMap? {
        CVPixelBufferLockBaseAddress(d, .readOnly); defer { CVPixelBufferUnlockBaseAddress(d, .readOnly) }
        if let c { CVPixelBufferLockBaseAddress(c, .readOnly) }
        defer { if let c { CVPixelBufferUnlockBaseAddress(c, .readOnly) } }
        guard let base = CVPixelBufferGetBaseAddress(d) else { return nil }
        let w = CVPixelBufferGetWidth(d), h = CVPixelBufferGetHeight(d), row = CVPixelBufferGetBytesPerRow(d)
        var mm = [UInt16](repeating: 0, count: w * h), conf = [UInt8](repeating: 0, count: w * h)
        for y in 0..<h {
            let p = (base + y * row).assumingMemoryBound(to: Float32.self)
            let q = c.flatMap { CVPixelBufferGetBaseAddress($0).map { b in (b + y * CVPixelBufferGetBytesPerRow(c!)).assumingMemoryBound(to: UInt8.self) } }
            for x in 0..<w where p[x].isFinite && p[x] > 0 && p[x] < 60 { mm[y * w + x] = UInt16(p[x] * 1000); conf[y * w + x] = q?[x] ?? 2 }
        }
        return DepthMap(w: w, h: h, mm: mm, conf: conf)
    }

    // MARK: showing what has been scanned, as the same points the finished scan is made of

    func renderer(_ r: SCNSceneRenderer, nodeFor a: ARAnchor) -> SCNNode? { a is ARMeshAnchor ? SCNNode() : nil }
    func renderer(_ r: SCNSceneRenderer, didUpdate node: SCNNode, for a: ARAnchor) { draw(a, node) }
    func renderer(_ r: SCNSceneRenderer, didAdd node: SCNNode, for a: ARAnchor) { draw(a, node) }
    private func draw(_ a: ARAnchor, _ node: SCNNode) {
        guard let g = (a as? ARMeshAnchor)?.geometry else { return }
        let v = SCNGeometrySource(buffer: g.vertices.buffer, vertexFormat: g.vertices.format, semantic: .vertex, vertexCount: g.vertices.count, dataOffset: g.vertices.offset, dataStride: g.vertices.stride)
        let e = SCNGeometryElement(indices: Array(0..<UInt32(g.vertices.count)), primitiveType: .point)
        e.pointSize = 0.012; e.minimumPointScreenSpaceRadius = 1; e.maximumPointScreenSpaceRadius = 4
        let s = SCNGeometry(sources: [v], elements: [e]), m = SCNMaterial()
        m.lightingModel = .constant; m.diffuse.contents = UIColor(Color.bright).withAlphaComponent(0.9)
        s.materials = [m]; node.geometry = s
    }
}

extension Mesh {
    init(anchors: [ARMeshAnchor]) {
        self.init()
        for a in anchors {
            let g = a.geometry, base = UInt32(v.count), p = g.vertices.buffer.contents() + g.vertices.offset
            for i in 0..<g.vertices.count {
                let q = (p + i * g.vertices.stride).assumingMemoryBound(to: Float.self), w = a.transform * SIMD4(q[0], q[1], q[2], 1)
                v.append(V3(w.x, w.y, w.z))
            }
            let idx = g.faces.buffer.contents().assumingMemoryBound(to: UInt32.self)   // ARKit meshes use 4-byte indices
            for i in 0..<(g.faces.count * 3) { f.append(base + idx[i]) }
        }
    }
}
