#if os(WASI)
// FoundationEssentials has no ICU: it keeps the WebAssembly module tens of MB smaller.
import FoundationEssentials
import WASILibc
#else
import Foundation
#endif

/// Keeps decoded images (and their downscaled versions), analyzed frames and loaded fonts between renders, for callers that
/// render the same files again and again (e.g. an editor that re-renders on every change).
/// Pass the same instance in `RenderOptions.cache` to every render.
///
/// Entries are keyed by the file bytes, not by name: a file replaced under the same name
/// is decoded again. Decoded and downscaled images are evicted least recently used first once
/// they exceed `maxImageBytes`; fonts are dropped all at once past `maxFontSets` distinct sets.
///
/// Sendable: every dictionary is guarded by `lock`.
public final class RenderCache: @unchecked Sendable {
    /// Decoded pixels kept at most (RGBA bytes); a single larger image is not kept.
    public let maxImageBytes: Int
    /// Distinct font sets (main + fallbacks) kept at most.
    public let maxFontSets: Int

    private let lock = NSLock()
    private var images: [Data: ImageEntry] = [:]
    private var scaled: [ScaledKey: ImageEntry] = [:]
    private var imageBytes = 0
    private var clock = 0
    private var nextID = 0
    private var bezels: [Data: BezelGeometry] = [:]
    private var faces: [Data: FontFace] = [:]
    private var providers: [FontSetKey: FontProvider] = [:]
    private var shadows: [ShadowKey: (width: Int, height: Int, values: [Float], lastUse: Int)] = [:]
    /// Blurred shadows kept at most (one per device; each can be tens of MB).
    static let maxShadows = 6
    private var pictures: [PictureKey: ImageEntry] = [:]
    private var pictureBytes = 0
    /// Finished parts of images kept at most (RGBA bytes).
    static let maxPictureBytes = 96 << 20

    private struct ImageEntry {
        let image: RasterImage
        var lastUse: Int
    }

    /// Marks a cached decoded image (`RasterImage.cacheTag`). Weak: the cache owns the images.
    struct ImageTag: Sendable {
        weak var cache: RenderCache?
        let id: Int
        /// `RasterImage.pixelStorage` of the cached image.
        let storage: UInt
    }

    private struct ScaledKey: Hashable {
        var id: Int
        var width: Int
        var height: Int
    }

    /// A blurred shadow: the cached images drawn on the device layer, where and how they were
    /// drawn, and the blur (see `PreparedRender.shadowKey`).
    struct ShadowKey: Hashable {
        var screenshot: Int
        var bezel: Int?
        var geometry: [Double]
    }

    /// Everything that is drawn below the texts: a render that only changes texts starts from
    /// that picture (see `PreparedRender.backdropKey`).
    struct BackdropKey: Hashable {
        /// Without its texts.
        var content: MarketingContent
        var layoutSize: MarketingLayout.Size
        var slots: [MarketingLayout.ImageSlot]
        /// The background image and the screenshots, by their cache tags.
        var images: [Int?]
        /// The frame of each screenshot.
        var bezels: [Int?]

        func hash(into hasher: inout Hasher) {
            hasher.combine(content.width)
            hasher.combine(content.height)
            hasher.combine(images)
            hasher.combine(bezels)
        }
    }

    /// A finished part of an image.
    enum PictureKey: Hashable {
        case backdrop(BackdropKey)
        /// One device, without its shadow. The key is the shadow's: it has all that places the device.
        case device(ShadowKey)
    }

    struct FontSetKey: Hashable {
        var main: Data?
        var fallbacks: [Data]
        var named: [String: Data] = [:]
        var usesSystemEmoji: Bool
    }

    public init(maxImageBytes: Int = 256 << 20, maxFontSets: Int = 8) {
        self.maxImageBytes = maxImageBytes
        self.maxFontSets = maxFontSets
    }

    /// Drops every entry.
    public func removeAll() {
        lock.lock()
        defer { lock.unlock() }
        images.removeAll()
        scaled.removeAll()
        imageBytes = 0
        bezels.removeAll()
        faces.removeAll()
        providers.removeAll()
        shadows.removeAll()
        pictures.removeAll()
        pictureBytes = 0
    }

    func picture(for key: PictureKey) -> RasterImage? {
        lock.lock()
        defer { lock.unlock() }
        guard var entry = pictures[key] else { return nil }
        clock += 1
        entry.lastUse = clock
        pictures[key] = entry
        return entry.image
    }

    /// Keeps `image` for `key`, dropping the least recently used ones past `maxPictureBytes`.
    func storePicture(_ image: RasterImage, for key: PictureKey) {
        let size = image.pixels.count
        lock.lock()
        defer { lock.unlock() }
        guard size <= Self.maxPictureBytes, pictures[key] == nil else { return }
        while pictureBytes + size > Self.maxPictureBytes, let oldest = pictures.min(by: { $0.value.lastUse < $1.value.lastUse }) {
            pictureBytes -= oldest.value.image.pixels.count
            pictures[oldest.key] = nil
        }
        clock += 1
        pictures[key] = ImageEntry(image: image, lastUse: clock)
        pictureBytes += size
    }

    /// Number of finished parts kept (for tests).
    var pictureCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return pictures.count
    }

    /// Number of blurred shadows kept (for tests).
    var shadowCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return shadows.count
    }

    func shadow(for key: ShadowKey) -> (width: Int, height: Int, values: [Float])? {
        lock.lock()
        defer { lock.unlock() }
        guard var entry = shadows[key] else { return nil }
        clock += 1
        entry.lastUse = clock
        shadows[key] = entry
        return (entry.width, entry.height, entry.values)
    }

    func storeShadow(_ shadow: (width: Int, height: Int, values: [Float]), for key: ShadowKey) {
        lock.lock()
        defer { lock.unlock() }
        while shadows.count >= Self.maxShadows, let oldest = shadows.min(by: { $0.value.lastUse < $1.value.lastUse }) {
            shadows[oldest.key] = nil
        }
        clock += 1
        shadows[key] = (shadow.width, shadow.height, shadow.values, clock)
    }

    /// Number of decoded images kept (for tests).
    var imageCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return images.count
    }

    /// Number of downscaled images kept (for tests).
    var scaledCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return scaled.count
    }

    /// The decoded image for `data`, decoding it (outside the lock) on a miss.
    func image(for data: Data, decode: () throws -> RasterImage) rethrows -> RasterImage {
        lock.lock()
        clock += 1
        if var entry = images[data] {
            entry.lastUse = clock
            images[data] = entry
            lock.unlock()
            return entry.image
        }
        lock.unlock()

        var image = try decode()
        let size = image.pixels.count
        lock.lock()
        defer { lock.unlock() }
        if let cached = images[data] { return cached.image }
        guard size <= maxImageBytes else { return image }
        makeRoom(for: size)
        nextID += 1
        image.cacheTag = ImageTag(cache: self, id: nextID, storage: image.pixelStorage)
        clock += 1
        images[data] = ImageEntry(image: image, lastUse: clock)
        imageBytes += size
        return image
    }

    /// The image tagged `tag` downscaled to `width` x `height`, computed (outside the lock) on a miss.
    func downscaled(_ tag: ImageTag, width: Int, height: Int, compute: () -> RasterImage) -> RasterImage {
        let key = ScaledKey(id: tag.id, width: width, height: height)
        lock.lock()
        clock += 1
        if var entry = scaled[key] {
            entry.lastUse = clock
            scaled[key] = entry
            lock.unlock()
            return entry.image
        }
        lock.unlock()

        let image = compute()
        let size = image.pixels.count
        lock.lock()
        defer { lock.unlock() }
        // Keep it only while its source is kept (it may have been evicted meanwhile).
        guard size <= maxImageBytes, scaled[key] == nil, images.values.contains(where: { $0.image.cacheTag?.id == tag.id }) else {
            return image
        }
        makeRoom(for: size)
        clock += 1
        scaled[key] = ImageEntry(image: image, lastUse: clock)
        imageBytes += size
        return image
    }

    /// Evicts least recently used images until `size` more bytes fit. Evicting a decoded image
    /// also evicts its downscaled versions and frame analysis. Call with the lock held.
    private func makeRoom(for size: Int) {
        while imageBytes + size > maxImageBytes {
            let oldestImage = images.min { $0.value.lastUse < $1.value.lastUse }
            let oldestScaled = scaled.min { $0.value.lastUse < $1.value.lastUse }
            if let oldestScaled, oldestScaled.value.lastUse < (oldestImage?.value.lastUse ?? .max) {
                imageBytes -= oldestScaled.value.image.pixels.count
                scaled[oldestScaled.key] = nil
            } else if let oldestImage {
                imageBytes -= oldestImage.value.image.pixels.count
                images[oldestImage.key] = nil
                bezels[oldestImage.key] = nil
                if let id = oldestImage.value.image.cacheTag?.id {
                    for key in scaled.keys where key.id == id {
                        imageBytes -= scaled[key]!.image.pixels.count
                        scaled[key] = nil
                    }
                }
            } else {
                return
            }
        }
    }

    /// The frame analysis for the image decoded from `data`, kept as long as that image.
    func bezel(for data: Data, analyze: () throws -> BezelGeometry) rethrows -> BezelGeometry {
        lock.lock()
        if let cached = bezels[data] {
            lock.unlock()
            return cached
        }
        lock.unlock()
        let geometry = try analyze()
        lock.lock()
        defer { lock.unlock() }
        if images[data] != nil { bezels[data] = geometry }
        return geometry
    }

    /// The font face for `data`, parsed on a miss.
    func face(for data: Data, load: () throws -> FontFace) rethrows -> FontFace {
        lock.lock()
        if let cached = faces[data] {
            lock.unlock()
            return cached
        }
        lock.unlock()
        let face = try load()
        lock.lock()
        defer { lock.unlock() }
        if let cached = faces[data] { return cached }
        faces[data] = face
        return face
    }

    /// The provider for a font set, built on a miss. Keeping the provider keeps its
    /// per-weight font instances too.
    func provider(for key: FontSetKey, build: () throws -> FontProvider) rethrows -> FontProvider {
        lock.lock()
        if let cached = providers[key] {
            lock.unlock()
            return cached
        }
        lock.unlock()
        let provider = try build()
        lock.lock()
        defer { lock.unlock() }
        if let cached = providers[key] { return cached }
        if providers.count >= maxFontSets {
            providers.removeAll()
            faces.removeAll()
        }
        providers[key] = provider
        return provider
    }
}
