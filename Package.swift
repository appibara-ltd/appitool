// swift-tools-version: 6.4
// The swift-tools-version declares the minimum version of Swift required to build this package.

import PackageDescription

let defaultSwiftSettings: [SwiftSetting] = [
    .enableUpcomingFeature("ApproachableConcurrency"),
    .unsafeFlags(["-Osize", "-gnone"], .when(configuration: .release)),
]

/// WebAssembly SIMD (128-bit vectors) lets the compiler vectorize the renderer's pixel loops
/// on WASI; every current browser and Node.js supports it.
let wasmSIMDSwift: SwiftSetting = .unsafeFlags(["-Xcc", "-msimd128"], .when(platforms: [.wasi]))

/// The marketing renderer is compiled for speed: it spends its time in pixel loops, and an
/// editor renders with it on every key press. In debug builds too: without it `swift test`
/// takes many times longer.
let rendererSwiftSettings: [SwiftSetting] = [
    .enableUpcomingFeature("ApproachableConcurrency"),
    .unsafeFlags(["-O"]),
    .unsafeFlags(["-gnone"], .when(configuration: .release)),
    wasmSIMDSwift,
]

let apiSwiftSettings: [SwiftSetting] = [
    .enableUpcomingFeature("ApproachableConcurrency"),
    .unsafeFlags(["-Osize", "-gnone"], .when(configuration: .release)),
]

let package = Package(
    name: "appitool",
    platforms: [
        .macOS(.v26),
    ],
    products: [
        .executable(name: "appitool", targets: ["appitool"]),
        .library(name: "AppleServices", targets: ["AppleServices"]),
        .library(name: "GoogleServices", targets: ["GoogleServices"]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-argument-parser.git", from: "1.8.2"),
        .package(url: "https://github.com/apple/swift-openapi-runtime.git", from: "1.13.4"),
        .package(url: "https://github.com/apple/swift-openapi-urlsession.git", from: "1.4.0"),
        .package(url: "https://github.com/apple/swift-crypto.git", from: "5.2.0"),
        .package(url: "https://github.com/apple/swift-asn1.git", from: "1.7.6"),
        .package(url: "https://github.com/apple/swift-openapi-generator.git", from: "1.14.4"),
        .package(url: "https://github.com/onevcat/Rainbow.git", from: "4.2.2"),
        .package(url: "https://github.com/apple/swift-certificates.git", .upToNextMajor(from: "1.21.2")),
        // 9.7.1+ reads the list form of PBXShellScriptBuildPhase.shellScript written by newer Xcode.
        .package(url: "https://github.com/tuist/XcodeProj.git", from: "9.17.8"),
        .package(url: "https://github.com/swiftlang/swift-subprocess.git", from: "1.0.2"),
        .package(url: "https://github.com/apple/swift-system.git", from: "1.9.0"),
        // Requests to KokoNo (`--format protobuf`). Already resolved through sigstore-swift.
        .package(url: "https://github.com/apple/swift-protobuf.git", from: "1.41.0"),
        // Photos in KokoNo notifications (`kokono --image`).
        .package(url: "https://github.com/SDWebImage/libwebp-Xcode.git", from: "1.6.0"),
        .package(url: "https://github.com/appibara-ltd/sigstore-swift.git", .upToNextMinor(from: "0.5.0")),
        // Rulebook files and waivers (`compliance check --rulebook`). Already resolved through OpenAPIKit.
        .package(url: "https://github.com/jpsim/Yams.git", from: "6.0.0"),
        // Only for MarketingRendererWeb on WebAssembly; the appitool binary doesn't link it.
        .package(url: "https://github.com/swiftwasm/JavaScriptKit.git", .upToNextMinor(from: "0.65.0")),
    ],
    targets: [
        // Apple App Store Connect API (library target with generator plugin)
        .target(
            name: "AppStoreConnectAPI",
            dependencies: [
                .product(name: "OpenAPIRuntime", package: "swift-openapi-runtime"),
                .product(name: "OpenAPIURLSession", package: "swift-openapi-urlsession"),
            ],
            swiftSettings: apiSwiftSettings,
            plugins: [
                .plugin(name: "OpenAPIGenerator", package: "swift-openapi-generator"),
            ]
        ),
        // Google Play Android Developer API (OpenAPI generator plugin target)
        .target(
            name: "GooglePlayStoreAPI",
            dependencies: [
                .product(name: "OpenAPIRuntime", package: "swift-openapi-runtime"),
                .product(name: "OpenAPIURLSession", package: "swift-openapi-urlsession"),
            ],
            swiftSettings: apiSwiftSettings,
            plugins: [
                .plugin(name: "OpenAPIGenerator", package: "swift-openapi-generator"),
            ]
        ),
        // Google Play Developer Reporting API (OpenAPI generator plugin target)
        .target(
            name: "GooglePlayReportingAPI",
            dependencies: [
                .product(name: "OpenAPIRuntime", package: "swift-openapi-runtime"),
                .product(name: "OpenAPIURLSession", package: "swift-openapi-urlsession"),
            ],
            swiftSettings: apiSwiftSettings,
            plugins: [
                .plugin(name: "OpenAPIGenerator", package: "swift-openapi-generator"),
            ]
        ),
        // Google Play Games Services Publishing API (OpenAPI generator plugin target)
        .target(
            name: "GooglePlayGamesConfigurationAPI",
            dependencies: [
                .product(name: "OpenAPIRuntime", package: "swift-openapi-runtime"),
                .product(name: "OpenAPIURLSession", package: "swift-openapi-urlsession"),
            ],
            swiftSettings: apiSwiftSettings,
            plugins: [
                .plugin(name: "OpenAPIGenerator", package: "swift-openapi-generator"),
            ]
        ),
        // Google Play Integrity API (OpenAPI generator plugin target)
        .target(
            name: "GooglePlayIntegrityAPI",
            dependencies: [
                .product(name: "OpenAPIRuntime", package: "swift-openapi-runtime"),
                .product(name: "OpenAPIURLSession", package: "swift-openapi-urlsession"),
            ],
            swiftSettings: apiSwiftSettings,
            plugins: [
                .plugin(name: "OpenAPIGenerator", package: "swift-openapi-generator"),
            ]
        ),
        // Google Play Custom App Publishing API (OpenAPI generator plugin target)
        .target(
            name: "GooglePlayCustomAppAPI",
            dependencies: [
                .product(name: "OpenAPIRuntime", package: "swift-openapi-runtime"),
                .product(name: "OpenAPIURLSession", package: "swift-openapi-urlsession"),
            ],
            swiftSettings: apiSwiftSettings,
            plugins: [
                .plugin(name: "OpenAPIGenerator", package: "swift-openapi-generator"),
            ]
        ),
        // Google Play Games Services Management API (OpenAPI generator plugin target)
        .target(
            name: "GooglePlayGamesManagementAPI",
            dependencies: [
                .product(name: "OpenAPIRuntime", package: "swift-openapi-runtime"),
                .product(name: "OpenAPIURLSession", package: "swift-openapi-urlsession"),
            ],
            swiftSettings: apiSwiftSettings,
            plugins: [
                .plugin(name: "OpenAPIGenerator", package: "swift-openapi-generator"),
            ]
        ),
        // Firebase Management API (OpenAPI generator plugin target)
        .target(
            name: "FirebaseManagementAPI",
            dependencies: [
                .product(name: "OpenAPIRuntime", package: "swift-openapi-runtime"),
                .product(name: "OpenAPIURLSession", package: "swift-openapi-urlsession"),
            ],
            swiftSettings: apiSwiftSettings,
            plugins: [
                .plugin(name: "OpenAPIGenerator", package: "swift-openapi-generator"),
            ]
        ),
        .target(
            name: "AppleServices",
            dependencies: [
                "AppStoreConnectAPI",
                .product(name: "OpenAPIRuntime", package: "swift-openapi-runtime"),
                .product(name: "OpenAPIURLSession", package: "swift-openapi-urlsession"),
                .product(name: "Crypto", package: "swift-crypto"),
                .product(name: "CryptoExtras", package: "swift-crypto"),
                .product(name: "SwiftASN1", package: "swift-asn1"),
                .product(name: "X509", package: "swift-certificates"),
                .product(name: "Rainbow", package: "Rainbow"),
                .product(name: "Subprocess", package: "swift-subprocess"),
            ],
            swiftSettings: defaultSwiftSettings
        ),
        .target(
            name: "GoogleServices",
            dependencies: [
                "GooglePlayStoreAPI",
                "GooglePlayReportingAPI",
                "GooglePlayGamesConfigurationAPI",
                "GooglePlayIntegrityAPI",
                "GooglePlayCustomAppAPI",
                "GooglePlayGamesManagementAPI",
                "FirebaseManagementAPI",
                .product(name: "OpenAPIRuntime", package: "swift-openapi-runtime"),
                .product(name: "OpenAPIURLSession", package: "swift-openapi-urlsession"),
                .product(name: "Crypto", package: "swift-crypto"),
                .product(name: "CryptoExtras", package: "swift-crypto"),
            ],
            swiftSettings: defaultSwiftSettings
        ),
        // Marketing image renderer: layout + content JSON → JPEG, the same on macOS and Linux.
        .target(
            name: "MarketingRenderer",
            dependencies: ["CHarfBuzz", "CPixels", "CStb"],
            swiftSettings: rendererSwiftSettings
        ),
        // Text shaping, font variations and glyph outlines (vendored HarfBuzz amalgamation, C++).
        .target(
            name: "CHarfBuzz",
            exclude: ["src", "COPYING"],
            sources: ["harfbuzz-build.cc"],
            publicHeadersPath: "include",
            cxxSettings: [
                .headerSearchPath("src"),
                // WebAssembly (wasip1) has no threads: build HarfBuzz single-threaded there.
                .define("HB_NO_MT", .when(platforms: [.wasi])),
                .unsafeFlags(["-msimd128"], .when(platforms: [.wasi])),
            ]
        ),
        // MarketingRenderer as a JavaScript API (WebAssembly). Build it with
        // `swift package --swift-sdk <wasm sdk> js --product MarketingRendererWeb -c release`;
        // on other platforms it is an empty program.
        .executableTarget(
            name: "MarketingRendererWeb",
            dependencies: [
                "MarketingRenderer",
                .product(name: "JavaScriptKit", package: "JavaScriptKit", condition: .when(platforms: [.wasi])),
                .product(name: "JavaScriptEventLoop", package: "JavaScriptKit", condition: .when(platforms: [.wasi])),
            ],
            swiftSettings: rendererSwiftSettings
        ),
        // App Store review compliance scanner
        .target(
            name: "Compliance",
            dependencies: [
                "CStb",
                .product(name: "Crypto", package: "swift-crypto"),
                .product(name: "SwiftASN1", package: "swift-asn1"),
                .product(name: "X509", package: "swift-certificates"),
                .product(name: "Yams", package: "Yams"),
            ],
            swiftSettings: defaultSwiftSettings
        ),
        // Pixels as SIMD vectors (header only), for the renderer's inner loops.
        .target(name: "CPixels"),
        // PNG/JPEG decoding and JPEG/PNG encoding (vendored stb, C).
        .target(
            name: "CStb",
            exclude: ["stb_image.h", "stb_image_write.h"],
            sources: ["stb.c"],
            publicHeadersPath: "include",
            cSettings: [.unsafeFlags(["-msimd128"], .when(platforms: [.wasi]))]
        ),
        .executableTarget(
            name: "appitool",
            dependencies: [
                "AppleServices",
                "GoogleServices",
                "MarketingRenderer",
                "Compliance",
                "AppStoreConnectAPI",
                "GooglePlayStoreAPI",
                "GooglePlayReportingAPI",
                "GooglePlayGamesConfigurationAPI",
                "GooglePlayIntegrityAPI",
                "GooglePlayCustomAppAPI",
                "GooglePlayGamesManagementAPI",
                "FirebaseManagementAPI",
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
                .product(name: "OpenAPIRuntime", package: "swift-openapi-runtime"),
                .product(name: "OpenAPIURLSession", package: "swift-openapi-urlsession"),
                .product(name: "Crypto", package: "swift-crypto"),
                .product(name: "CryptoExtras", package: "swift-crypto"),
                .product(name: "SwiftASN1", package: "swift-asn1"),
                .product(name: "X509", package: "swift-certificates"),
                .product(name: "Rainbow", package: "Rainbow"),
                .product(name: "XcodeProj", package: "XcodeProj"),
                .product(name: "Subprocess", package: "swift-subprocess"),
                .product(name: "SystemPackage", package: "swift-system"),
                .product(name: "SwiftProtobuf", package: "swift-protobuf"),
                .product(name: "libwebp", package: "libwebp-Xcode"),
                .product(name: "Sigstore", package: "sigstore-swift"),
            ],
            swiftSettings: defaultSwiftSettings,
            linkerSettings: [
                .unsafeFlags([
                    "-Xlinker", "-dead_strip",
                    "-Xlinker", "-exported_symbol",
                    "-Xlinker", "_main",
                    "-Xlinker", "-x",
                ], .when(platforms: [.macOS], configuration: .release)),
                .unsafeFlags([
                    "-Xlinker", "--gc-sections",
                    "-Xlinker", "-s",
                ], .when(platforms: [.linux], configuration: .release)),
            ]
        ),

        .testTarget(
            name: "appitoolTests",
            dependencies: [
                "appitool",
                "AppleServices",
                "GoogleServices",
                "MarketingRenderer",
                "Compliance",
                .product(name: "Sigstore", package: "sigstore-swift"),
                .product(name: "SwiftProtobuf", package: "swift-protobuf"),
                .product(name: "libwebp", package: "libwebp-Xcode"),
            ],
            resources: [.copy("Fixtures")],
//            swiftSettings: defaultSwiftSettings
        ),
        .testTarget(
            name: "MarketingRendererTests",
            dependencies: ["MarketingRenderer"]
        ),
        .testTarget(
            name: "ComplianceTests",
            dependencies: [
                "Compliance",
                .product(name: "Crypto", package: "swift-crypto"),
                .product(name: "X509", package: "swift-certificates"),
            ]
        ),
    ],
    cxxLanguageStandard: .cxx17
)
