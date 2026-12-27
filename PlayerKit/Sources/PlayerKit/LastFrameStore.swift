import Foundation
import AppKit
import CoreGraphics
import Combine

/// 退出播放器时保存的最后播放快照，用于宿主展示最后画面并续播。
public struct LastPlaybackSnapshot: Codable, Equatable, Sendable {
    public let historyKey: String
    public let episodeKey: String
    public let episodeName: String
    public let title: String
    public let positionMs: Int64
    public let durationMs: Int64
    /// 截图平均亮度 0~1，宿主可用于自适应深色遮罩强度。
    public let averageLuminance: Double
    public let capturedAt: Int64

    public init(
        historyKey: String,
        episodeKey: String,
        episodeName: String,
        title: String,
        positionMs: Int64,
        durationMs: Int64,
        averageLuminance: Double,
        capturedAt: Int64
    ) {
        self.historyKey = historyKey
        self.episodeKey = episodeKey
        self.episodeName = episodeName
        self.title = title
        self.positionMs = positionMs
        self.durationMs = durationMs
        self.averageLuminance = averageLuminance
        self.capturedAt = capturedAt
    }
}

/// 保存最近一次退出播放器时的画面截图和快照（仅存本机 Application Support）。
@MainActor
public final class PlayerLastFrameStore: ObservableObject {
    public static let shared = PlayerLastFrameStore()

    @Published public private(set) var snapshot: LastPlaybackSnapshot?
    @Published public private(set) var frameImage: NSImage?

    private let frameURL: URL
    private let snapshotURL: URL
    private let maxDimension: CGFloat = 1600

    private init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("WebFilm", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        self.frameURL = base.appendingPathComponent("last-frame.jpg")
        self.snapshotURL = base.appendingPathComponent("last-frame.json")
        load()
    }

    private func load() {
        if let data = try? Data(contentsOf: snapshotURL),
           let decoded = try? JSONDecoder().decode(LastPlaybackSnapshot.self, from: data) {
            snapshot = decoded
        }
        if let image = NSImage(contentsOf: frameURL) {
            frameImage = image
        }
    }

    public func save(image: CGImage?, snapshot: LastPlaybackSnapshot) {
        self.snapshot = snapshot
        if let data = try? JSONEncoder().encode(snapshot) {
            try? data.write(to: snapshotURL, options: .atomic)
        }
        guard let image, let jpeg = Self.jpegData(from: image, maxDimension: maxDimension) else {
            try? FileManager.default.removeItem(at: frameURL)
            frameImage = nil
            return
        }
        do {
            try jpeg.write(to: frameURL, options: .atomic)
            frameImage = NSImage(data: jpeg)
        } catch {
            frameImage = nil
        }
    }

    public func clear() {
        try? FileManager.default.removeItem(at: frameURL)
        try? FileManager.default.removeItem(at: snapshotURL)
        snapshot = nil
        frameImage = nil
    }

    public static func averageLuminance(of image: CGImage) -> Double {
        var pixel = [UInt8](repeating: 0, count: 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: &pixel,
            width: 1,
            height: 1,
            bitsPerComponent: 8,
            bytesPerRow: 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return 0 }
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let r = Double(pixel[0]) / 255.0
        let g = Double(pixel[1]) / 255.0
        let b = Double(pixel[2]) / 255.0
        return min(max(0.2126 * r + 0.7152 * g + 0.0722 * b, 0), 1)
    }

    private static func jpegData(from image: CGImage, maxDimension: CGFloat) -> Data? {
        let resized = downscaled(image, maxDimension: maxDimension) ?? image
        let rep = NSBitmapImageRep(cgImage: resized)
        return rep.representation(using: .jpeg, properties: [.compressionFactor: 0.78])
    }

    private static func downscaled(_ image: CGImage, maxDimension: CGFloat) -> CGImage? {
        let width = CGFloat(image.width)
        let height = CGFloat(image.height)
        guard width > 0, height > 0 else { return nil }
        let scale = min(1, maxDimension / max(width, height))
        if scale >= 1 { return image }
        let newWidth = max(1, Int((width * scale).rounded()))
        let newHeight = max(1, Int((height * scale).rounded()))
        guard let context = CGContext(
            data: nil,
            width: newWidth,
            height: newHeight,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: newWidth, height: newHeight))
        return context.makeImage()
    }
}
