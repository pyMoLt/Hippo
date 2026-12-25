# Third-party components

Hippo contains or builds on the following projects. The licence texts are in [`LICENSES/`](LICENSES) and inside the app
under `Contents/Resources/LICENSES`. Search, speech and voice models are not part of Hippo; the app shows their licences
before you download them.

## Code in this repository

| Folder | Source | Licence |
|---|---|---|
| `Sources/EmbeddingGemma2MLX` | [EmbeddingGemma2Swift](https://github.com/Obscyra-app/EmbeddingGemma2Swift): EmbeddingGemma 2 for text, images and audio on MLX; informed by mlx-vlm and Pillow | MIT |
| `Sources/CoreAISpeechVendored` | Apple `coreai-models`: speech recognition on the Neural Engine | BSD-3-Clause |
| `Sources/CoreAILanguageVendored` | Apple `coreai-models`, with changes from [john-rocky/coreai-models](https://github.com/john-rocky/coreai-models): language models on the Neural Engine | BSD-3-Clause |
| `Sources/CohereTranscribe2ASR` | Port of `cohere_asr_v2` from mlx-audio, itself adapted from Hugging Face Transformers | MIT, Apache-2.0 |
| `Sources/CohereTranscribe2CoreAI` | Host for the `cohere-transcribe-2.0-nano-glade` bundles by coder543 | Apache-2.0 |
| `Sources/HippoAudio/WhisperMLX` | MLX port of [OpenAI Whisper](https://github.com/openai/whisper) | MIT |
| `Vendor/mlx-audio-swift` | Voice part of [mlx-audio-swift](https://github.com/Neywa-Labs/mlx-audio-swift) v0.2.2 | MIT |
| `Helpers/phonon-coreml-export` | Export helper of [xn-ptts](https://github.com/gradium-ai/xn-ptts) v0.9.0 | MIT or Apache-2.0 |

## Libraries added while building

| Library | Used for | Licence |
|---|---|---|
| [llama.cpp](https://github.com/ggml-org/llama.cpp) | Search and re-sorting models on the GPU | MIT |
| [mlx-swift](https://github.com/ml-explore/mlx-swift) | Models on MLX | MIT |
| [FluidAudio](https://github.com/FluidInference/FluidAudio) | Transcription and voices on the Neural Engine | Apache-2.0 |
| [xn-ptts](https://github.com/gradium-ai/xn-ptts) | Phonon voices | MIT or Apache-2.0 |
| [swift-transformers](https://github.com/huggingface/swift-transformers), [swift-huggingface](https://github.com/huggingface/swift-huggingface), [swift-jinja](https://github.com/huggingface/swift-jinja) | Tokenizers, chat templates, model downloads | Apache-2.0 |
| [swift-crypto](https://github.com/apple/swift-crypto), [swift-asn1](https://github.com/apple/swift-asn1), [swift-collections](https://github.com/apple/swift-collections), [swift-numerics](https://github.com/apple/swift-numerics) | Needed by the libraries above | Apache-2.0 |
| [EventSource](https://github.com/mattt/EventSource), [yyjson](https://github.com/ibireme/yyjson) | Needed by the libraries above | MIT |

[Typst](https://github.com/typst/typst) (Apache-2.0) and LibreOffice are not included. Hippo uses them if you install them.
