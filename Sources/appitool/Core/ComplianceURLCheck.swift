import Compliance
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// The `--check-urls` probe of `compliance check`: a HEAD request to each privacy policy and
/// support URL of the store listing, counted as reachable on a 2xx or 3xx answer.
///
/// Listing URLs come from files anyone with repository access can edit, so a URL is only
/// requested when its host resolves to public addresses alone, and every redirect target is
/// checked the same way. Loopback, private, link-local, shared (CGNAT), multicast, reserved and
/// NAT64 addresses are refused. URLSession resolves the name again when it connects, so a DNS
/// answer that changes between the check and the connection is not caught; the probe sends no
/// credentials or cookies, and no system proxy is used.
final class ComplianceURLCheck: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    static let timeout: TimeInterval = 8

    private lazy var session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = Self.timeout
        configuration.timeoutIntervalForResource = Self.timeout
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.connectionProxyDictionary = [:]
        return URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }()

    /// True when the URL answers a HEAD request with 2xx or 3xx after only public redirects.
    func reachable(_ value: String) async -> Bool {
        guard MetadataReview.isValidURL(value),
              let url = URL(string: value.trimmingCharacters(in: .whitespacesAndNewlines)),
              Self.isPublic(url)
        else { return false }
        var request = URLRequest(url: url)
        request.httpMethod = "HEAD"
        request.setValue("appitool/compliance-check", forHTTPHeaderField: "User-Agent")
        do {
            let (_, response) = try await session.data(for: request)
            guard let status = (response as? HTTPURLResponse)?.statusCode else { return false }
            return (200..<400).contains(status)
        } catch {
            return false
        }
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        // Declining the redirect alone would leave the 3xx answer, which counts as reachable,
        // so a redirect to a non-public host cancels the request instead.
        guard let url = request.url, MetadataReview.isValidURL(url.absoluteString), Self.isPublic(url) else {
            task.cancel()
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }

    /// True when every address the URL's host resolves to is public.
    static func isPublic(_ url: URL) -> Bool {
        guard let host = url.host, !host.isEmpty else { return false }
        let addresses = resolve(host.trimmingCharacters(in: CharacterSet(charactersIn: "[]")))
        return !addresses.isEmpty && addresses.allSatisfy(isPublicAddress)
    }

    /// The host's addresses as raw bytes (4 for IPv4, 16 for IPv6); empty when it does not resolve.
    static func resolve(_ host: String) -> [[UInt8]] {
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        #if canImport(Glibc)
        hints.ai_socktype = Int32(SOCK_STREAM.rawValue)
        #else
        hints.ai_socktype = SOCK_STREAM
        #endif
        var list: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, &hints, &list) == 0, let first = list else { return [] }
        defer { freeaddrinfo(list) }
        var addresses: [[UInt8]] = []
        var cursor: UnsafeMutablePointer<addrinfo>? = first
        while let info = cursor {
            if let address = info.pointee.ai_addr {
                switch Int32(info.pointee.ai_family) {
                case AF_INET:
                    address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { pointer in
                        var raw = pointer.pointee.sin_addr
                        addresses.append(withUnsafeBytes(of: &raw) { Array($0) })
                    }
                case AF_INET6:
                    address.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { pointer in
                        var raw = pointer.pointee.sin6_addr
                        addresses.append(withUnsafeBytes(of: &raw) { Array($0) })
                    }
                default:
                    break
                }
            }
            cursor = info.pointee.ai_next
        }
        return addresses
    }

    /// False for addresses that are not globally routable.
    static func isPublicAddress(_ bytes: [UInt8]) -> Bool {
        if bytes.count == 4 { return isPublicIPv4(bytes) }
        guard bytes.count == 16 else { return false }
        if bytes.allSatisfy({ $0 == 0 }) { return false }                                  // ::
        if bytes[0..<15].allSatisfy({ $0 == 0 }) && bytes[15] == 1 { return false }         // ::1
        if bytes[0..<10].allSatisfy({ $0 == 0 }) && bytes[10] == 0xFF && bytes[11] == 0xFF {
            return isPublicIPv4(Array(bytes[12..<16]))                                     // ::ffff:a.b.c.d
        }
        if bytes[0..<12] == [0x00, 0x64, 0xFF, 0x9B, 0, 0, 0, 0, 0, 0, 0, 0] { return false } // 64:ff9b::/96 NAT64
        if bytes[0] & 0xFE == 0xFC { return false }                                       // fc00::/7 unique local
        if bytes[0] == 0xFE && bytes[1] & 0xC0 == 0x80 { return false }                   // fe80::/10 link-local
        if bytes[0] == 0xFF { return false }                                              // ff00::/8 multicast
        if bytes[0] == 0x20 && bytes[1] == 0x01 && bytes[2] == 0x0D && bytes[3] == 0xB8 { return false } // 2001:db8::/32 documentation
        return bytes[0] & 0xE0 == 0x20                                                    // 2000::/3 global unicast
    }

    static func isPublicIPv4(_ b: [UInt8]) -> Bool {
        switch (b[0], b[1]) {
        case (0, _), (10, _), (127, _): return false                                     // this network, private, loopback
        case (100, 64...127): return false                                               // shared address space (CGNAT)
        case (169, 254): return false                                                    // link-local
        case (172, 16...31): return false                                                // private
        case (192, 168): return false                                                    // private
        case (198, 18...19): return false                                                // benchmarking
        default: break
        }
        if b[0] == 192 && b[1] == 0 && (b[2] == 0 || b[2] == 2) { return false }         // IETF assignments, TEST-NET-1
        if b[0] == 198 && b[1] == 51 && b[2] == 100 { return false }                      // TEST-NET-2
        if b[0] == 203 && b[1] == 0 && b[2] == 113 { return false }                       // TEST-NET-3
        return b[0] < 224                                                                 // multicast and reserved
    }
}
