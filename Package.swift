// swift-tools-version: 6.3
import PackageDescription

let vendor = "\(Context.packageDirectory)/Vendor"
let llamaLink: [LinkerSetting] = [.unsafeFlags(["-L\(vendor)/llama/lib"])]

let package = Package(
    name: "Hippo",
    platforms: [.macOS(.v26)],
    products: [
        .library(name: "HippoCore", targets: ["HippoCore"]),
        .library(name: "FlowUI", targets: ["FlowUI"]),
        .library(name: "HippoEmbedders", targets: ["HippoEmbedders"]),
        .library(name: "HippoVision", targets: ["HippoVision"]),
        .library(name: "HippoAudio", targets: ["HippoAudio"]),
        .library(name: "HippoIPC", targets: ["HippoIPC"]),
        .executable(name: "HippoApp", targets: ["HippoApp"]),
        .executable(name: "hippo", targets: ["hippo-cli"])
    ],
    dependencies: [
        .package(url: "https://github.com/ml-explore/mlx-swift", exact: "0.33.0"),
        .package(url: "https://github.com/huggingface/swift-transformers", exact: "1.4.0"),
        .package(url: "https://github.com/FluidInference/FluidAudio", exact: "0.18.7", traits: ["TTS", "Diarizer"]),
        .package(url: "https://github.com/gradium-ai/xn-ptts", exact: "0.9.0"),
        .package(url: "https://github.com/huggingface/swift-huggingface.git", "1.0.1"..<"2.0.0"),
        .package(path: "Vendor/mlx-audio-swift")
    ],
    targets: [
        .systemLibrary(name: "CLlama", path: "Sources/CLlama"),
        .target(
            name: "EmbeddingGemma2MLX",
            dependencies: [
                .product(name: "MLX", package: "mlx-swift"),
                .product(name: "MLXNN", package: "mlx-swift"),
                .product(name: "MLXFast", package: "mlx-swift"),
                .product(name: "Tokenizers", package: "swift-transformers")
            ],
            path: "Sources/EmbeddingGemma2MLX"
        ),
        .target(
            name: "HippoCore",
            dependencies: [],
            path: "Sources/HippoCore",
            linkerSettings: [.linkedLibrary("sqlite3"), .linkedFramework("Accelerate"), .linkedFramework("IOKit")]
        ),
        .target(
            name: "FlowUI",
            dependencies: ["HippoCore"],
            path: "Sources/FlowUI"
        ),
        .target(
            name: "HippoEmbedders",
            dependencies: [
                "HippoCore",
                "CLlama",
                "EmbeddingGemma2MLX",
                .product(name: "MLX", package: "mlx-swift"),
                .product(name: "MLXNN", package: "mlx-swift"),
                .product(name: "MLXFast", package: "mlx-swift"),
                .product(name: "Tokenizers", package: "swift-transformers")
            ],
            path: "Sources/HippoEmbedders",
            linkerSettings: llamaLink + [.linkedFramework("CoreML")]
        ),
        .target(
            name: "HippoVision",
            dependencies: ["HippoCore"],
            path: "Sources/HippoVision",
            linkerSettings: [
                .linkedFramework("PDFKit"),
                .linkedFramework("Vision"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("ImageIO"),
                .linkedFramework("AppKit")
            ]
        ),
        .target(
            name: "CoreAISpeechVendored",
            dependencies: [
                .product(name: "Tokenizers", package: "swift-transformers")
            ],
            path: "Sources/CoreAISpeechVendored",
            exclude: ["LICENSE-coreai-models.txt"],
            swiftSettings: [
                .unsafeFlags(["-Xfrontend", "-disable-autolink-framework", "-Xfrontend", "CoreAI"])
            ],
            linkerSettings: [
                .unsafeFlags(["-weak_framework", "CoreAI"])
            ]
        ),
        .target(
            name: "CohereTranscribe2CoreAI",
            dependencies: [],
            path: "Sources/CohereTranscribe2CoreAI",
            swiftSettings: [
                .enableExperimentalFeature("Lifetimes"),
                .unsafeFlags(["-Xfrontend", "-disable-autolink-framework", "-Xfrontend", "CoreAI"])
            ],
            linkerSettings: [
                .unsafeFlags(["-weak_framework", "CoreAI"])
            ]
        ),
        .target(
            name: "CohereTranscribe2ASR",
            dependencies: [
                .product(name: "MLX", package: "mlx-swift"),
                .product(name: "MLXNN", package: "mlx-swift"),
                .product(name: "MLXFast", package: "mlx-swift"),
                .product(name: "MLXFFT", package: "mlx-swift")
            ],
            path: "Sources/CohereTranscribe2ASR"
        ),
        .target(
            name: "HippoAudio",
            dependencies: [
                "HippoCore",
                "CoreAISpeechVendored",
                "CohereTranscribe2CoreAI",
                "CohereTranscribe2ASR",
                .product(name: "FluidAudio", package: "FluidAudio"),
                .product(name: "ptts", package: "xn-ptts"),
                .product(name: "HuggingFace", package: "swift-huggingface"),
                .product(name: "MLXAudioCore", package: "mlx-audio-swift"),
                .product(name: "MLXAudioTTS", package: "mlx-audio-swift"),
                .product(name: "MLX", package: "mlx-swift"),
                .product(name: "MLXNN", package: "mlx-swift"),
                .product(name: "MLXFast", package: "mlx-swift"),
                .product(name: "MLXFFT", package: "mlx-swift")
            ],
            path: "Sources/HippoAudio",
            linkerSettings: [
                .linkedFramework("AVFoundation"),
                .linkedFramework("CoreML"),
                .linkedFramework("Speech"),
                .unsafeFlags(["-weak_framework", "CoreAI"])
            ]
        ),
        .target(
            name: "CoreAILanguageVendored",
            dependencies: [
                "HippoCore",
                .product(name: "Tokenizers", package: "swift-transformers"),
                .product(name: "Hub", package: "swift-transformers"),
                .product(name: "Transformers", package: "swift-transformers")
            ],
            path: "Sources/CoreAILanguageVendored",
            exclude: ["LICENSE-coreai-models-zoo.txt"],
            swiftSettings: [
                .enableExperimentalFeature("Lifetimes"),
                .unsafeFlags(["-Xfrontend", "-disable-autolink-framework", "-Xfrontend", "CoreAI"])
            ],
            linkerSettings: [
                .unsafeFlags(["-weak_framework", "CoreAI"])
            ]
        ),
        .target(
            name: "HippoIPC",
            dependencies: ["HippoCore", "HippoEmbedders", "HippoVision", "HippoAudio"],
            path: "Sources/HippoIPC",
            linkerSettings: llamaLink
        ),
        .executableTarget(
            name: "HippoApp",
            dependencies: ["HippoCore", "FlowUI", "HippoEmbedders", "HippoVision", "HippoAudio", "HippoIPC", "CoreAILanguageVendored"],
            path: "Sources/HippoApp",
            linkerSettings: llamaLink + [.unsafeFlags(["-weak_framework", "CoreAI"])]
        ),
        .executableTarget(
            name: "hippo-cli",
            dependencies: ["HippoCore", "HippoEmbedders", "HippoVision", "HippoAudio", "HippoIPC"],
            path: "Sources/hippo-cli",
            linkerSettings: llamaLink
        ),
        .testTarget(
            name: "HippoTests",
            dependencies: ["HippoCore", "FlowUI", "HippoEmbedders", "HippoVision", "HippoAudio", "HippoIPC", "HippoApp", "CoreAILanguageVendored"],
            path: "Tests/HippoTests",
            linkerSettings: llamaLink
        )
    ]
)
