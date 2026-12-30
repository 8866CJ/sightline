import AVFoundation
import CoreImage
import simd

/// One recording is a folder in Documents/Recordings:
///   info.json, video.mov (as the sensor sees it), frames.jsonl (line n = video frame n), depth.bin, mesh.ply,
///   and later points.ply / scan.ply (built from it) and cg.json (objects placed in it).
struct Info: Codable {
    var created = Date()
    var name = ""
    var front = false
    var w = 0, h = 0            // recorded picture, lying on its side when the phone was upright
    var turns = 1               // clockwise quarter turns that make it upright
    var fps = 30.0
    var frames = 0
    var audio = false
}

struct FrameMeta: Codable {
    var t: Double               // seconds from the start
    var k: [Float]              // fx fy cx cy
    var m: [Float]              // camera to world, column by column
    var ok: Bool                // ARKit was sure of the position
    var d: [Int]?               // offset and length in depth.bin
    var face: [Float]?          // face to world, front camera only
    var shapes: [String: Float]?

    func shot(_ i: Info) -> Shot {
        Shot(fx: k[0], fy: k[1], cx: k[2], cy: k[3], w: i.w, h: i.h, m: .init(flat: m))
    }
}

extension simd_float4x4 {
    init(flat a: [Float]) {
        self.init(SIMD4(a[0], a[1], a[2], a[3]), SIMD4(a[4], a[5], a[6], a[7]), SIMD4(a[8], a[9], a[10], a[11]), SIMD4(a[12], a[13], a[14], a[15]))
    }
    var flat: [Float] { [columns.0, columns.1, columns.2, columns.3].flatMap { [$0.x, $0.y, $0.z, $0.w] } }
}

struct DepthMap {
    var w: Int, h: Int
    var mm: [UInt16]            // distance along the view direction; 0 = unknown
    var conf: [UInt8]           // 0 poor, 1 fair, 2 good

    func packed() -> Data {
        var d = Data()
        withUnsafeBytes(of: SIMD2<Int32>(Int32(w), Int32(h))) { d.append(contentsOf: $0) }
        mm.withUnsafeBytes { d.append(contentsOf: $0) }
        d.append(contentsOf: conf)
        return (try? (d as NSData).compressed(using: .lzfse) as Data) ?? Data()
    }
    init(w: Int, h: Int, mm: [UInt16], conf: [UInt8]) { self.w = w; self.h = h; self.mm = mm; self.conf = conf }
    init?(packed: Data) {
        guard let d = try? (packed as NSData).decompressed(using: .lzfse) as Data, d.count > 8 else { return nil }
        let size = d.withUnsafeBytes { ($0.loadUnaligned(fromByteOffset: 0, as: Int32.self), $0.loadUnaligned(fromByteOffset: 4, as: Int32.self)) }
        w = Int(size.0); h = Int(size.1)
        let n = w * h
        guard n > 0, d.count == 8 + n * 3 else { return nil }
        mm = [UInt16](unsafeUninitializedCapacity: n) { b, c in _ = d.copyBytes(to: b, from: 8..<(8 + n * 2)); c = n }
        conf = [UInt8](d[(8 + n * 2)...])
    }
    /// Metres at a pixel, or nil where the sensor had no trustworthy reading.
    func metres(_ x: Int, _ y: Int, minConf: UInt8 = 1) -> Float? {
        guard x >= 0, y >= 0, x < w, y < h else { return nil }
        let i = y * w + x
        return mm[i] > 0 && conf[i] >= minConf ? Float(mm[i]) / 1000 : nil
    }
}

final class Recording: Identifiable, Hashable {
    let dir: URL
    var info: Info
    lazy var frames: [FrameMeta] = {
        guard let text = try? String(contentsOf: file("frames.jsonl"), encoding: .utf8) else { return [] }
        let dec = JSONDecoder()
        return text.split(separator: "\n").compactMap { try? dec.decode(FrameMeta.self, from: Data($0.utf8)) }
    }()
    private lazy var depthData = (try? Data(contentsOf: file("depth.bin"), options: .alwaysMapped)) ?? Data()

    var id: String { dir.lastPathComponent }
    static func == (a: Recording, b: Recording) -> Bool { a.id == b.id }
    func hash(into h: inout Hasher) { h.combine(id) }

    static let root: URL = {
        let u = URL.documentsDirectory.appending(path: "Recordings")
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }()
    static func all() -> [Recording] {
        ((try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? [])
            .compactMap(Recording.init(dir:)).sorted { $0.info.created > $1.info.created }
    }
    /// A place to try before you have recorded one. It is copied in, so it behaves like any other scan and can be deleted.
    static func sample() -> Recording? {
        let to = root.appending(path: "sample")
        if let r = Recording(dir: to) { return r }
        guard let from = Bundle.main.resourceURL?.appending(path: "Sample") else { return nil }
        try? FileManager.default.removeItem(at: to)
        try? FileManager.default.copyItem(at: from, to: to)
        return Recording(dir: to)
    }
    init?(dir: URL) {
        self.dir = dir
        guard let d = try? Data(contentsOf: dir.appending(path: "info.json")), let i = try? JSONDecoder().decode(Info.self, from: d), i.frames > 0 else { return nil }
        info = i
    }
    func file(_ n: String) -> URL { dir.appending(path: n) }
    func has(_ n: String) -> Bool { FileManager.default.fileExists(atPath: file(n).path) }
    func save() throws { try JSONEncoder().encode(info).write(to: file("info.json"), options: .atomic) }
    func delete() { try? FileManager.default.removeItem(at: dir) }

    func shot(_ n: Int) -> Shot { frames[n].shot(info) }
    var uprightSize: (w: Int, h: Int) { info.turns % 2 == 1 ? (info.h, info.w) : (info.w, info.h) }
    var orientation: CGImagePropertyOrientation { [.up, .right, .down, .left][info.turns % 4] }

    func depth(_ n: Int) -> DepthMap? {
        guard let d = frames[n].d, d[0] + d[1] <= depthData.count else { return nil }
        return DepthMap(packed: depthData.subdata(in: d[0]..<(d[0] + d[1])))
    }
    /// The depth sensor can be slower than the camera, so a frame may have to use its neighbour's.
    func depthFrame(near n: Int) -> Int? {
        for k in 0..<frames.count {
            if n - k >= 0, frames[n - k].d != nil { return n - k }
            if n + k < frames.count, frames[n + k].d != nil { return n + k }
        }
        return nil
    }

    /// Calls `body` with each video frame in order (BGRA, as recorded). Return false to stop early.
    func eachFrame(_ body: (Int, CVPixelBuffer) throws -> Bool) throws {
        let asset = AVURLAsset(url: file("video.mov")), reader = try AVAssetReader(asset: asset)
        guard let track = asset.tracks(withMediaType: .video).first else { throw Trouble("This recording has no video.") }
        let out = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        out.alwaysCopiesSampleData = false
        reader.add(out)
        guard reader.startReading() else { throw reader.error ?? Trouble("The video couldn't be read.") }
        var n = 0, more = true
        while more, n < frames.count, let s = out.copyNextSampleBuffer() {
            guard let px = CMSampleBufferGetImageBuffer(s) else { continue }
            try autoreleasepool { more = try body(n, px) }
            n += 1
        }
        if more, reader.status == .failed { throw reader.error ?? Trouble("The video couldn't be read.") }
        reader.cancelReading()
    }
    /// A small still as the sensor saw it, on its side.
    func lying(_ n: Int) async throws -> CGImage {
        let g = AVAssetImageGenerator(asset: AVURLAsset(url: file("video.mov")))
        g.requestedTimeToleranceBefore = .zero; g.requestedTimeToleranceAfter = .zero; g.maximumSize = CGSize(width: 960, height: 960)
        return try await g.image(at: CMTime(seconds: frames[n].t + 0.001, preferredTimescale: 600_000)).image
    }
    /// One upright still, for previews.
    func still(_ n: Int, maxSide: CGFloat = 1280) async throws -> CGImage {
        let g = AVAssetImageGenerator(asset: AVURLAsset(url: file("video.mov")))
        g.requestedTimeToleranceBefore = .zero; g.requestedTimeToleranceAfter = .zero
        g.maximumSize = CGSize(width: maxSide, height: maxSide)
        let img = try await g.image(at: CMTime(seconds: frames[n].t + 0.001, preferredTimescale: 600_000)).image
        return try Upright.shared.image(CIImage(cgImage: img), orientation)
    }
}

struct Trouble: LocalizedError { let errorDescription: String?; init(_ s: String) { errorDescription = s } }

/// Turns recorded pictures the right way up.
final class Upright {
    static let shared = Upright()
    let ci = CIContext(options: [.cacheIntermediates: false])
    let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
    func image(_ i: CIImage, _ o: CGImagePropertyOrientation) throws -> CGImage {
        let t = i.oriented(o)
        guard let c = ci.createCGImage(t, from: t.extent, format: .RGBA8, colorSpace: srgb) else { throw Trouble("Not enough memory for that picture.") }
        return c
    }
}

/// Writes upright video at a steady rate, so video frame n is always animation frame n in Blender.
final class VideoOut {
    private let writer: AVAssetWriter, input: AVAssetWriterInput, adaptor: AVAssetWriterInputPixelBufferAdaptor
    private let fps: Double, url: URL
    private var n = 0
    init(_ url: URL, w: Int, h: Int, fps: Double) throws {
        try? FileManager.default.removeItem(at: url)
        self.url = url; self.fps = fps
        writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: w & ~1, AVVideoHeightKey: h & ~1,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: max(4_000_000, w * h * 10)],
            AVVideoColorPropertiesKey: [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2, AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2, AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2]])
        adaptor = .init(assetWriterInput: input, sourcePixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: w & ~1, kCVPixelBufferHeightKey as String: h & ~1, kCVPixelBufferIOSurfacePropertiesKey as String: [:]])
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? Trouble("The video couldn't be saved.") }
        writer.startSession(atSourceTime: .zero)
    }
    func add(_ image: CIImage) throws {
        while !input.isReadyForMoreMediaData { guard writer.status == .writing else { throw writer.error ?? Trouble("The video couldn't be saved.") }; usleep(2000) }
        var px: CVPixelBuffer?
        guard let pool = adaptor.pixelBufferPool, CVPixelBufferPoolCreatePixelBuffer(nil, pool, &px) == kCVReturnSuccess, let px else { throw Trouble("Not enough memory to save the video.") }
        Upright.shared.ci.render(image, to: px, bounds: CGRect(x: 0, y: 0, width: CVPixelBufferGetWidth(px), height: CVPixelBufferGetHeight(px)), colorSpace: Upright.shared.srgb)
        guard adaptor.append(px, withPresentationTime: CMTime(value: CMTimeValue((Double(n) * 60000 / fps).rounded()), timescale: 60000)) else { throw writer.error ?? Trouble("The video couldn't be saved. The phone may be full.") }
        n += 1
    }
    /// Finishes, then puts the recording's sound back if it has any.
    func finish(soundFrom rec: Recording?) async throws {
        input.markAsFinished()
        writer.endSession(atSourceTime: CMTime(value: CMTimeValue((Double(n) * 60000 / fps).rounded()), timescale: 60000))
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? Trouble("The video couldn't be saved.") }
        guard let rec, rec.info.audio else { return }
        let mix = AVMutableComposition(), pic = AVURLAsset(url: url), src = AVURLAsset(url: rec.file("video.mov"))
        guard let v = try await pic.loadTracks(withMediaType: .video).first, let a = try await src.loadTracks(withMediaType: .audio).first else { return }
        let length = try await pic.load(.duration), sound = try await a.load(.timeRange)
        try mix.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)?.insertTimeRange(.init(start: .zero, duration: length), of: v, at: .zero)
        try mix.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)?.insertTimeRange(.init(start: sound.start, duration: min(length, sound.duration)), of: a, at: .zero)
        let tmp = url.deletingLastPathComponent().appending(path: "sound-" + url.lastPathComponent)
        try? FileManager.default.removeItem(at: tmp)
        guard let ex = AVAssetExportSession(asset: mix, presetName: AVAssetExportPresetPassthrough) else { return }
        ex.outputURL = tmp; ex.outputFileType = .mp4
        await ex.export()
        if ex.status == .completed { _ = try FileManager.default.replaceItemAt(url, withItemAt: tmp) }   // otherwise keep the silent video
    }
}
