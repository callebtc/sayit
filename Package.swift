// swift-tools-version: 6.2

import PackageDescription

let package = Package(
    name: "SayIt",
    defaultLocalization: "en",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .library(name: "SayItCore", targets: ["SayItCore"]),
        .library(name: "SayItProtocol", targets: ["SayItProtocol"]),
        .library(name: "SayItBackend", targets: ["SayItBackend"]),
        .library(name: "SayItXPC", targets: ["SayItXPC"]),
        .executable(name: "SayItAgent", targets: ["SayItAgent"]),
        .executable(
            name: "SayItSelectionAgent",
            targets: ["SayItSelectionAgent"]
        ),
        .executable(name: "SayItCLI", targets: ["SayItCLI"]),
        .executable(name: "SayIt", targets: ["SayIt"])
    ],
    dependencies: [
        .package(path: "Packages/PlaybackDSP"),
        .package(
            url: "https://github.com/huggingface/swift-transformers.git",
            exact: "1.4.0"
        ),
        .package(
            url: "https://github.com/arraypress/swift-tts.git",
            exact: "3.2.1"
        ),
        .package(
            url: "https://github.com/ml-explore/mlx-swift-lm.git",
            exact: "3.33.0"
        ),
        .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.9.6"),
        .package(
            url: "https://github.com/Blaizzy/mlx-audio-swift.git",
            revision: "cd0a5a594808ff649ae5cd50b3ecea41d71753e8"
        ),
        .package(
            url: "https://github.com/ml-explore/mlx-swift.git",
            revision: "00afc1ddefbd31b5440d6423ae7ad34941e13108"
        ),
        .package(
            url: "https://github.com/apple/swift-openapi-generator",
            exact: "1.11.1"
        ),
        .package(
            url: "https://github.com/apple/swift-openapi-runtime",
            from: "1.8.2"
        ),
        .package(
            url: "https://github.com/hummingbird-project/hummingbird.git",
            exact: "2.22.0"
        ),
        .package(
            url: "https://github.com/swift-server/swift-openapi-hummingbird",
            exact: "2.0.1"
        ),
        .package(
            url: "https://github.com/apple/swift-argument-parser",
            exact: "1.8.2"
        ),
        .package(
            url: "https://github.com/jpsim/Yams",
            exact: "6.2.2"
        )
    ],
    targets: [
        .target(
            name: "SayItProtocol",
            swiftSettings: [
                .enableUpcomingFeature("StrictConcurrency")
            ]
        ),
        .target(
            name: "SayItCore",
            resources: [
                .process("Resources")
            ],
            swiftSettings: [
                .enableUpcomingFeature("StrictConcurrency")
            ]
        ),
        .target(
            name: "SayItBackend",
            dependencies: [
                .product(name: "PlaybackDSP", package: "PlaybackDSP"),
                .product(name: "DramaTTS", package: "swift-tts"),
                .product(name: "SupertonicTTS", package: "swift-tts"),
                .product(name: "SpeechSynthesizer", package: "swift-tts"),
                "SayItCore",
                "SayItProtocol",
                .product(name: "MLX", package: "mlx-swift"),
                .product(name: "MLXNN", package: "mlx-swift"),
                .product(name: "Transformers", package: "swift-transformers"),
                .product(name: "MLXAudioCore", package: "mlx-audio-swift"),
                .product(name: "MLXAudioTTS", package: "mlx-audio-swift")
            ],
            swiftSettings: [
                .enableUpcomingFeature("StrictConcurrency")
            ]
        ),
        .target(
            name: "SayItXPC",
            dependencies: ["SayItProtocol"],
            swiftSettings: [
                .enableUpcomingFeature("StrictConcurrency")
            ],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("Security")
            ]
        ),
        .target(
            name: "SayItHTTP",
            dependencies: [
                "SayItBackend",
                "SayItProtocol",
                .product(name: "Hummingbird", package: "hummingbird"),
                .product(
                    name: "OpenAPIHummingbird",
                    package: "swift-openapi-hummingbird"
                ),
                .product(
                    name: "OpenAPIRuntime",
                    package: "swift-openapi-runtime"
                ),
                .product(name: "Yams", package: "Yams")
            ],
            resources: [
                .copy("openapi.yaml")
            ],
            swiftSettings: [
                .enableUpcomingFeature("StrictConcurrency")
            ],
            plugins: [
                .plugin(
                    name: "OpenAPIGenerator",
                    package: "swift-openapi-generator"
                )
            ]
        ),
        .executableTarget(
            name: "SayItAgent",
            dependencies: [
                "SayItBackend",
                "SayItCore",
                "SayItHTTP",
                "SayItProtocol",
                "SayItXPC"
            ],
            swiftSettings: [
                .enableUpcomingFeature("StrictConcurrency")
            ],
            linkerSettings: [
                .linkedFramework("Security")
            ]
        ),
        .executableTarget(
            name: "SayItSelectionAgent",
            dependencies: [
                "SayItProtocol",
                "SayItXPC"
            ],
            swiftSettings: [
                .enableUpcomingFeature("StrictConcurrency")
            ],
            linkerSettings: [
                .linkedFramework("ApplicationServices"),
                .linkedFramework("AppKit")
            ]
        ),
        .executableTarget(
            name: "SayItCLI",
            dependencies: [
                "SayItCore",
                "SayItProtocol",
                "SayItXPC",
                .product(
                    name: "ArgumentParser",
                    package: "swift-argument-parser"
                )
            ],
            swiftSettings: [
                .enableUpcomingFeature("StrictConcurrency")
            ]
        ),
        .executableTarget(
            name: "SayIt",
            dependencies: [
                .product(name: "Sparkle", package: "Sparkle"),
                "SayItBackend",
                "SayItCore",
                "SayItProtocol",
                "SayItXPC",
                .product(name: "MLXAudioCore", package: "mlx-audio-swift"),
                .product(name: "MLXAudioTTS", package: "mlx-audio-swift")
            ],
            resources: [
                .process("Resources")
            ],
            swiftSettings: [
                .enableUpcomingFeature("StrictConcurrency")
            ],
            linkerSettings: [
                .linkedFramework("Carbon")
            ]
        ),
        .testTarget(
            name: "SayItCLITests",
            dependencies: [
                "SayItCLI",
                .product(name: "ArgumentParser", package: "swift-argument-parser")
            ]
        ),
        .testTarget(
            name: "SayItCoreTests",
            dependencies: ["SayItCore"],
            resources: [
                .process("Fixtures")
            ],
            swiftSettings: [
                .enableUpcomingFeature("StrictConcurrency")
            ]
        ),
        .testTarget(
            name: "SayItXPCTests",
            dependencies: ["SayItXPC"]
        ),
        .testTarget(
            name: "SayItProtocolTests",
            dependencies: ["SayItProtocol"],
            swiftSettings: [
                .enableUpcomingFeature("StrictConcurrency")
            ]
        ),
        .testTarget(
            name: "SayItSelectionAgentTests",
            dependencies: ["SayItProtocol", "SayItXPC"],
            swiftSettings: [
                .enableUpcomingFeature("StrictConcurrency")
            ]
        ),
        .testTarget(
            name: "SayItBackendTests",
            dependencies: ["SayItBackend", "SayItProtocol"],
            swiftSettings: [
                .enableUpcomingFeature("StrictConcurrency")
            ]
        ),
        .testTarget(
            name: "SayItPlaybackTests",
            dependencies: ["SayIt", "SayItBackend"],
            swiftSettings: [
                .enableUpcomingFeature("StrictConcurrency")
            ]
        ),
        .testTarget(
            name: "SayItHTTPTests",
            dependencies: [
                "SayItCore",
                "SayItBackend",
                "SayItHTTP",
                "SayItProtocol",
                .product(
                    name: "HummingbirdTesting",
                    package: "hummingbird"
                )
            ],
            swiftSettings: [
                .enableUpcomingFeature("StrictConcurrency")
            ]
        )
    ]
)
