<p align="center">
  <img src=".github/assets/icon.png" width="128" height="128" alt="Hippo icon">
</p>

<h1 align="center">Hippo</h1>

<p align="center">
  <strong>Ask your own documents. Everything stays on your Mac.</strong><br>
  Search · answers with sources · a reader that explains · study material · access for AI agents
</p>

<p align="center">
  <a href="https://github.com/pyMoLt/Hippo/releases/latest"><img src="https://img.shields.io/github/v/release/pyMoLt/Hippo?label=download&color=6c5ce7" alt="Latest release"></a>
  <img src="https://img.shields.io/badge/macOS-26%2B-555" alt="macOS 26+">
  <img src="https://img.shields.io/badge/Apple%20Silicon-only-555" alt="Apple Silicon">
  <img src="https://img.shields.io/badge/Swift-6-f05138" alt="Swift 6">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-555" alt="MIT license"></a>
</p>

<p align="center">
  <img src=".github/assets/overview.webp" width="860" alt="A question about the Raft algorithm, answered from lecture notes with numbered sources">
</p>

Lecture slides, textbooks, scripts, recordings: the answer is somewhere in there. Drop your folders into Hippo and ask. It finds the passage, the figure or the minute of the lecture, writes an answer, and every `[1]` takes you to the exact place it came from.

Search, text recognition, transcription and reading aloud run on your Mac. For written answers Hippo talks to a language model **you** run, on this Mac or in your network, or to Apple Intelligence. There is no account, no subscription and no telemetry.

> **You know this app as CortexRAG?** Hippo is the same project under a new name. On the first launch it takes over your library. Nothing has to be indexed again.

## What it does

### Find it, with proof

Ask a question or type a few words. Hippo searches by meaning and by exact words at once, in German and English, and also finds figures and tables. Drop in a picture to find similar ones. Follow-up questions build on the conversation, and *Connected* search links terms across documents.

Click a source to see the original wording, the page and the figure. If your documents do not say something, the model is told to admit it instead of guessing.

<p align="center">
  <img src=".github/assets/figures.webp" width="860" alt="Search for figures in dark mode: the Frank–Starling curves with an answer above">
</p>

### Read with someone who knows the rest

Open a document and ask about the page in front of you, the whole document or your library. After each answer Hippo suggests two questions that lead on, or quizzes you. If the open document has no answer, it looks through your other documents by itself and tells you that it did.

This also works with a **single file** that is not in your library: open it, ask, close it. Nothing is stored.

<p align="center">
  <img src=".github/assets/reader.webp" width="860" alt="The reader with a page about the heart, an answer next to it and suggested follow-up questions">
</p>

- Search a script by meaning, not only by words, and see what your other documents say about a passage.
- Highlight, take notes, cover your highlights and recall them, or turn a figure into a card with hidden labels.
- Have the text read aloud sentence by sentence, with a voice on your Mac.
- **Study mode** walks you through a folder: learned, skip, repeat.

### Turn your material into study material

Pick documents and a topic. Hippo makes study sheets, comparison tables, exam questions, quizzes, clinical cases, timelines, infographics, mind maps, slide decks and podcasts from them, and only from them. Statements carry their source, and numbers that do not stand on the cited page are pointed out.

<p align="center">
  <img src=".github/assets/infographic.webp" width="420" alt="Infographic about cardiac output with key figures and topic panels">
  <img src=".github/assets/slides.webp" width="420" alt="Slide deck with the four steps of a leader election">
</p>
<p align="center">
  <img src=".github/assets/quiz.webp" width="420" alt="Multiple-choice quiz with explanations and links to the source">
  <img src=".github/assets/plan.webp" width="420" alt="Topic map and study plan made from the library">
</p>

- **Study plans** sort hundreds of documents by topic and spread them over the days until your exam. No document is left out.
- **Flashcards** are scheduled with FSRS-5 and can be exported to Anki.
- **Slide decks** come with speaker notes and open in PowerPoint; sheets are saved as PDF, Markdown or LaTeX.

### Keep one library for everything

Your files stay where they are. Hippo links them, watches the folders you choose and picks up what is new. PDFs, Office files, e-books, web pages and recordings stand on the same shelves, with your progress on each of them.

<p align="center">
  <img src=".github/assets/library.webp" width="860" alt="The library with recently opened documents and shelves by subject">
</p>

### Let your agents look things up

Coding agents and scripts can search your library through a command-line tool and an MCP server. They see what you allow: the whole library, only your current selection, or nothing. [How to connect them](#agents-cli-and-mcp)

<details>
<summary><strong>More details</strong></summary>

<br>

- **Formats**: PDF, Word, RTF, OpenDocument, Pages, PowerPoint, Keynote, Excel, CSV, EPUB, Markdown, HTML, plain text; audio (`m4a`, `mp3`, `wav`, `flac` …) and video (`mp4`, `mov`, `m4v`). `.pptx`, `.xlsx` and `.csv` are read without other software. Pages, Keynote and older Office formats need the free LibreOffice, which also draws slides exactly as they look.
- **Scans and figures**: Apple Vision reads scanned pages and cuts out diagrams, charts and tables with their captions.
- **Recordings**: transcribed on your Mac, with a transcript that follows the playback.
- **Quick Search**: `⌥⌘Space` opens a search field above any app. No accessibility permission needed.
- **macOS**: Services menu, Shortcuts actions, `hippo://` links, and a menu bar icon that takes files.
- **Energy**: *Power saver*, *Balanced*, *Maximum* or automatic. Indexing can pause on battery, and local language models can be held to a number of watts.
- **Your model, your settings**: several servers side by side, a different one per task, and every parameter is either the server's default or your own value.
- **Look**: light and dark, accent colours, text sizes, and three styles for the follow-up field.
- **Languages**: English and German. The search works across both.

</details>

## What you need

- A Mac with Apple Silicon and macOS 26 or newer.
- About 1 GB for the search model, which the setup assistant downloads.
- For written answers *(optional)*: a language model. Search, reader and library work without one.

| Language model | Good to know |
|---|---|
| [**oMLX**](https://github.com/jundot/omlx) *(recommended)* | Fast on Apple Silicon and keeps the conversation in memory, so follow-up questions start quickly |
| **LM Studio**, **Ollama** | Easy to set up; Hippo can load and unload their models |
| **Any OpenAI-compatible server** | On this Mac, in your network or elsewhere |
| **Apple Intelligence** | Built into macOS, no server needed, shorter answers |

A model that understands images can also explain figures and scanned pages.

## Install

1. Download the DMG from [Releases](https://github.com/pyMoLt/Hippo/releases/latest), open it and drag **Hippo** onto the Applications folder. There is also a ZIP with the same app.
2. The app is signed locally and not notarized by Apple, so macOS blocks the first launch. Open it once, then go to **System Settings → Privacy & Security** and click **Open Anyway**. Or run this in Terminal:
   ```bash
   xattr -dr com.apple.quarantine /Applications/Hippo.app
   ```
3. The setup assistant downloads the search model and connects your language model. You can skip every step and come back later.

Coming from CortexRAG? Quit it first, then open Hippo. Once your library is there, you can delete the old app.

## Models

You can start with the defaults. Under **Settings → Models** you can switch, compare models on your own library in the *Lab*, or add your own GGUF model from Hugging Face. A new search model builds its index in the background while the old one keeps working.

| Task | Default | Alternatives |
|---|---|---|
| **Search** (text, images, audio) | EmbeddingGemma 2, on the GPU or the Neural Engine | **Nemotron 3.5 Embed 1B** for the best results in our tests, Qwen3-Embedding, Jina v5 omni, Granite R2 |
| **Sorting the best hits** *(optional)* | Built-in word rules | Nemotron 3.5 Rerank 1B, Qwen3-VL-Reranker 2B, Qwen3 Reranker 0.6B, BGE v2-M3, Jina m0 and v3 |
| **Transcription** | Apple SpeechAnalyzer | Parakeet, Cohere Transcribe 2, Whisper Large v3 Turbo |
| **Voices** | macOS voices | Supertonic 3, Pocket TTS, Kokoro and others |

Models are downloaded only when you choose them. Each one shows its licence first; some, such as Jina, are for private use only.

**How fast is it?** Measured on a MacBook Pro with M5 Pro, a library of about 590 documents with 32,000 passages, and a local 35B model:

| Step | Result |
|---|---|
| Finding candidates among 32,000 passages | about 1.5 ms |
| Whole search including re-sorting | 1 to 1.5 s (the first one after launch takes longer) |
| First word of a follow-up answer | 0.3 to 1.4 s, with 55 to 93 % of the request taken from the cache |
| App in the background | about 0.1 % CPU |

## Agents: CLI and MCP

The command-line tool is part of the app and works while Hippo is running. The **Agents** switch in the sidebar allows or blocks access; quitting Hippo ends it as well.

To use it by its short name, choose `hippo-cli` or `hippo` in the setup assistant or on the **Agents** page and click **Set up**. macOS asks once for the administrator password. The full path `/Applications/Hippo.app/Contents/MacOS/hippo-cli` works without any setup.

```bash
hippo-cli status                                                  # library, engine, current selection
hippo-cli search "raft leader election" --top-k 6 --compact       # passages and figures as compact JSON
hippo-cli search "normal values" --content tables --kind slides   # only tables in slides
hippo-cli figures "frank starling curve"                          # only figures
hippo-cli read "Raft Consensus" --pages 2-3                       # text of a page range
hippo-cli expand <chunk_id> --before 2 --after 2                  # more text around a passage
```

For agents and editors that speak MCP:

```json
{
  "mcpServers": {
    "hippo": {
      "command": "/Applications/Hippo.app/Contents/MacOS/hippo-cli",
      "args": ["mcp"]
    }
  }
}
```

The server offers tools to list the library, search text and figures, read pages, expand passages and get the outline of a document. They cannot change your documents. The page **Agents** shows ready-made commands for your library and a log of every request. The tool speaks the language of the app; `--lang en` or `--lang de` changes it for one call.

## Privacy

| What | Where it goes |
|---|---|
| Your files | Stay in their folders. Hippo links them and never changes them |
| Index, notes, progress, cards, transcripts | `~/Library/Application Support/Hippo/` on your Mac |
| Your questions and the passages found | Only to the language model you set up |
| API keys of language models | Encrypted in the settings file with a key in the Secure Enclave of your Mac, sent only to the server they belong to |
| Search, speech and voice models | Downloaded from Hugging Face when you choose them, then used offline |
| Apple Private Cloud Compute | Off. Used only if you turn it on |
| Telemetry | None |

## Build from source

You need Xcode 27 or newer, `cmake` and `python3`.

```bash
git clone https://github.com/pyMoLt/Hippo.git
cd Hippo
./Scripts/build-app.sh   # builds llama.cpp and the app into build/Hippo.app
swift test               # runs the unit tests
```

`./Scripts/package-release.sh` builds the DMG and the ZIP.

| Folder | Contents |
|---|---|
| `Sources/HippoCore/` | Database, search, answers, study material, study plans, export, settings |
| `Sources/HippoEmbedders/` | Search and re-sorting models on llama.cpp (Metal), Core ML and MLX |
| `Sources/HippoVision/` | Pages, scans, figures, Office files |
| `Sources/HippoAudio/` | Transcription, voices, reading aloud |
| `Sources/HippoIPC/` | Connection between the app, the command-line tool and MCP |
| `Sources/HippoApp/`, `Sources/FlowUI/` | The app and its design components |
| `Sources/hippo-cli/` | Command-line tool and MCP server |
| `Vendor/`, `Helpers/` | Code of other projects that is built in |
| `Tests/HippoTests/` | Unit tests |

What changed in each version is in the [CHANGELOG](CHANGELOG.md).

## Credits and license

Hippo is released under the [MIT License](LICENSE). It is built on [llama.cpp](https://github.com/ggml-org/llama.cpp), [MLX Swift](https://github.com/ml-explore/mlx-swift), [FluidAudio](https://github.com/FluidInference/FluidAudio) and [swift-transformers](https://github.com/huggingface/swift-transformers). [THIRD_PARTY.md](THIRD_PARTY.md) lists all components and their licences. Models have licences of their own, which the app shows before you download them.
