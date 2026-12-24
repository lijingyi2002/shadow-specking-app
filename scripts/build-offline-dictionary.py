#!/usr/bin/env python3
"""Build the app's small, read-only offline English dictionary.

Sources and licenses:
  * ECDICT (MIT): https://github.com/skywind3000/ECDICT
  * Open English WordNet 2026 base 3.1.0 (CC BY 4.0):
    https://github.com/globalwordnet/english-wordnet
  * Tatoeba bilingual examples distributed by ManyThings (CC BY 2.0 FR):
    https://www.manythings.org/anki/

The full source datasets stay outside the repository. Only the filtered SQLite
dictionary written to --output is intended to be bundled with the app.
"""

from __future__ import annotations

import argparse
import csv
import os
import re
import shutil
import sqlite3
import sys
import tempfile
import unicodedata
import zipfile
from dataclasses import dataclass, replace
from pathlib import Path
from typing import Iterable, Optional


FREQUENCY_LIMIT = 30_000
MAX_EXAMPLES_PER_WORD = 3

WORD_RE = re.compile(r"[A-Za-z]+(?:['’\-][A-Za-z]+)*")
TERMINAL_RE = re.compile(r"[.!?][\"')\]]?$")

# ECDICT exchange codes. "0" and "1" describe the relationship to a lemma;
# the remaining codes describe inflected forms.
FORM_KINDS = {
    "p": "past tense",
    "d": "past participle",
    "i": "present participle",
    "3": "third-person singular",
    "r": "comparative",
    "t": "superlative",
    "s": "plural",
    "f": "feminine",
}

# A conservative child-facing filter for the optional example sources. Tatoeba
# is already filtered by ManyThings, while WordNet samples are not.
UNSAFE_WORDS = {
    "anal", "anus", "arse", "arsehole", "asshole", "bastard", "bitch",
    "blowjob", "boob", "boobs", "breast", "breasts", "butt", "clitoris",
    "cock", "condom", "cum", "cunt", "damn", "dick", "dildo", "erection",
    "fag", "faggot", "fuck", "fucked", "fucker", "fucking", "genital",
    "genitals", "heroin", "hitler", "homosexual", "horny", "kill", "killed",
    "killing", "kills", "marijuana", "meth", "murder", "murdered", "murderer",
    "naked", "nazi", "nigger", "nude", "nudes", "orgasm", "penis", "piss",
    "porn", "porno", "prostitute", "pussy", "rape", "raped", "rapist", "sex",
    "sexual", "shit", "shooting", "slut", "suicide", "testicle", "testicles",
    "tit", "tits", "vagina", "weapon", "weapons", "whore",
}


@dataclass(frozen=True)
class WordEntry:
    key: str
    display_word: str
    phonetic: str
    translation: str
    definition: str
    part_of_speech: str
    collins: int
    oxford: int
    tags: str
    bnc: int
    frq: int
    exchange: str
    priority: int
    lemma: str = ""


@dataclass(frozen=True)
class Sample:
    sentence: str
    translation: str = ""
    source: str = ""
    attribution: str = ""


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--ecdict", default=".tmp/ecdict.csv", type=Path)
    parser.add_argument("--oewn", default=".tmp/oewn-base.sqlite.zip", type=Path)
    parser.add_argument("--tatoeba", default=".tmp/cmn-eng.zip", type=Path)
    parser.add_argument(
        "--output",
        default="ios/ShadowReading/Resources/offline_dictionary.sqlite",
        type=Path,
    )
    return parser.parse_args()


def normalize_key(value: str) -> str:
    value = unicodedata.normalize("NFKC", value)
    value = value.replace("’", "'").replace("‘", "'")
    return " ".join(value.strip().lower().split())


def parse_int(value: str) -> int:
    try:
        return max(0, int((value or "0").strip()))
    except ValueError:
        return 0


def decode_ecd_line(value: str) -> str:
    return (value or "").replace("\\r\\n", "\n").replace("\\n", "\n").strip()


def definition_signature(value: str) -> str:
    """Compare definitions without ECDICT's inconsistent POS prefixes."""
    lines: list[str] = []
    for raw_line in decode_ecd_line(value).splitlines():
        line = " ".join(raw_line.strip().split())
        line = re.sub(r"^[A-Za-z]{1,5}\.?\s+", "", line, count=1)
        if line:
            lines.append(line.lower())
    return "\n".join(lines)


def is_pure_inflection(entry: WordEntry, base: WordEntry) -> bool:
    """Only redirect entries that do not carry an independent dictionary sense."""
    markers = (
        "pl.",
        "的复数",
        "的过去式",
        "的过去分词",
        "的现在分词",
        "的比较级",
        "的最高级",
        "的第三人称单数",
    )
    translation = entry.translation.lower()
    if not any(marker in translation for marker in markers):
        return False
    own_signature = definition_signature(entry.definition)
    base_signature = definition_signature(base.definition)
    return bool(own_signature and base_signature and own_signature == base_signature)


def parse_exchange(value: str) -> list[tuple[str, str]]:
    result: list[tuple[str, str]] = []
    for item in (value or "").split("/"):
        if ":" not in item:
            continue
        code, raw = item.split(":", 1)
        code = code.strip()
        raw = normalize_key(raw)
        if code and raw:
            result.append((code, raw))
    return result


def form_kind_for_entry(entry: WordEntry, lemma: str) -> str:
    items = parse_exchange(entry.exchange)
    kind = next((value for code, value in items if code == "1"), "")
    if kind in FORM_KINDS:
        return kind
    # ECDICT sometimes uses a descriptive multi-character value in code 1.
    if kind in {"past", "past tense"}:
        return "p"
    if kind in {"plural", "pl"}:
        return "s"
    if lemma != entry.key:
        return "form"
    return ""


def quality_key(entry: WordEntry) -> tuple[int, int, int, str]:
    """Smaller is better when two lemmas claim the same inflected form."""
    rank = min(
        [value for value in (entry.bnc, entry.frq) if value > 0] or [999_999]
    )
    return (0 if entry.oxford else 1, -entry.collins, rank, entry.key)


def should_select(row: dict[str, str]) -> bool:
    bnc = parse_int(row.get("bnc", ""))
    frq = parse_int(row.get("frq", ""))
    return bool(
        (0 < frq <= FREQUENCY_LIMIT)
        or (0 < bnc <= FREQUENCY_LIMIT)
        or parse_int(row.get("oxford", "")) > 0
        or parse_int(row.get("collins", "")) > 0
        or (row.get("tag") or "").strip()
    )


def make_entry(row: dict[str, str]) -> WordEntry:
    display = unicodedata.normalize("NFKC", (row.get("word") or "").strip())
    key = normalize_key(display)
    bnc = parse_int(row.get("bnc", ""))
    frq = parse_int(row.get("frq", ""))
    rank = min([value for value in (bnc, frq) if value > 0] or [999_999])
    return WordEntry(
        key=key,
        display_word=display,
        phonetic=(row.get("phonetic") or "").strip(),
        translation=decode_ecd_line(row.get("translation") or ""),
        definition=decode_ecd_line(row.get("definition") or ""),
        part_of_speech=(row.get("pos") or "").strip(),
        collins=parse_int(row.get("collins", "")),
        oxford=parse_int(row.get("oxford", "")),
        tags=" ".join((row.get("tag") or "").split()),
        bnc=bnc,
        frq=frq,
        exchange=(row.get("exchange") or "").strip(),
        priority=rank,
        lemma=key,
    )


def load_words(ecdict_path: Path) -> dict[str, WordEntry]:
    if not ecdict_path.is_file():
        raise FileNotFoundError(f"ECDICT CSV not found: {ecdict_path}")

    selected: dict[str, WordEntry] = {}
    referenced_lemmas: set[str] = set()

    def add(entry: WordEntry) -> None:
        previous = selected.get(entry.key)
        if previous is None or quality_key(entry) < quality_key(previous):
            selected[entry.key] = entry

    with ecdict_path.open("r", encoding="utf-8", newline="") as handle:
        for row in csv.DictReader(handle):
            if not should_select(row):
                continue
            entry = make_entry(row)
            if not entry.key:
                continue
            add(entry)
            for code, value in parse_exchange(entry.exchange):
                if code == "0":
                    referenced_lemmas.add(value)

    missing_lemmas = referenced_lemmas.difference(selected)
    if missing_lemmas:
        with ecdict_path.open("r", encoding="utf-8", newline="") as handle:
            for row in csv.DictReader(handle):
                key = normalize_key(row.get("word") or "")
                if key in missing_lemmas and key not in selected:
                    add(make_entry(row))

    resolved: dict[str, WordEntry] = {}
    available = set(selected)
    for key, entry in selected.items():
        lemma = next(
            (
                value
                for code, value in parse_exchange(entry.exchange)
                if code == "0"
                and value in available
                and value != key
                and is_pure_inflection(entry, selected[value])
            ),
            key,
        )
        resolved[key] = replace(entry, lemma=lemma)
    return resolved


def extract_zip_member(zip_path: Path, suffix: str, scratch: Path) -> Path:
    with zipfile.ZipFile(zip_path) as archive:
        names = [name for name in archive.namelist() if name.lower().endswith(suffix)]
        if not names:
            raise RuntimeError(f"No *{suffix} file inside {zip_path}")
        # Prefer the root-most matching file, e.g. cmn.txt over nested notes.
        member = sorted(names, key=lambda name: (name.count("/"), len(name)))[0]
        destination = scratch / Path(member).name
        with archive.open(member) as source, destination.open("wb") as target:
            shutil.copyfileobj(source, target)
        return destination


def resolve_tatoeba_path(path: Path, scratch: Path) -> Optional[Path]:
    if not path.exists():
        print(f"warning: Tatoeba source not found, skipping: {path}", file=sys.stderr)
        return None
    if path.suffix.lower() == ".zip":
        return extract_zip_member(path, ".txt", scratch)
    return path


def resolve_oewn_path(path: Path, scratch: Path) -> Optional[Path]:
    if not path.exists():
        print(f"warning: Open English WordNet source not found, skipping: {path}", file=sys.stderr)
        return None
    if path.suffix.lower() == ".zip":
        return extract_zip_member(path, ".sqlite", scratch)
    return path


def sentence_tokens(sentence: str) -> list[str]:
    return [normalize_key(match.group(0)) for match in WORD_RE.finditer(sentence)]


def is_safe(sentence: str) -> bool:
    return not any(token in UNSAFE_WORDS for token in sentence_tokens(sentence))


def clean_sample_text(value: str) -> str:
    value = (value or "").replace("_", " ")
    return " ".join(unicodedata.normalize("NFKC", value).split())


def build_form_maps(
    words: dict[str, WordEntry],
) -> tuple[dict[str, tuple[int, str, str]], dict[str, int]]:
    """Return form -> (word_id, target_key, kind), and key -> word_id."""
    key_to_id = {key: index for index, key in enumerate(sorted(words), start=1)}
    form_targets: dict[str, tuple[tuple[int, int, int, str], int, str, str]] = {}

    def claim(form: str, word_id: int, target_key: str, kind: str, owner: WordEntry) -> None:
        form = normalize_key(form)
        if not form or form == owner.key:
            return
        # A selected headword with its own sense stays authoritative. ECDICT
        # sometimes marks homographs such as number/building/ground as forms
        # of an unrelated base word; those must not become reverse mappings.
        selected_headword = words.get(form)
        if selected_headword is not None and selected_headword.lemma == selected_headword.key:
            return
        candidate = (quality_key(owner), word_id, target_key, kind)
        current = form_targets.get(form)
        if current is None or (candidate[0], candidate[2]) < (current[0], current[2]):
            form_targets[form] = candidate

    for key in sorted(words):
        entry = words[key]
        word_id = key_to_id[key]
        for code, value in parse_exchange(entry.exchange):
            if code == "0":
                if value in words and value != key:
                    claim(key, word_id=key_to_id[value], target_key=value, kind=form_kind_for_entry(entry, value), owner=entry)
            elif code == "1":
                continue
            elif code in FORM_KINDS:
                claim(value, word_id=word_id, target_key=key, kind=code, owner=entry)

    forms = {
        form: (word_id, target_key, kind)
        for form, (_, word_id, target_key, kind) in form_targets.items()
    }
    return forms, key_to_id


def resolve_token(
    token: str,
    words: dict[str, WordEntry],
    forms: dict[str, tuple[int, str, str]],
) -> Optional[str]:
    key = normalize_key(token)
    if key.endswith("'s") and key[:-2] in words:
        key = key[:-2]
    entry = words.get(key)
    if entry is not None:
        return entry.key
    mapped = forms.get(key)
    if mapped is not None:
        _, target_key, _ = mapped
        target = words.get(target_key)
        if target is not None:
            return target.lemma if target.lemma in words else target.key
    return None


def tatoeba_rank(sample: Sample) -> tuple[int, int, int, str]:
    count = len(sentence_tokens(sample.sentence))
    ideal = 3 <= count <= 15
    terminal = bool(TERMINAL_RE.search(sample.sentence))
    return (0 if ideal else 1, 0 if terminal else 1, abs(count - 7), sample.sentence.lower())


def oewn_rank(sample: Sample) -> tuple[int, int, int, int, str]:
    count = len(sentence_tokens(sample.sentence))
    terminal = bool(TERMINAL_RE.search(sample.sentence))
    ideal = 4 <= count <= 15
    return (
        0 if terminal else 1,
        0 if ideal else 1,
        abs(count - 8),
        len(sample.sentence),
        sample.sentence.lower(),
    )


def load_tatoeba_examples(
    path: Path,
    words: dict[str, WordEntry],
    forms: dict[str, tuple[int, str, str]],
) -> dict[str, list[Sample]]:
    candidates: dict[str, list[Sample]] = {}
    if path is None:
        return candidates

    with path.open("r", encoding="utf-8") as handle:
        for raw_line in handle:
            parts = raw_line.rstrip("\n").split("\t", 2)
            if len(parts) < 3:
                continue
            english = clean_sample_text(parts[0])
            chinese = clean_sample_text(parts[1])
            attribution = parts[2].strip()
            if not english or not chinese or not attribution:
                continue
            count = len(sentence_tokens(english))
            if count < 2 or count > 20 or len(english) > 170 or not is_safe(english):
                continue
            sample = Sample(
                sentence=english,
                translation=chinese,
                source="Tatoeba",
                attribution=attribution,
            )
            seen_targets: set[str] = set()
            for token in sentence_tokens(english):
                target = resolve_token(token, words, forms)
                if target is None or target in seen_targets:
                    continue
                seen_targets.add(target)
                bucket = candidates.setdefault(target, [])
                if len(bucket) < 12:
                    bucket.append(sample)

    chosen: dict[str, list[Sample]] = {}
    for target, bucket in candidates.items():
        unique: dict[str, Sample] = {}
        for sample in bucket:
            unique.setdefault(sample.sentence.lower(), sample)
        chosen[target] = sorted(unique.values(), key=tatoeba_rank)[:2]
    return chosen


def load_oewn_examples(
    path: Optional[Path],
    words: dict[str, WordEntry],
    forms: dict[str, tuple[int, str, str]],
) -> dict[str, list[Sample]]:
    candidates: dict[str, list[Sample]] = {}
    if path is None:
        return candidates

    connection = sqlite3.connect(f"file:{path}?mode=ro", uri=True)
    connection.execute("PRAGMA query_only=ON")
    try:
        query = """
            SELECT DISTINCT w.word, s.sample
            FROM samples AS s
            JOIN senses AS se ON se.synsetid = s.synsetid
            JOIN words AS w ON w.wordid = se.wordid
            UNION
            SELECT DISTINCT w.word, s.sample
            FROM samples AS s
            JOIN words AS w ON w.wordid = s.wordid
            WHERE s.wordid IS NOT NULL
        """
        for raw_word, raw_sample in connection.execute(query):
            key = normalize_key(raw_word or "")
            entry = words.get(key)
            if entry is None:
                continue
            sample = clean_sample_text(raw_sample or "")
            tokens = sentence_tokens(sample)
            count = len(tokens)
            if count < 2 or count > 20 or len(sample) < 10 or len(sample) > 180:
                continue
            if not is_safe(sample):
                continue
            target = key
            # WordNet samples belong to a synset, so many do not actually use
            # the word whose sense we are publishing. Keep only samples that
            # contain the target lemma or one of its known inflected forms.
            if not any(
                resolve_token(token, words, forms) == target for token in tokens
            ):
                continue
            bucket = candidates.setdefault(target, [])
            if len(bucket) < 12:
                bucket.append(Sample(sentence=sample, source="Open English WordNet"))
    finally:
        connection.close()

    chosen: dict[str, list[Sample]] = {}
    for target, bucket in candidates.items():
        unique: dict[str, Sample] = {}
        for sample in bucket:
            unique.setdefault(sample.sentence.lower(), sample)
        chosen[target] = sorted(unique.values(), key=oewn_rank)[:8]
    return chosen


def choose_examples(
    words: dict[str, WordEntry],
    tatoeba: dict[str, list[Sample]],
    oewn: dict[str, list[Sample]],
) -> dict[str, list[Sample]]:
    chosen: dict[str, list[Sample]] = {}
    for key in words:
        selected: list[Sample] = []
        seen: set[str] = set()

        def add(sample: Sample) -> None:
            marker = sample.sentence.lower()
            if marker in seen or len(selected) >= MAX_EXAMPLES_PER_WORD:
                return
            seen.add(marker)
            selected.append(sample)

        for sample in tatoeba.get(key, [])[:2]:
            add(sample)

        wordnet = sorted(oewn.get(key, []), key=oewn_rank)
        for sample in wordnet:
            if TERMINAL_RE.search(sample.sentence):
                add(sample)
            if len(selected) >= MAX_EXAMPLES_PER_WORD:
                break

        # Fragments are useful phrases for words that have no complete sample,
        # but complete bilingual sentences always win.
        if len(selected) < 2:
            for sample in wordnet:
                if not TERMINAL_RE.search(sample.sentence):
                    add(sample)
                if len(selected) >= 2:
                    break

        if selected:
            chosen[key] = selected
    return chosen


def write_database(
    output: Path,
    words: dict[str, WordEntry],
    forms: dict[str, tuple[int, str, str]],
    examples: dict[str, list[Sample]],
) -> None:
    output.parent.mkdir(parents=True, exist_ok=True)
    temp_path = output.with_name(output.name + ".tmp")
    for sidecar in (temp_path, Path(str(temp_path) + "-wal"), Path(str(temp_path) + "-shm"), Path(str(temp_path) + "-journal")):
        sidecar.unlink(missing_ok=True)

    connection = sqlite3.connect(temp_path)
    try:
        connection.executescript(
            """
            PRAGMA page_size = 4096;
            PRAGMA journal_mode = OFF;
            PRAGMA synchronous = OFF;
            PRAGMA temp_store = MEMORY;
            PRAGMA locking_mode = EXCLUSIVE;

            CREATE TABLE metadata(
              key TEXT PRIMARY KEY,
              value TEXT NOT NULL
            );
            CREATE TABLE words(
              id INTEGER PRIMARY KEY,
              word TEXT NOT NULL UNIQUE COLLATE NOCASE,
              display_word TEXT NOT NULL,
              lemma TEXT NOT NULL COLLATE NOCASE,
              phonetic TEXT NOT NULL DEFAULT '',
              translation TEXT NOT NULL DEFAULT '',
              definition TEXT NOT NULL DEFAULT '',
              part_of_speech TEXT NOT NULL DEFAULT '',
              collins INTEGER NOT NULL DEFAULT 0,
              oxford INTEGER NOT NULL DEFAULT 0,
              tags TEXT NOT NULL DEFAULT '',
              bnc INTEGER NOT NULL DEFAULT 0,
              frq INTEGER NOT NULL DEFAULT 0,
              exchange TEXT NOT NULL DEFAULT '',
              priority INTEGER NOT NULL DEFAULT 0
            );
            CREATE TABLE forms(
              form TEXT NOT NULL COLLATE NOCASE,
              word_id INTEGER NOT NULL,
              kind TEXT NOT NULL DEFAULT '',
              PRIMARY KEY(form)
            ) WITHOUT ROWID;
            CREATE TABLE examples(
              word_id INTEGER NOT NULL,
              ordinal INTEGER NOT NULL,
              sentence TEXT NOT NULL,
              translation TEXT NOT NULL DEFAULT '',
              source TEXT NOT NULL,
              attribution TEXT NOT NULL DEFAULT '',
              PRIMARY KEY(word_id, ordinal)
            ) WITHOUT ROWID;
            CREATE INDEX idx_words_priority ON words(priority, word);
            """
        )

        sorted_keys = sorted(words)
        key_to_id = {key: index for index, key in enumerate(sorted_keys, start=1)}
        connection.executemany(
            """
            INSERT INTO words(
              id, word, display_word, lemma, phonetic, translation, definition,
              part_of_speech, collins, oxford, tags, bnc, frq, exchange, priority
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """,
            [
                (
                    key_to_id[key],
                    entry.key,
                    entry.display_word,
                    entry.lemma,
                    entry.phonetic,
                    entry.translation,
                    entry.definition,
                    entry.part_of_speech,
                    entry.collins,
                    entry.oxford,
                    entry.tags,
                    entry.bnc,
                    entry.frq,
                    entry.exchange,
                    entry.priority,
                )
                for key in sorted_keys
                for entry in (words[key],)
            ],
        )

        connection.executemany(
            "INSERT INTO forms(form, word_id, kind) VALUES (?, ?, ?)",
            sorted(
                (form, word_id, kind)
                for form, (word_id, _, kind) in forms.items()
            ),
        )

        example_rows: list[tuple[int, int, str, str, str, str]] = []
        for key in sorted_keys:
            for ordinal, sample in enumerate(examples.get(key, []), start=1):
                example_rows.append(
                    (
                        key_to_id[key],
                        ordinal,
                        sample.sentence,
                        sample.translation,
                        sample.source,
                        sample.attribution,
                    )
                )
        connection.executemany(
            """
            INSERT INTO examples(word_id, ordinal, sentence, translation, source, attribution)
            VALUES (?, ?, ?, ?, ?, ?)
            """,
            example_rows,
        )

        metadata = {
            "schema_version": "1",
            "ecdict_source": "skywind3000/ECDICT",
            "ecdict_license": "MIT",
            "oewn_source": "Open English WordNet 2026 base 3.1.0",
            "oewn_license": "CC BY 4.0",
            "tatoeba_source": "Tatoeba via ManyThings cmn-eng 2026-02-13",
            "tatoeba_license": "CC BY 2.0 France",
            "word_count": str(len(words)),
            "example_count": str(len(example_rows)),
            "frequency_limit": str(FREQUENCY_LIMIT),
        }
        connection.executemany(
            "INSERT INTO metadata(key, value) VALUES (?, ?)",
            sorted(metadata.items()),
        )
        connection.execute(f"PRAGMA user_version = 1")
        connection.commit()
        connection.execute("VACUUM")
    finally:
        connection.close()

    os.replace(temp_path, output)
    for sidecar in (Path(str(output) + "-wal"), Path(str(output) + "-shm"), Path(str(output) + "-journal")):
        if sidecar.exists():
            raise RuntimeError(f"Unexpected SQLite sidecar created: {sidecar}")


def print_summary(output: Path) -> None:
    connection = sqlite3.connect(f"file:{output}?mode=ro&immutable=1", uri=True)
    connection.execute("PRAGMA query_only=ON")
    try:
        integrity = connection.execute("PRAGMA integrity_check").fetchone()[0]
        user_version = connection.execute("PRAGMA user_version").fetchone()[0]
        word_count = connection.execute("SELECT count(*) FROM words").fetchone()[0]
        example_count = connection.execute("SELECT count(*) FROM examples").fetchone()[0]
        covered_words = connection.execute("SELECT count(DISTINCT word_id) FROM examples").fetchone()[0]
        sources = connection.execute(
            "SELECT source, count(*) FROM examples GROUP BY source ORDER BY count(*) DESC"
        ).fetchall()
        print(f"output: {output} ({output.stat().st_size:,} bytes)")
        print(f"integrity={integrity} user_version={user_version}")
        print(f"words={word_count:,} examples={example_count:,} words_with_examples={covered_words:,}")
        print("examples by source:")
        for source, count in sources:
            print(f"  {source}: {count:,}")

        checks = []
        for key in ("apple", "love", "run", "go", "happy", "child"):
            row = connection.execute(
                """
                SELECT w.word, w.phonetic, w.translation, w.definition,
                       w.collins, w.oxford, w.tags, w.bnc, w.frq,
                       (SELECT count(*) FROM examples e WHERE e.word_id=w.id)
                FROM words AS w WHERE w.word=?
                """,
                (key,),
            ).fetchone()
            checks.append((key, row))
        for form in ("went", "children", "happier", "gave"):
            row = connection.execute(
                """
                SELECT f.form, w.word, f.kind
                FROM forms AS f JOIN words AS w ON w.id=f.word_id
                WHERE f.form=?
                """,
                (form,),
            ).fetchone()
            checks.append((form + " ->", row))

        for label, row in checks:
            print(f"check {label}: {row}")

        required = {
            "apple": "apple",
            "went": "go",
            "children": "child",
            "happier": "happy",
            "gave": "give",
        }
        for form, expected in required.items():
            if form == "apple":
                actual = connection.execute("SELECT word FROM words WHERE word=?", (form,)).fetchone()
                value = actual[0] if actual else None
            else:
                actual = connection.execute(
                    "SELECT w.word FROM forms f JOIN words w ON w.id=f.word_id WHERE f.form=?",
                    (form,),
                ).fetchone()
                value = actual[0] if actual else None
            if value != expected:
                raise RuntimeError(f"verification failed for {form}: expected {expected}, got {value}")
        if word_count < 35_000 or example_count < 20_000 or integrity != "ok":
            raise RuntimeError("dictionary counts/integrity outside expected range")
    finally:
        connection.close()


def main() -> int:
    args = parse_args()
    print(f"reading ECDICT: {args.ecdict}")
    words = load_words(args.ecdict)
    print(f"selected entries: {len(words):,}")

    forms, _ = build_form_maps(words)
    with tempfile.TemporaryDirectory(prefix="shadow-dictionary-") as scratch_name:
        scratch = Path(scratch_name)
        tatoeba_path = resolve_tatoeba_path(args.tatoeba, scratch)
        oewn_path = resolve_oewn_path(args.oewn, scratch)
        tatoeba = load_tatoeba_examples(tatoeba_path, words, forms) if tatoeba_path else {}
        wordnet = load_oewn_examples(oewn_path, words, forms)
        examples = choose_examples(words, tatoeba, wordnet)
        print(
            f"examples selected: tatoeba_words={len(tatoeba):,} oewn_words={len(wordnet):,} "
            f"combined_words={len(examples):,}"
        )
        write_database(args.output, words, forms, examples)
    print_summary(args.output)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
