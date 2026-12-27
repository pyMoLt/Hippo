# Changelog

All notable changes to Hippo. Version 1 of the app was called CortexRAG.

## 2.0.1

### Added

- **Apple Silicon hardware & memory profiles**: Hippo detects chip generation, exact kernel-reported core tiers (`sysctl hw.perflevelN.name`, from M1 through M6+), and unified memory (`Auto`, `16 GB`, `24 GB`, `48 GB`, `64 GB+`) to scale PDF/Vision workers, batch sizes, llama.cpp context, MLX cache limits, Dual GPU + ANE indexing, and local LLM concurrency safely, with one-click *Apply recommendations* under **Settings → Energy**.
- **Desktop Mac support**: Mac mini, iMac, Mac Studio, and Mac Pro hide battery-only controls, show a `Desktop` status badge, and offer a sustained indexing load cap (`Full`, `Quiet 65%`, `Ultra quiet 40%`) alongside Hippo's existing MacBook Watt control.
- **oMLX per-request GPU Watt limit**: When the local LLM Watt cap is enabled on a local oMLX endpoint, Hippo also sends oMLX's documented `gpu_power_limit_w` parameter (effective on MacBooks and Desktop Macs).

### Changed

- **Unified Settings mode bars**: Replaced heavy 2×2 / 3-card grids on **Energy**, **Indexing**, **Models**, and **Search → Re-ranking** with a unified, single-row horizontal pill bar (`FlowModeStrip`) that automatically scrolls horizontally when space gets tight; kept the 2×2 detail cards for **RAG Store Engine** and fixed narrow-window truncation. Added a dynamic worker picker matching the detected Mac's safe upper bound and adjusted efficiency-core wording dynamically for chips without an Efficiency tier.

### Fixed

- **Language-switch relaunch**: Clicking *Restart now* after changing the interface language now waits for the current process to exit cleanly before reopening Hippo in the selected language, and switching back to system language reliably offers the restart button.

## 2.0.0

CortexRAG is now Hippo, and it has grown from a search app into a place to read and study.

On the first launch Hippo takes over your CortexRAG library, nothing has to be indexed again. It needs macOS 26 or newer. The command-line tool is now called `hippo-cli`; agents that start `cortexrag-cli` need the new path from the **Agents** page. Old names of MCP tools and environment variables keep working.

### Added

**Reading**

- **A reader of its own**: ask about the page, the document or your whole library next to the text. If the open document has no answer, Hippo looks through the others by itself and says so. Two questions that lead on follow every answer.
- **Single files**: open and question a file that is not in your library. Nothing is stored.
- **Search inside a document** by exact words and by meaning, and see what your other documents say about a passage.
- **Study mode** with a queue, reading progress, highlights to recall, figures with covered labels, and reading aloud.
- `.pptx` with speaker notes, `.xlsx`, `.csv` and `.tsv` open without other software. The space bar shows a quick preview.

**Studying**

- **Study material from your documents**: study sheets, comparison tables, exam questions, quizzes, clinical cases, timelines, infographics, mind maps, slide decks and podcasts, each statement with its source. Numbers that do not stand on the cited page are pointed out.
- **Topic map and study plans**: hundreds of documents sorted by topic and spread over the days until the exam. No document is left out.
- **Flashcards** scheduled with FSRS-5, rated with the keys 1 to 4, with export to Anki.
- **Export** as PDF, Markdown, LaTeX, PowerPoint, CSV or audio, and as a study bundle of a whole topic.
- Everything you create is kept in one place, with pins, archive and trash. Creating can be cancelled at any time.

**Searching**

- **Recordings**: lectures and videos are transcribed on your Mac and can be searched to the minute.
- **More models to choose from**: Nemotron 3.5 Embed, Qwen3-Embedding, Jina v5, Granite R2 and your own GGUF models from Hugging Face, plus six rerankers. The *Lab* compares them on your own library.
- **Connected search** links terms and chapters across documents, and *Deep research* searches in several steps.
- Parts of German compound words, typos, similar passages, other wordings of a question, and filters for slides, scripts, books and tables.
- **Quick Search** above any app (`⌥⌘Space`), Services menu, Shortcuts and `hippo://` links.

**Language models**

- **Your values or the server's**: thinking, temperature, length and every other parameter is either the server's default or your own value, for each model and each task.
- **Several servers** side by side, a different one per task, and Apple Intelligence without any server.
- **If a server rejects a parameter**, Hippo asks once more without the optional ones.
- Local servers can be started, loaded and unloaded by Hippo.

**On your Mac**

- **Four energy modes**, and a limit in watts for indexing and for local language models.
- **Neural Engine**: search models, transcription and voices can run there and leave the graphics processor free.
- **API keys are encrypted** with a key in the Secure Enclave of your Mac.
- `hippo-cli` and the MCP server speak English and German. The short command for the Terminal is set up with one click.
- A setup assistant, which you can open again at any time.

### Changed

- macOS 26 is the minimum.
- Search needs about 1.5 ms for 32,000 passages.
- Long chats scroll smoothly, and follow-up questions can sit in a small button, a slim line or a large floating field.
- Memory is released when the app is idle. Embedding with MLX no longer takes tens of gigabytes.

### Fixed

- German questions with words that also exist in English were answered in English.
- Passages were filed under the last heading of a page instead of their own. This applies to newly added documents.
- Changing a filter during a search could leave the answer to the question before on the screen.
- The check of watched folders read copies of known documents again each time.
- The setup assistant forgot that it had been completed.
- If both the language model and its replacement fail, Hippo names both reasons. Errors of a proxy are shown in plain words instead of HTML.

## 1.0.0

### Added
- **Multimodal Hybrid Search**: Local 768-dimensional Matryoshka text and image embeddings via **Google EmbeddingGemma 2** (`llama.cpp` Metal Q8_0 and **MLX Swift**), fused with SQLite FTS5 BM25 keyword search using Reciprocal Rank Fusion (RRF).
- **Apple Vision Figure Pipeline**: Automatic detection, cropping, deduplication, and PDF text-layer caption extraction for textbook figures, lecture slides, charts, and tables.
- **Hierarchical Library & Folder Tree**: Organize documents by Area (*Bereich*), Topic (*Thema*), and watched folders while keeping original PDFs in place on disk.
- **Instant Peek & Built-in PDF Reader**: Space-bar preview modal and full PDF reader with multi-line passage highlighting, outline browser, and extracted figure thumbnails.
- **Cited AI Synthesis & Multi-Turn Follow-Ups**: Streaming answers with clickable `[1]`, `[2]` passage citations, math/LaTeX/HTML rendering, prompt KV-cache reuse across follow-up questions, and local/remote server profiles (`oMLX`, `LM Studio`, `Ollama`) with automatic failover.
- **Optional Cross-Encoder Reranking**: Built-in lexical cross-scorer plus one-click download for `bge-reranker-v2-m3` and `Qwen3-Reranker-0.6B` (GGUF Q8_0 on Metal).
- **CLI & MCP Server (`cortexrag-cli`)**: Embedded command-line tool and `stdio` JSON-RPC 2.0 MCP server exposing library browsing, token-budgeted knowledge search, figure search, on-demand page figure cropping, and base64 multimodal image blocks.
- **Smart Power & Memory Management**: Configurable AC/battery indexing throttle modes (*Turbo*, *Balanced*, *Minimal*), Low Power Mode auto-pause, and automatic idle GPU memory unloading.
- **Bilingual Interface**: Full English and German localization with customizable accent colors and light/dark appearance.
