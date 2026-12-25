import Accessibility
import ImageIO
import UIKit

/// A GIF, animated PNG or animated WebP. Frames are decoded off the main thread, at the size they're
/// drawn, and only as far ahead as playback needs: a long GIF never sits fully decoded in memory.
final class AnimatedImage: @unchecked Sendable {   // mutable state is guarded by `lock`; `source` only used on `queue`
    let data: Data
    let delays: [TimeInterval]
    /// First frame, decoded up front.
    let poster: UIImage

    private let source: CGImageSource
    private let maxPixel: CGFloat
    private let capacity: Int
    private let queue = DispatchQueue(label: "quarkmost.animated-image", qos: .userInitiated)
    private let lock = NSLock()
    private var frames: [Int: CGImage] = [:]
    private var decodedOrder: [Int] = []
    private var requested: Set<Int> = []

    /// Nil when the data isn't an image with more than one frame. Call off the main thread.
    /// `maxPixel` is the longest side of a decoded frame, in pixels.
    init?(data: Data, maxPixel: CGFloat) {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) > 1,
              let first = Self.decode(source, 0, maxPixel) else { return nil }
        let count = CGImageSourceGetCount(source)
        self.data = data
        self.source = source
        self.maxPixel = maxPixel
        delays = (0..<count).map { Self.delay(source, $0) }
        poster = UIImage(cgImage: first)
        // Keep every frame of small images (emoji); otherwise a rolling window of about 16 MB (at least 6 frames).
        let frameBytes = max(1, first.bytesPerRow * first.height)
        capacity = min(count, max(6, (16 << 20) / frameBytes))
        frames[0] = first
        decodedOrder = [0]
    }

    var frameCount: Int { delays.count }

    /// The frame if it's ready. Either way, gets it and the next few decoding in the background.
    func frame(_ index: Int) -> CGImage? {
        lock.lock(); defer { lock.unlock() }
        for i in (0..<min(4, capacity)).map({ (index + $0) % frameCount }) where frames[i] == nil && !requested.contains(i) {
            requested.insert(i)
            queue.async { [weak self] in self?.load(i) }
        }
        return frames[index]
    }

    private func load(_ i: Int) {
        // A broken frame repeats the poster instead of stalling playback.
        let image = Self.decode(source, i, maxPixel) ?? poster.cgImage
        lock.lock(); defer { lock.unlock() }
        requested.remove(i)
        guard let image else { return }
        frames[i] = image
        decodedOrder.append(i)
        while decodedOrder.count > capacity { frames[decodedOrder.removeFirst()] = nil }
    }

    private static func decode(_ source: CGImageSource, _ index: Int, _ maxPixel: CGFloat) -> CGImage? {
        CGImageSourceCreateThumbnailAtIndex(source, index, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, maxPixel),
        ] as CFDictionary)
    }

    private static func delay(_ source: CGImageSource, _ index: Int) -> TimeInterval {
        let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
        let formats: [(CFString, CFString, CFString)] = [
            (kCGImagePropertyGIFDictionary, kCGImagePropertyGIFUnclampedDelayTime, kCGImagePropertyGIFDelayTime),
            (kCGImagePropertyPNGDictionary, kCGImagePropertyAPNGUnclampedDelayTime, kCGImagePropertyAPNGDelayTime),
            (kCGImagePropertyWebPDictionary, kCGImagePropertyWebPUnclampedDelayTime, kCGImagePropertyWebPDelayTime),
        ]
        for (format, unclamped, clamped) in formats {
            guard let values = properties?[format] as? [CFString: Any] else { continue }
            let seconds = (values[unclamped] as? Double).flatMap { $0 > 0 ? $0 : nil } ?? values[clamped] as? Double ?? 0
            // Browsers play frames marked 10ms or less at 100ms; GIFs are authored expecting that.
            return seconds < 0.011 ? 0.1 : seconds
        }
        return 0.1
    }
}

/// An image view that plays an `AnimatedImage` while it's on screen. Follows the system's
/// "Auto-Play Animated Images" setting: when that's off, the first frame stays.
final class AnimatedImageView: UIImageView {
    var animation: AnimatedImage? {
        didSet {
            guard animation !== oldValue else { return }
            index = 0
            elapsed = 0
            if let animation { image = animation.poster }
            updatePlayback()
        }
    }

    private var index = 0
    private var elapsed: TimeInterval = 0

    override var isHidden: Bool { didSet { if isHidden != oldValue { updatePlayback() } } }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        updatePlayback()
    }

    private func updatePlayback() {
        if animation != nil, window != nil, !isHidden, AccessibilitySettings.animatedImagesEnabled {
            AnimationClock.shared.add(self)
        } else {
            AnimationClock.shared.remove(self)
        }
    }

    /// Moves forward by `dt`. If the next frame isn't decoded yet, holds the current one.
    fileprivate func advance(by dt: TimeInterval) {
        guard let animation else { return }
        elapsed += dt
        var next: CGImage?
        while elapsed >= animation.delays[index] {
            let following = (index + 1) % animation.frameCount
            guard let frame = animation.frame(following) else {
                elapsed = animation.delays[index]
                break
            }
            elapsed -= animation.delays[index]
            index = following
            next = frame
        }
        if let next { image = UIImage(cgImage: next) }
    }

    /// Shows a custom emoji, animated if it is.
    func setCustomEmoji(_ name: String?) {
        animation = name.flatMap(CustomEmojiStore.shared.animation)
        if animation == nil { image = name.flatMap(CustomEmojiStore.shared.image) }
    }
}

/// One display link for every playing image; stops when none are on screen.
@MainActor
private final class AnimationClock: NSObject {
    static let shared = AnimationClock()
    private let views = NSHashTable<AnimatedImageView>.weakObjects()
    private var link: CADisplayLink?
    private var last: CFTimeInterval = 0

    func add(_ view: AnimatedImageView) {
        views.add(view)
        guard link == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
        // GIFs top out at 50fps, so there's no reason to keep a 120Hz screen at full speed for them.
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        link.add(to: .main, forMode: .common)   // keeps playing while scrolling
        last = 0
        self.link = link
    }

    func remove(_ view: AnimatedImageView) { views.remove(view) }

    @objc private func tick(_ link: CADisplayLink) {
        let playing = views.allObjects
        guard !playing.isEmpty else {
            link.invalidate()
            self.link = nil
            return
        }
        // After a pause (app in the background) carry on from the same frame rather than racing to catch up.
        let dt = last == 0 ? 0 : min(link.timestamp - last, 0.25)
        last = link.timestamp
        for view in playing { view.advance(by: dt) }
    }
}
