# Third-party components

CortexRAG contains or builds on the following projects. The licence texts are in [`LICENSES/`](LICENSES) and inside the app
under `Contents/Resources/LICENSES`. The search models are downloaded separately and have licences of their own.

## Code in this repository

| Folder | Source | Licence |
|---|---|---|
| `Sources/EmbeddingGemma2MLX` | [EmbeddingGemma2Swift](https://github.com/Obscyra-app/EmbeddingGemma2Swift): EmbeddingGemma 2 on MLX; informed by mlx-vlm and Pillow | MIT |

## Libraries added while building

| Library | Used for | Licence |
|---|---|---|
| [llama.cpp](https://github.com/ggml-org/llama.cpp) | Search and re-ranking models on the GPU | MIT |
| [mlx-swift](https://github.com/ml-explore/mlx-swift) | Models on MLX | MIT |
| [swift-transformers](https://github.com/huggingface/swift-transformers), [swift-huggingface](https://github.com/huggingface/swift-huggingface), [swift-jinja](https://github.com/huggingface/swift-jinja) | Tokenizers | Apache-2.0 |
| [swift-crypto](https://github.com/apple/swift-crypto), [swift-asn1](https://github.com/apple/swift-asn1), [swift-collections](https://github.com/apple/swift-collections), [swift-numerics](https://github.com/apple/swift-numerics) | Needed by the libraries above | Apache-2.0 |
| [EventSource](https://github.com/mattt/EventSource), [yyjson](https://github.com/ibireme/yyjson) | Needed by the libraries above | MIT |
