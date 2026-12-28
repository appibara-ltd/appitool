import Crypto
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import MarketingRenderer
import libwebp

/// A photo for a KokoNo notification.
enum KokonoPhoto: Sendable, Equatable {
    case file(Data)
    /// The KokoNo server downloads it, or `data(urlSession:)` for end-to-end encryption.
    case link(String)

    /// 3 MB, less what encryption adds.
    static let maxBytes = 3 * 1024 * 1024 - 28
    /// Far above any camera photo, so a wrong path does not fill the memory.
    private static let maxFileBytes = 100 * 1024 * 1024
    /// The longest side in pixels. If the photo is still too large, the next one is tried.
    private static let maxLengths = [2048, 1024]
    private static let quality: Float = 80

    enum PhotoError: LocalizedError, Equatable {
        case unreadable(path: String, reason: String)
        case tooLarge(limit: String)
        case unknownType
        case damaged
        case invalidLink(String)
        case downloadFailed(link: String, reason: String)

        var errorDescription: String? {
            switch self {
            case .unreadable(let path, let reason):
                return "Cannot read the photo at \(path): \(reason)"
            case .tooLarge(let limit):
                return "The photo is larger than \(limit)."
            case .unknownType:
                return "The photo must be a JPEG, PNG, WebP or GIF."
            case .damaged:
                return "The photo cannot be converted. The file may be damaged."
            case .invalidLink(let link):
                return "The photo needs an https link, got \(link)"
            case .downloadFailed(let link, let reason):
                return "Could not download the photo at \(link): \(reason)"
            }
        }
    }

    /// Reads and converts the file at a path, or takes an https link.
    init(pathOrLink value: String) throws {
        if value.contains("://") {
            guard let url = URL(string: value), url.scheme?.lowercased() == "https", url.host?.isEmpty == false else {
                throw PhotoError.invalidLink(value)
            }
            self = .link(value)
            return
        }

        let url = URL(fileURLWithPath: (value as NSString).expandingTildeInPath)
        let data: Data
        do {
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            // One byte more than allowed is enough to know, however large the file is.
            data = try file.read(upToCount: Self.maxFileBytes + 1) ?? Data()
        } catch {
            throw PhotoError.unreadable(path: value, reason: error.localizedDescription)
        }
        guard data.count <= Self.maxFileBytes else { throw PhotoError.tooLarge(limit: "100 MB") }
        self = .file(try Self.prepared(data, source: value))
    }

    /// The photo itself. Downloads and converts a linked one.
    func data(urlSession: URLSession) async throws -> Data {
        switch self {
        case .file(let data):
            return data
        case .link(let link):
            guard let url = URL(string: link) else { throw PhotoError.invalidLink(link) }
            var request = URLRequest(url: url, timeoutInterval: 30)
            request.setValue("image/webp,image/jpeg,image/png,image/gif", forHTTPHeaderField: "Accept")
            request.setValue("appitool/\(appitool.configuration.version)", forHTTPHeaderField: "User-Agent")
            let data: Data
            let response: URLResponse
            do {
                (data, response) = try await urlSession.data(for: request)
            } catch {
                throw PhotoError.downloadFailed(link: link, reason: error.localizedDescription)
            }
            if let status = (response as? HTTPURLResponse)?.statusCode, !(200...299).contains(status) {
                throw PhotoError.downloadFailed(link: link, reason: "HTTP \(status)")
            }
            guard data.count <= Self.maxFileBytes else { throw PhotoError.tooLarge(limit: "100 MB") }
            return try Self.prepared(data, source: link)
        }
    }

    /// Makes a photo small enough to send, as WebP like the KokoNo apps do. The result has no location or
    /// other details of the original. Animations are not converted, as only their first picture would be left.
    static func prepared(_ data: Data, source: String) throws -> Data {
        let start = Array(data.prefix(12))
        let photo: Photo
        if start.starts(with: [0xFF, 0xD8, 0xFF]) || start.starts(with: [0x89, 0x50, 0x4E, 0x47]) {
            do {
                photo = try Photo(pngOrJPEG: data, source: source)
            } catch MarketingRenderError.imageDecodeFailed {
                throw PhotoError.damaged
            }
        } else if start.starts(with: Array("RIFF".utf8)), start.dropFirst(8).elementsEqual(Array("WEBP".utf8)) {
            guard let decoded = try decodedWebP(data) else { return try unconverted(data) }
            photo = decoded
        } else if start.starts(with: Array("GIF8".utf8)) {
            return try unconverted(data)
        } else {
            throw PhotoError.unknownType
        }

        for maxLength in maxLengths {
            let webP = try encodedWebP(photo.rgb(maxLength: maxLength))
            if webP.count <= maxBytes { return webP }
        }
        throw PhotoError.tooLarge(limit: "3 MB")
    }

    private static func unconverted(_ animation: Data) throws -> Data {
        guard animation.count <= maxBytes else { throw PhotoError.tooLarge(limit: "3 MB") }
        return animation
    }

    /// Returns nil for an animation.
    private static func decodedWebP(_ data: Data) throws -> Photo? {
        try data.withUnsafeBytes { bytes in
            let start = bytes.bindMemory(to: UInt8.self).baseAddress
            var features = WebPBitstreamFeatures()
            guard WebPGetFeatures(start, bytes.count, &features) == VP8_STATUS_OK else { throw PhotoError.damaged }
            guard features.has_animation == 0 else { return nil }
            var width: Int32 = 0, height: Int32 = 0
            guard let pixels = WebPDecodeRGBA(start, bytes.count, &width, &height) else { throw PhotoError.damaged }
            defer { WebPFree(pixels) }
            return Photo(rgba: pixels, width: Int(width), height: Int(height))
        }
    }

    private static func encodedWebP(_ picture: (pixels: [UInt8], width: Int, height: Int)) throws -> Data {
        var output: UnsafeMutablePointer<UInt8>?
        let size = WebPEncodeRGB(
            picture.pixels, Int32(picture.width), Int32(picture.height), Int32(picture.width * 3), quality, &output
        )
        defer { WebPFree(output) }
        guard size > 0, let output else { throw PhotoError.damaged }
        return Data(bytes: output, count: size)
    }

    /// An end-to-end encrypted photo.
    struct Sealed: Sendable {
        /// IV, ciphertext and tag in one piece.
        let file: Data
        /// Base64 encoded AES-256 key. Must be encrypted for the recipient like the title.
        let key: String
        /// Base64 encoded. Lets the server recognize the devices that have the key, without knowing it.
        let proof: String
    }

    /// Encrypts a photo with a new key, using AES-256-GCM.
    static func seal(_ photo: Data) throws -> Sealed {
        let key = SymmetricKey(size: .bits256)
        let box = try AES.GCM.seal(photo, using: key)
        let file = Data(box.nonce) + box.ciphertext + box.tag
        let proof = HMAC<SHA256>.authenticationCode(for: Data("kokono photo".utf8), using: key)
        return Sealed(
            file: file,
            key: key.withUnsafeBytes { Data($0) }.base64EncodedString(),
            proof: Data(proof).base64EncodedString()
        )
    }
}
