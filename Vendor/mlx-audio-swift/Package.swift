// swift-tools-version:6.3
// Vendored TTS subset of Neywa-Labs/mlx-audio-swift v0.2.2 (MIT License).

import PackageDescription

let package = Package(
    name: "MLXAudio",
    platforms: [
        .macOS(.v14),
        .iOS(.v17),
        .tvOS(.v17),
        .visionOS(.v1),
    ],
    products: [
        .library(name: "MLXAudioCore", targets: ["MLXAudioCore"]),
        .library(name: "MLXAudioCodecs", targets: ["MLXAudioCodecs"]),
        .library(name: "MLXAudioG2P", targets: ["MLXAudioG2P"]),
        .library(name: "MLXAudioTTS", targets: ["MLXAudioTTS"]),
    ],
    dependencies: [
        .package(url: "https://github.com/ml-explore/mlx-swift", .upToNextMajor(from: "0.33.0")),
        .package(url: "https://github.com/huggingface/swift-transformers", .upToNextMajor(from: "1.4.0")),
        .package(url: "https://github.com/huggingface/swift-huggingface.git", .upToNextMajor(from: "1.0.1")),
    ],
    targets: [
        .target(
            name: "MLXAudioCore",
            dependencies: [
                .product(name: "MLX", package: "mlx-swift"),
                .product(name: "MLXFast", package: "mlx-swift"),
                .product(name: "MLXNN", package: "mlx-swift"),
                .product(name: "HuggingFace", package: "swift-huggingface"),
            ],
            path: "Sources/MLXAudioCore"
        ),
        .target(
            name: "MLXAudioCodecs",
            dependencies: [
                "MLXAudioCore",
                .product(name: "MLX", package: "mlx-swift"),
                .product(name: "MLXFast", package: "mlx-swift"),
                .product(name: "MLXNN", package: "mlx-swift"),
                .product(name: "HuggingFace", package: "swift-huggingface"),
                .product(name: "Transformers", package: "swift-transformers"),
            ],
            path: "Sources/MLXAudioCodecs",
            exclude: ["MiMoAudioTokenizer/README.md", "NemotronVoiceChat/README.md"]
        ),
        .target(
            name: "MLXAudioG2P",
            dependencies: [
                .product(name: "MLX", package: "mlx-swift"),
                .product(name: "MLXNN", package: "mlx-swift"),
            ],
            path: "Sources/MLXAudioG2P"
        ),
        .target(
            name: "MLXAudioTTS",
            dependencies: [
                "MLXAudioCore",
                "MLXAudioCodecs",
                "MLXAudioG2P",
                .product(name: "MLX", package: "mlx-swift"),
                .product(name: "MLXFast", package: "mlx-swift"),
                .product(name: "MLXFFT", package: "mlx-swift"),
                .product(name: "MLXNN", package: "mlx-swift"),
                .product(name: "MLXRandom", package: "mlx-swift"),
                .product(name: "HuggingFace", package: "swift-huggingface"),
                .product(name: "Transformers", package: "swift-transformers"),
            ],
            path: "Sources/MLXAudioTTS",
            exclude: [
                "Models/KugelAudio/README.md",
                "Models/Maya2/README.md",
                "Models/MeloTTS/README.md",
                "Models/Bark/README.md",
                "Models/Chatterbox/README.md",
                "Models/Confucius4/README.md",
                "Models/Dia/README.md",
                "Models/EchoTTS/README.md",
                "Models/FishSpeech/README.md",
                "Models/Audio8/README.md",
                "Models/Llama/README.md",
                "Models/LongCatAudioDiT/README.md",
                "Models/StableAudio3/README.md",
                "Models/MingTiny/README.md",
                "Models/HiggsAudio3TTS/README.md",
                "Models/Rumik/README.md",
                "Models/HiggsAudioV2/README.md",
                "Models/Marvis/README.md",
                "Models/OuteTTS/README.md",
                "Models/PocketTTS/README.md",
                "Models/Qwen3/README.md",
                "Models/Qwen3TTS/README.md",
                "Models/Soprano/README.md",
                "Models/TADA/README.md",
                "Models/Ming/README.md",
                "Models/MingOmni/README.md",
                "Models/VibeVoice/README.md",
                "Models/VoxCPM/README.md",
                "Models/VoxCPM2/README.md",
                "Models/Zonos2/README.md",
                "Models/Zonos3/README.md",
                "Models/VibeVoiceTTS/README.md",
                "Models/VoxtralTTS/README.md",
                "Models/StyleTTS2/KittenTTS/README.md",
                "Models/StyleTTS2/Kokoro/README.md",
            ],
            resources: [
                .copy("Models/OuteTTS/outetts_default_speaker.json"),
                .copy("Models/Maya2/maya2_normalization_data.json"),
            ]
        ),
    ]
)
