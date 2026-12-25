#!/usr/bin/env python3
"""Lists German interface strings that have no English translation.

German strings are the keys (see translations_en.py). This scans the string literals of the interface code, keeps those
that read like German or stand in a place that is shown to the user, and reports the ones missing in the table.
Exit status 1 when something is missing.
"""
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "Scripts"))
from translations_en import EN  # noqa: E402

FOLDERS = ["Sources/HippoApp", "Sources/FlowUI", "Sources/HippoCore", "Sources/HippoAudio"]
SKIP_FILES = {"DebugAutomation.swift", "DebugChatBenchmark.swift", "HippoIllustration.swift"}
# Prompts, search rules and file contents are not interface text.
SKIP_CORE = {
    "HippoLLMService.swift", "StudyStudioService.swift", "StudySynthesisPipeline.swift", "StudyFAQAndTimeline.swift", "LanguageRules.swift",
    "ContextualEnricher.swift", "GraphRAGStore.swift", "TreeRAGStore.swift", "HippoDatabase.swift", "ExamQuestionImportService.swift",
    "StudyDocumentExporter.swift", "HippoTextSanitizer.swift", "MathNotation.swift", "ChunkDisplayCleaner.swift", "AnswerTemplates.swift",
    "StudyArtifactPayloads.swift", "SpeechTextNormalizer.swift", "ReaderContextBuilder.swift", "ReaderAnswerExtras.swift", "StudyPlanService.swift", "CorpusInventoryBuilder.swift",
    "StudyBundleExporter.swift", "TableCSVExporter.swift", "SearchFusion.swift", "RerankerPrompts.swift", "CrossReferenceRadar.swift",
}
SKIP_VENDORED = ("CoreAI", "WhisperMLX")

LITERAL = re.compile(r'(?<!#)"((?:[^"\\\n]|\\\([^()]*(?:\([^()]*(?:\([^()]*\)[^()]*)*\)[^()]*)*\)|\\.)*)"')
GERMAN = re.compile(
    r"[äöüÄÖÜß„“…]|\b(der|die|das|den|dem|des|ein|eine|einen|einer|und|oder|mit|aus|für|nicht|kein|keine|wird|werden|ist|sind|im|zum|zur|"
    r"auf|von|nach|beim|Seite|Seiten|Karte|Karten|Frage|Fragen|Antwort|Quelle|Quellen|Dokument|Dokumente|Suche|Lernen|Lesen|Datei|Ordner|"
    r"Modell|Modelle|Alle|Neu|Fehler|Notiz|Thema|Bereich|Sammlung|Sprache|Stimme|Speichern|Abbrechen|Aktiv|Heute|Tage|Start|Weiter)\b")
CONTEXT = re.compile(
    r'(Text\(flow: |Text\(|Label\(|Button\(|Toggle\(|TextField\(|Menu\(|Section\(|Picker\(|Stepper\(|\.help\(|showToast\(|FlowRow\(|FlowGroup\(|'
    r'FlowNote\(|FlowLabel\(|FlowEmptyState\(|FlowOption\([^"]*|FlowChoice\([^"]*|FlowAdvancedSection\(|\.flowRow\(|Badge\(text: |InfoPill\(text: |'
    r'accessibilityLabel\(|accessibilityHint\(|navigationTitle\(|confirmationDialog\(|(?:title|caption|subtitle|footer|message|help|label|prompt): )$')
# Messages that leave the core through an error, a status or a result: they have to be translated where they are written.
MESSAGE = re.compile(r'(progress\?\(|onProgress\?\(|NSLocalizedDescriptionKey: |errorMessage: |errorBanner = |studyError = |\((?:true|false), |\bmessage: |wait\()$')
MESSAGE_FOLDERS = ["Sources/HippoCore", "Sources/HippoIPC", "Sources/HippoApp", "Sources/HippoAudio"]
# Steps of the import queue compare the German wording; ImportQueue.shown translates them. The Apple messages are translated where they are shown.
INTERNAL_MESSAGES = {"PowerManager.swift", "AudioTranscriptionService.swift", "AppleLanguageModels.swift"}
PLACEHOLDER = re.compile(r"%(?:\d+\$)?(?:@|lld|ld|d|0\d+d|\.\d+f|lf|f|02d)")


# The same in every language: names, identifiers, symbols.
NEUTRAL = {"Seite ", "MCP Agent CLI", "Cursor · Windsurf · MCP Desktop", "JSON", "Hippo", "Hippo.FolderWatcher", "MLX", "optional", "Apache-2.0", "Top-P", "Top-K",
           "chat_template_kwargs", "Apple Intelligence", "query: {q}", "passage: {full}"}
IDENTIFIER = re.compile(r"^(?:[a-z0-9]+(?:[.\-_/][A-Za-z0-9_]+)+|https?://\S+|minus|plus|highlighter|network|sparkles)$")
# Instructions for the language model.
PROMPT = re.compile(r"^(Antworte |Bestätige, dass )")


def normalise(text):
    out, i = [], 0
    while i < len(text):
        if text.startswith("\\(", i):
            depth, i = 1, i + 2
            while i < len(text) and depth:
                depth += {"(": 1, ")": -1}.get(text[i], 0)
                i += 1
            out.append("¤")
        elif text[i] == "\\" and i + 1 < len(text):
            out.append({"n": "\n", '"': '"', "t": "\t", "\\": "\\"}.get(text[i + 1], ""))
            i += 2
        else:
            out.append(text[i])
            i += 1
    return PLACEHOLDER.sub("¤", "".join(out)).replace("%%", "%")


def main():
    known = {normalise(k.replace("\\", "\\\\")) for k in EN} | {normalise(k) for k in EN}
    same = {normalise(v) for v in EN.values()}
    missing = {}
    for folder in FOLDERS:
        for path in sorted((ROOT / folder).rglob("*.swift")):
            if path.name in SKIP_FILES or any(s in str(path) for s in SKIP_VENDORED):
                continue
            # In files full of prompts only what is explicitly localised is shown to the user.
            only_localized = path.name in SKIP_CORE
            in_block = False
            for number, line in enumerate(path.read_text(encoding="utf-8").split("\n"), 1):
                stripped = line.strip()
                if stripped.count('"""') == 1:
                    in_block = not in_block
                if in_block or stripped.startswith(("//", "*")) or '"""' in stripped or "NSRegularExpression" in line or "#\"" in line:
                    continue
                for match in LITERAL.finditer(line):
                    raw = match.group(1)
                    comment = line.find("// ")
                    if 0 <= comment < match.start():
                        continue
                    text = normalise(raw)
                    if text in known:
                        continue
                    if only_localized:
                        if line[match.end():].startswith((".localizedText", ").localizedText")) and re.search(r"[A-Za-zÄÖÜäöüß]{3}", text):
                            missing.setdefault(text, f"{path.relative_to(ROOT)}:{number}")
                        continue
                    # Page labels are short, but still language ("S. 12" / "p. 12"): HippoFormat.page.
                    if re.search(r"\bS\. ¤", text) and "HippoApp" in str(path) and "ExportFormatter" not in path.name:
                        missing.setdefault(text, f"{path.relative_to(ROOT)}:{number}")
                    if len(re.sub(r"[^A-Za-zÄÖÜäöüß]", "", text.replace("¤", ""))) < 3:
                        continue
                    if text in NEUTRAL or IDENTIFIER.match(text) or PROMPT.match(text):
                        continue
                    before = line[: match.start()]
                    localized = line[match.end():].startswith(".flowLocalized")
                    shown = bool(CONTEXT.search(before)) or localized
                    if (shown and text not in same) or (GERMAN.search(text) and (shown or "HippoCore" not in str(path) or "return" in before)):
                        missing.setdefault(text, f"{path.relative_to(ROOT)}:{number}")
    for folder in MESSAGE_FOLDERS:
        for path in sorted((ROOT / folder).rglob("*.swift")):
            if path.name in SKIP_FILES | INTERNAL_MESSAGES or any(v in str(path) for v in SKIP_VENDORED):
                continue
            for number, line in enumerate(path.read_text(encoding="utf-8").split("\n"), 1):
                if line.strip().startswith("//") or (path.name == "HippoServiceAndDaemon.swift" and "progress?(" in line):
                    continue
                for match in LITERAL.finditer(line):
                    # This error translates its first text itself, so that text has to be in the table.
                    if line[: match.start()].endswith("HippoNotFound(") and normalise(match.group(1)) not in known:
                        missing.setdefault(normalise(match.group(1)), f"{path.relative_to(ROOT)}:{number}")
                    if MESSAGE.search(line[: match.start()]) and GERMAN.search(normalise(match.group(1))) and not line[match.end():].startswith((".localizedText", ".flowLocalized")):
                        missing.setdefault("nicht übersetzbar: " + normalise(match.group(1)), f"{path.relative_to(ROOT)}:{number}")
    for text, place in sorted(missing.items(), key=lambda item: item[1]):
        print(f"{place}\t{text!r}")
    print(f"{len(missing)} strings without translation, {len(EN)} translated")
    return 1 if missing else 0


if __name__ == "__main__":
    sys.exit(main())
