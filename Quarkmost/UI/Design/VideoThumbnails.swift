import AVFoundation
import UIKit

/// What we learn from a video file the first time we see it: its shape and length. The server
/// doesn't make video thumbnails, so we take the first frame ourselves.
struct VideoInfo: Codable, Sendable {
    let width: CGFloat
    let height: CGFloat
    let seconds: Double

    var durationText: String {
        let s = Int(seconds.rounded())
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
    }
}

extension Notification.Name {
    /// A video's size and length became known (userInfo["fileId"]): its message can lay out properly.
    static let videoInfoLearned = Notification.Name("Quarkmost.videoInfoLearned")
}

/// First-frame thumbnails for uploaded videos, cached in memory and on disk. Thread-safe.
final class VideoThumbnails: @unchecked Sendable {
    static let shared = VideoThumbnails()

    /// `ImageLoader` treats this scheme as "the thumbnail of video file <host>".
    static let scheme = "quarkmost-video"
    static func thumbnailURL(fileId: String) -> URL { URL(string: "\(scheme)://\(fileId)")! }

    private let lock = NSLock()
    private var infos: [String: VideoInfo] = [:]
    private let directory: URL = {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("video-thumbs")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    /// Known size and length, without loading anything over the network.
    func info(fileId: String) -> VideoInfo? {
        lock.lock(); defer { lock.unlock() }
        if let hit = infos[fileId] { return hit }
        guard let data = try? Data(contentsOf: directory.appendingPathComponent("\(fileId).json")),
              let info = try? JSONDecoder().decode(VideoInfo.self, from: data) else { return nil }
        infos[fileId] = info
        return info
    }

    /// The first frame, from disk or by reading the start of the video over the network.
    func thumbnail(fileId: String, token: String?) async -> UIImage? {
        let jpg = directory.appendingPathComponent("\(fileId).jpg")
        if info(fileId: fileId) != nil, let data = try? Data(contentsOf: jpg), let image = UIImage(data: data) { return image }

        let asset = VideoPlayer.asset(ImageLoader.fileURL(fileId: fileId), token: token)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true   // portrait phone videos stay portrait
        generator.maximumSize = CGSize(width: 900, height: 900)
        guard let (cgImage, _) = try? await generator.image(at: CMTime(seconds: 0.1, preferredTimescale: 600)) else { return nil }
        let image = UIImage(cgImage: cgImage)
        let seconds = (try? await asset.load(.duration)).map(CMTimeGetSeconds) ?? 0
        let info = VideoInfo(width: image.size.width, height: image.size.height, seconds: seconds.isFinite ? seconds : 0)

        try? image.jpegData(compressionQuality: 0.8)?.write(to: jpg)
        try? JSONEncoder().encode(info).write(to: directory.appendingPathComponent("\(fileId).json"))
        lock.lock(); infos[fileId] = info; lock.unlock()
        await MainActor.run {
            NotificationCenter.default.post(name: .videoInfoLearned, object: nil, userInfo: ["fileId": fileId])
        }
        return image
    }
}
