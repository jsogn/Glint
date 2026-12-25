#!/usr/bin/env python3
"""Build the optional CEDICT Spanish plugin or register its verified release."""

import argparse
from contextlib import closing
import hashlib
import json
from pathlib import Path
import re
import sqlite3
import tempfile
from urllib.request import urlopen
from zipfile import ZIP_DEFLATED, ZipFile, ZipInfo

ROOT = Path(__file__).resolve().parents[2]
ASSETS = Path(__file__).with_name("cedict-es")
CATALOG = ROOT / "Resources/catalog.json"
MANIFEST = json.loads((ASSETS / "manifest.json").read_text(encoding="utf-8"))
SOURCE_URL = (
    "https://raw.githubusercontent.com/jmjm93/cedict-translations/"
    f"{MANIFEST['revision']}/languages/es/cedict_es.u8"
)
ARCHIVE = f"{MANIFEST['id']}-{MANIFEST['version']}.zip"
ENTRY = re.compile(r"(\S+)\s+(\S+)\s+\[[^\]]+\]\s+/(.+)/")
ANNOTATION = re.compile(r"\(([^()]*)\)")
# Only strip a repeated Chinese name after a Latin proper name, never a bare reference.
NAME_REFERENCE = re.compile(r"(\b[A-ZÁÉÍÓÚÑÜ][\w-]*) +[\u3400-\u9fff]+(?:\|[\u3400-\u9fff]+)?\[[^\]]+\]")
LABELS = (
    "cl:", "clasificador para ", "clasificador para:", "pron. ", "véase también", "abrev. de ",
)
REFERENCE = (
    "pronunciación ", "pronunciado ", "también pron", "también pr.",
    "véase ", "ver [", "variante de ", "variante antigua de ", "var. de ", "abreviatura de ",
)


def keep_meaning(match):
    token, text = match[1].strip(), match.string
    lower = token.casefold()
    tail = text[match.end():]
    if lower == "no" and re.match(r"\s*(nunca|jamás)\b", tail, re.I):
        return " "  # The following word already carries the negation.
    if lower in {"no", "ni", "nunca", "nadie", "nada", "ningún", "sin", "mal"}:
        return token
    # Swift strips ASCII notes. Keep attached formula groups and word endings visible.
    attached = match.start() > 0 and text[match.start() - 1].isalnum()
    if token.isalnum() and (attached or tail[:1].isalnum()):
        if re.fullmatch("[ivx]{2,}", token):
            token = token.upper()
        return f"（{token}）"
    return " "


def clean_part(part):
    value = " ".join(part.split()).strip(" ,:").replace(" ,", ",")
    lower = value.casefold()
    if lower.startswith(LABELS) or ("[" in value and lower.startswith(REFERENCE)):
        return ""
    if lower.startswith("apellido ") and value[len("apellido ")].isupper():
        return ""
    value = NAME_REFERENCE.sub(r"\1", value)
    if re.search(r"[\u3400-\u9fff]", value):
        return ""
    return value[5:] if lower.startswith("fig. ") else value


def senses(gloss):
    # Notes may themselves contain separators.
    while ANNOTATION.search(gloss):
        gloss = ANNOTATION.sub(keep_meaning, gloss)
    # Glint expands semicolons after the eight-row SQL limit.
    seen = set()
    groups = []
    literals = []
    for group in gloss.split("/"):
        parts = []
        for part in group.split(";"):
            value = clean_part(part)
            if value.casefold().startswith("lit. "):
                literals.append(value[5:])
            elif value and value not in seen:
                seen.add(value)
                parts.append(value)
        if parts:
            groups.append("; ".join(parts))
    if groups or "fig. " in gloss.casefold():
        return groups
    # A short literal can stand alone, but must never replace a figurative meaning.
    return [v for v in literals if len(v) <= 48 and len(v.split()) <= 8]


def build_database(data, database):
    lines = data.decode("utf-8-sig").splitlines()
    metadata = dict(line[3:].split("=", 1) for line in lines if line.startswith("#! "))
    if metadata.get("language") != "es":
        raise ValueError("Expected a Spanish CEDICT file")
    if metadata.get("license") != "https://creativecommons.org/licenses/by-sa/4.0/":
        raise ValueError("Unexpected source license")

    with closing(sqlite3.connect(database)) as db:
        db.execute("""
            CREATE TABLE entries (
                source TEXT NOT NULL, target TEXT NOT NULL,
                source_lang TEXT NOT NULL, target_lang TEXT NOT NULL,
                frequency INTEGER, source_order INTEGER NOT NULL,
                PRIMARY KEY (source, source_lang, target_lang, target)
            ) WITHOUT ROWID
        """)
        count = order = 0
        for number, line in enumerate(lines, 1):
            if not line or line.startswith("#"):
                continue
            match = ENTRY.fullmatch(line)
            if not match:
                raise ValueError(f"Malformed CEDICT entry at line {number}")
            traditional, simplified, gloss = match.groups()
            count += 1
            terms = (simplified,) if simplified == traditional else (simplified, traditional)
            for sense in senses(gloss):
                for term in terms:
                    db.execute(
                        "INSERT OR IGNORE INTO entries VALUES (?, ?, 'zh-Hans', 'es', NULL, ?)",
                        (term, sense, order),
                    )
                order += 1
        if not order or count != int(metadata["entries"]):
            raise ValueError("Empty or incomplete CEDICT source")
        db.commit()
        db.execute("VACUUM")
        if db.execute("PRAGMA integrity_check").fetchone() != ("ok",):
            raise ValueError("SQLite integrity check failed")
        rows, terms = db.execute("SELECT count(*), count(DISTINCT source) FROM entries").fetchone()
    return {"sourceEntries": count, "rows": rows, "queryTerms": terms}


def as_json(value):
    return json.dumps(value, ensure_ascii=False, indent=2) + "\n"


def catalog_entry(archive):
    digest = hashlib.sha256(archive.read_bytes()).hexdigest()
    return dict(MANIFEST, sha256=digest, sizeBytes=archive.stat().st_size)


def package(data, output):
    if output.resolve() == CATALOG.parent.resolve():
        raise ValueError("Use a separate directory for the local test catalog")
    checksum = hashlib.sha256(data).hexdigest()
    if checksum != MANIFEST["sourceChecksum"]:
        raise ValueError("Source SHA256 mismatch")
    output.mkdir(parents=True, exist_ok=True)
    archive = output / ARCHIVE
    with tempfile.TemporaryDirectory(dir=output) as temporary:
        stage = Path(temporary)
        database = stage / "dictionary.sqlite3"
        counts = build_database(data, database)
        provenance = {
            "sourceURL": SOURCE_URL, "revision": MANIFEST["revision"],
            "sourceSHA256": checksum, "machineTranslated": True,
            "databaseSHA256": hashlib.sha256(database.read_bytes()).hexdigest(), **counts,
        }
        (stage / "manifest.json").write_text(as_json(MANIFEST), encoding="utf-8")
        (stage / "provenance.json").write_text(as_json(provenance), encoding="utf-8")
        with ZipFile(stage / ARCHIVE, "w") as bundle:
            for path in (stage / "manifest.json", ASSETS / "LICENSE.txt", ASSETS / "NOTICE.txt",
                         database, stage / "provenance.json"):
                # Fixed timestamps, permissions and member order for repeatable archives.
                info = ZipInfo(path.name)
                info.external_attr = 0o100644 << 16
                bundle.writestr(info, path.read_bytes(), compress_type=ZIP_DEFLATED)
        (stage / ARCHIVE).replace(archive)

    entry = catalog_entry(archive)
    (output / f"{ARCHIVE}.sha256").write_text(f"{entry['sha256']}  {ARCHIVE}\n", encoding="utf-8")
    write_catalog(output / "catalog.json", dict(entry, url=archive.resolve().as_uri()))
    return entry


def write_catalog(destination, entry):
    catalog = json.loads(CATALOG.read_text(encoding="utf-8"))
    plugins = [item for item in catalog["plugins"] if item["id"] != entry["id"]]
    catalog["plugins"] = plugins + [entry]
    destination.write_text(as_json(catalog), encoding="utf-8")


def register_release(output):
    # Register the exact tested ZIP only after the release is downloadable.
    archive = output / ARCHIVE
    with ZipFile(archive) as bundle:
        if json.loads(bundle.read("manifest.json")) != MANIFEST:
            raise ValueError("Local archive does not match the current manifest")
    entry = catalog_entry(archive)
    with urlopen(entry["url"], timeout=120) as response:
        if hashlib.sha256(response.read()).hexdigest() != entry["sha256"]:
            raise ValueError("Published ZIP differs from the local archive")
    write_catalog(CATALOG, entry)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output-directory", type=Path, default=ROOT / "build/cedict-es")
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--input", type=Path, help="Build from the pinned .u8 file offline")
    mode.add_argument("--register", action="store_true", help="Verify release and update Resources/catalog.json")
    args = parser.parse_args()
    if args.register:
        register_release(args.output_directory)
        return
    if args.input:
        data = args.input.read_bytes()
    else:
        with urlopen(SOURCE_URL, timeout=120) as response:
            data = response.read()
    print(as_json(package(data, args.output_directory)), end="")


if __name__ == "__main__":
    main()
