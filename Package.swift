// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "Quill",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(
            name: "QuillCore",
            targets: ["QuillCore"]
        ),
        .library(
            name: "QuillSpeechMAI",
            targets: ["QuillSpeechMAI"]
        ),
        .library(
            name: "QuillSpeechGoogle",
            targets: ["QuillSpeechGoogle"]
        ),
        .library(
            name: "QuillPlatform",
            targets: ["QuillPlatform"]
        ),
        .executable(
            name: "QuillApp",
            targets: ["QuillApp"]
        ),
        .executable(
            name: "quill",
            targets: ["QuillCLI"]
        )
    ],
    targets: [
        .target(
            name: "ObjCAudioExceptionBridge",
            path: "Sources/ObjCAudioExceptionBridge",
            publicHeadersPath: "include"
        ),
        .target(
            name: "QuillCore",
            dependencies: ["ObjCAudioExceptionBridge"],
            path: "Sources/QuillCore",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .target(
            name: "QuillSpeechMAI",
            dependencies: ["QuillCore"],
            path: "Sources/QuillSpeechMAI",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .target(
            name: "QuillSpeechGoogle",
            dependencies: ["QuillCore"],
            path: "Sources/QuillSpeechGoogle",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .target(
            name: "QuillPlatform",
            dependencies: ["QuillCore"],
            path: "Sources/QuillPlatform",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .executableTarget(
            name: "QuillApp",
            dependencies: [
                "QuillCore",
                "QuillSpeechMAI",
                "QuillSpeechGoogle",
                "QuillPlatform",
                "ObjCAudioExceptionBridge"
            ],
            path: "Sources/QuillApp",
            exclude: ["Resources"],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .executableTarget(
            name: "QuillCLI",
            dependencies: ["QuillCore", "QuillSpeechMAI", "QuillSpeechGoogle", "QuillPlatform"],
            path: "Sources/QuillCLI",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .testTarget(
            name: "QuillCoreTests",
            dependencies: ["QuillCore", "QuillPlatform", "ObjCAudioExceptionBridge"],
            path: "Tests/QuillCoreTests",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .testTarget(
            name: "QuillSpeechMAITests",
            dependencies: ["QuillCore", "QuillSpeechMAI"],
            path: "Tests/QuillSpeechMAITests",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .testTarget(
            name: "QuillSpeechGoogleTests",
            dependencies: ["QuillCore", "QuillSpeechGoogle"],
            path: "Tests/QuillSpeechGoogleTests",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .testTarget(
            name: "QuillIntegrationTests",
            dependencies: ["QuillCore", "QuillSpeechMAI", "QuillSpeechGoogle", "QuillPlatform"],
            path: "Tests/QuillIntegrationTests",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        )
    ]
)
