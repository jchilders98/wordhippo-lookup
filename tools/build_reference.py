#!/usr/bin/env python3
"""Build Resources/reference.sqlite from public-domain quotations and lore.

Sources
  Quotes (kind='quote')
    Bartlett's Familiar Quotations, 9th ed.  Project Gutenberg #27889
  Lore (kind='lore')
    Brewer's Dictionary of Phrase and Fable, 1895.  Internet Archive OCR
      dictionaryofphra01brew (A–K) and dictionaryofphra02brew (L–Z).
      The task names 02; that identifier is volume 2 of the two-volume
      set, so volume 1 is ingested as well and Lore covers A–Z.
    Bulfinch's Mythology.  Project Gutenberg #4928
    Aesop's Fables.  Project Gutenberg #11339

The database is read-only at runtime, uses FTS5 with
unicode61 remove_diacritics 2 (no Porter stemming), prefix indexes,
and BM25 ranking that boosts title/headword matches.

Usage
  python3 tools/build_reference.py
  python3 tools/build_reference.py --out /tmp/reference.sqlite
  python3 tools/build_reference.py --from-dir tools/.cache --skip-download
"""
from __future__ import annotations

import argparse
import gzip
import hashlib
import os
import re
import sqlite3
import sys
import time
import urllib.request
from pathlib import Path
from typing import Iterable

ROOT = Path(__file__).resolve().parents[1]
DEFAULT_OUT = ROOT / "Resources" / "reference.sqlite"
CACHE_DIR = ROOT / "tools" / ".cache"
USER_AGENT = "WordHippoLookup-ETL/1.4 (personal research; +https://github.com/jchilders98/wordhippo-lookup)"

SOURCES = {
    "bartlett": {
        "url": "https://www.gutenberg.org/cache/epub/27889/pg27889.txt",
        "file": "pg27889.txt",
        "sha256": None,
    },
    "bulfinch": {
        "url": "https://www.gutenberg.org/cache/epub/4928/pg4928.txt",
        "file": "pg4928.txt",
        "sha256": None,
    },
    "aesop": {
        "url": "https://www.gutenberg.org/cache/epub/11339/pg11339.txt",
        "file": "pg11339.txt",
        "sha256": None,
    },
    "brewer1": {
        "url": "https://archive.org/download/dictionaryofphra01brew/dictionaryofphra01brew_djvu.txt",
        "file": "dictionaryofphra01brew_djvu.txt",
        "sha256": None,
    },
    "brewer2": {
        "url": "https://archive.org/download/dictionaryofphra02brew/dictionaryofphra02brew_djvu.txt",
        "file": "dictionaryofphra02brew_djvu.txt",
        "sha256": None,
    },
}

GUTENBERG_START = re.compile(r"\*\*\* START OF (?:THE|THIS) PROJECT GUTENBERG EBOOK.*\*\*\*", re.I)
GUTENBERG_END = re.compile(r"\*\*\* END OF (?:THE|THIS) PROJECT GUTENBERG EBOOK.*\*\*\*", re.I)

# ---------------------------------------------------------------------------
# Download / IO
# ---------------------------------------------------------------------------

def fetch(url: str, dest: Path, timeout: int = 120) -> None:
    dest.parent.mkdir(parents=True, exist_ok=True)
    req = urllib.request.Request(url, headers={"User-Agent": USER_AGENT})
    with urllib.request.urlopen(req, timeout=timeout) as resp:
        data = resp.read()
    dest.write_bytes(data)


def load_source(key: str, cache: Path, skip_download: bool) -> str:
    meta = SOURCES[key]
    path = cache / meta["file"]
    if not path.exists():
        if skip_download:
            raise FileNotFoundError(f"missing cached source {path}")
        print(f"▸ downloading {key} …", file=sys.stderr)
        fetch(meta["url"], path)
    raw = path.read_bytes()
    for enc in ("utf-8", "utf-8-sig", "latin-1"):
        try:
            return raw.decode(enc)
        except UnicodeDecodeError:
            continue
    return raw.decode("utf-8", errors="replace")


def gutenberg_body(text: str) -> str:
    text = text.replace("\r\n", "\n").replace("\r", "\n")
    m = GUTENBERG_START.search(text)
    if m:
        text = text[m.end() :]
    m = GUTENBERG_END.search(text)
    if m:
        text = text[: m.start()]
    return text


def collapse_ws(s: str) -> str:
    return re.sub(r"[ \t]+", " ", s).strip()


def squash_blank(s: str) -> str:
    s = s.replace("\u00a0", " ")
    s = re.sub(r"[ \t]+\n", "\n", s)
    s = re.sub(r"\n{3,}", "\n\n", s)
    return s.strip()


ITALIC_MARKUP = re.compile(r"_([^_]{1,240})_", re.S)


def strip_gutenberg_italics(s: str) -> str:
    """Turn Project Gutenberg `_italic_` markup into plain text."""
    if not s or "_" not in s:
        return s
    prev = None
    while prev != s:
        prev = s
        s = ITALIC_MARKUP.sub(lambda m: re.sub(r"\s+", " ", m.group(1)).strip(), s)
    return s.replace("_", "")


MISC_ATTR = re.compile(
    r"^([A-Z][A-Za-z0-9 .'\-]+)\s*\(([^)]{2,24})\)\s*[:.]?\s*(.*)$"
)


def format_misc_author(name: str, dates: str) -> str:
    pretty = " ".join(
        (p if p.endswith(".") and len(p) <= 3 else p.capitalize())
        for p in name.replace("  ", " ").split()
    )
    dates = dates.replace("----", "?").replace("-", "–")
    return f"{pretty} ({dates})"


# ---------------------------------------------------------------------------
# Bartlett
# ---------------------------------------------------------------------------

AUTHOR_LINE = re.compile(
    r"^[A-Z][A-Z0-9 .,'’\-&]+?"
    r"(?:\.\s*(?:\d{3,4}|----)(?:\s*-\s*(?:\d{2,4}|----))?\.?)?$"
)
SOURCE_LINE = re.compile(r"^_.*_+\.?$")
FOOTNOTE_MARK = re.compile(r"\[\d+(?:-\d+)?\]")


def parse_bartlett(text: str) -> list[dict]:
    body = gutenberg_body(text)
    start = body.find("\nFAMILIAR QUOTATIONS.\n")
    if start < 0:
        start = body.find("FAMILIAR QUOTATIONS.")
    end = body.find("\nINDEX.\n")
    if start < 0 or end < 0 or end <= start:
        raise ValueError("Bartlett: could not find quotation body / INDEX bounds")
    chunk = body[start:end]
    lines = chunk.split("\n")

    entries: list[dict] = []
    author = "John Bartlett"
    quote_lines: list[str] = []
    source = ""
    misc_mode = False

    def flush() -> None:
        nonlocal quote_lines, source
        raw = "\n".join(quote_lines).strip()
        quote_lines = []
        if not raw:
            source = ""
            return
        cleaned = FOOTNOTE_MARK.sub("", raw)
        cleaned = "\n".join(collapse_ws(ln) for ln in cleaned.split("\n"))
        cleaned = squash_blank(cleaned)
        cleaned = strip_gutenberg_italics(cleaned)
        if len(cleaned) < 8:
            source = ""
            return
        first = cleaned.split("\n", 1)[0]
        title = strip_gutenberg_italics(first[:120])
        attrib = strip_gutenberg_italics(source.strip(" ._"))
        entries.append(
            {
                "kind": "quote",
                "title": title,
                "author": strip_gutenberg_italics(author),
                "body": cleaned,
                "source": "Bartlett's Familiar Quotations (9th ed.)"
                + (f" — {attrib}" if attrib else ""),
                "source_id": "gutenberg:27889",
            }
        )
        source = ""

    i = 0
    while i < len(lines):
        line = lines[i]
        stripped = line.strip()
        if re.match(r"^\[\d+", stripped):
            # Footnote / cross-reference, not a quotation.
            flush()
            i += 1
            while i < len(lines) and lines[i].strip():
                i += 1
            continue
        if not stripped:
            if quote_lines:
                # blank line inside a quote block is kept as a paragraph break
                # only if the next non-empty line is still indented
                j = i + 1
                while j < len(lines) and not lines[j].strip():
                    j += 1
                if j < len(lines) and (lines[j].startswith(" ") or lines[j].startswith("\t")):
                    quote_lines.append("")
                else:
                    flush()
            i += 1
            continue

        if AUTHOR_LINE.match(stripped) and not stripped.startswith("_") and len(stripped) < 80:
            # Avoid treating a short ALL-CAPS quote line as an author.
            letters = [c for c in stripped if c.isalpha()]
            if letters and all(c.isupper() or not c.isalpha() for c in stripped) and not line.startswith(" "):
                flush()
                author = re.sub(r"\.\s*(?:\d{3,4}|----).*$", "", stripped).strip(" .")
                author = author.replace("  ", " ")
                misc_mode = author.upper().startswith("MISCELLANEOUS")
                i += 1
                continue

        if misc_mode and not line.startswith(" ") and not line.startswith("\t"):
            m = MISC_ATTR.match(stripped)
            if m:
                flush()
                author = format_misc_author(m.group(1).strip(), m.group(2).strip())
                work = strip_gutenberg_italics(m.group(3).strip(" ."))
                source = work
                i += 1
                continue

        if stripped.startswith("_") and stripped.endswith("_") or (
            stripped.startswith("_") and "._" in stripped[-3:]
        ):
            source = stripped.strip("_").strip()
            flush()
            i += 1
            continue

        if SOURCE_LINE.match(stripped):
            source = stripped.strip("_").strip()
            flush()
            i += 1
            continue

        if line.startswith(" ") or line.startswith("\t"):
            quote_lines.append(stripped)
            i += 1
            continue

        # Unindented prose under an author (rare) — treat as quote text.
        # In MISCELLANEOUS, unindented attribution lines are handled above.
        if author and not stripped.startswith("(") and not misc_mode:
            quote_lines.append(stripped)
        i += 1

    flush()
    return entries


# ---------------------------------------------------------------------------
# Aesop
# ---------------------------------------------------------------------------

AESOP_TITLE = re.compile(r"^[A-ZÆŒ][A-ZÆŒ0-9 ,'\-;:]{2,70}$")


def parse_aesop(text: str) -> list[dict]:
    body = gutenberg_body(text)
    # Skip contents and illustration lists; fables begin at the last banner
    # before the first full fable.
    marker = None
    for m in re.finditer(r"ÆSOP'S FABLES|AESOP'S FABLES", body):
        marker = m
    if marker:
        body = body[marker.end() :]
    lines = body.split("\n")
    entries: list[dict] = []
    title = None
    buf: list[str] = []

    def flush() -> None:
        nonlocal title, buf
        if not title:
            buf = []
            return
        text_body = squash_blank("\n".join(buf))
        text_body = "\n".join(collapse_ws(ln) if ln.strip() else "" for ln in text_body.split("\n"))
        text_body = squash_blank(text_body)
        if len(text_body) >= 40:
            entries.append(
                {
                    "kind": "lore",
                    "title": title.title() if title.isupper() else title,
                    "author": "Aesop",
                    "body": text_body,
                    "source": "Aesop's Fables (V. S. Vernon Jones translation)",
                    "source_id": "gutenberg:11339",
                }
            )
        title = None
        buf = []

    started = False
    for line in lines:
        stripped = line.strip()
        if not started:
            if stripped == "THE FOX AND THE GRAPES":
                started = True
                title = stripped
            continue
        if AESOP_TITLE.match(stripped) and not stripped.startswith("THE END"):
            flush()
            title = stripped
            continue
        if title:
            buf.append(stripped)
    flush()
    return entries


# ---------------------------------------------------------------------------
# Bulfinch
# ---------------------------------------------------------------------------

CHAPTER_LINE = re.compile(r"^CHAPTER\s+[IVXLCDM]+\.?$", re.I)
PART_LINE = re.compile(
    r"^(STORIES OF GODS AND HEROES|THE AGE OF CHIVALRY|LEGENDS OF CHARLEMAGNE|"
    r"THE AGE OF FABLE|KING ARTHUR AND HIS KNIGHTS|THE MABINOGEON|"
    r"THE QUEEN OF THE FISHES|THE KNIGHTS OF ENGLISH HISTORY)$"
)


def parse_bulfinch(text: str) -> list[dict]:
    body = gutenberg_body(text)
    lines = body.split("\n")
    entries: list[dict] = []
    part = "Bulfinch's Mythology"
    title = None
    buf: list[str] = []
    in_chapter = False

    def flush() -> None:
        nonlocal title, buf, in_chapter
        if not title:
            buf = []
            in_chapter = False
            return
        text_body = squash_blank("\n".join(buf))
        paras = []
        for para in re.split(r"\n\s*\n", text_body):
            paras.append(collapse_ws(para.replace("\n", " ")))
        text_body = "\n\n".join(p for p in paras if p)
        if len(text_body) >= 80:
            entries.append(
                {
                    "kind": "lore",
                    "title": title,
                    "author": "Thomas Bulfinch",
                    "body": text_body,
                    "source": f"Bulfinch's Mythology — {part}",
                    "source_id": "gutenberg:4928",
                }
            )
        title = None
        buf = []
        in_chapter = False

    i = 0
    while i < len(lines):
        stripped = lines[i].strip()
        if PART_LINE.match(stripped):
            flush()
            part = stripped.title() if stripped.isupper() else stripped
            i += 1
            continue
        if CHAPTER_LINE.match(stripped):
            flush()
            # Next non-empty line is the chapter title.
            j = i + 1
            while j < len(lines) and not lines[j].strip():
                j += 1
            chap_title = lines[j].strip() if j < len(lines) else stripped
            if CHAPTER_LINE.match(chap_title) or PART_LINE.match(chap_title):
                chap_title = stripped
                i += 1
            else:
                i = j + 1
            title = chap_title.title() if chap_title.isupper() else chap_title
            in_chapter = True
            continue
        if in_chapter:
            buf.append(stripped)
        i += 1
    flush()
    return entries


# ---------------------------------------------------------------------------
# Brewer OCR
# ---------------------------------------------------------------------------

HYPHEN_BREAK = re.compile(r"(\w)-\n(\w)")
PAGE_NUMBER = re.compile(r"^\s*\d{1,4}\s*$")
RUNNING_HEAD = re.compile(r"^[A-Z][A-Za-z'’.\-]{0,24}$")
DECORATIVE = re.compile(r"^[\s\-_=oO0()•·.]+$")
# Headwords must not swallow the first sentence: periods are allowed only
# in abbreviations such as A.B.C. / A.U.C.
HEADWORD = re.compile(
    r"^("
    r"(?:[A-Z](?:\.[A-Z0-9])+)\.?"
    r"|"
    r"[A-ZÀ-ÖØ-Þ][A-Za-zÀ-ÿ'’\-]{0,40}"
    r"(?:\s+[A-Za-zÀ-ÿ0-9'’\-]{1,30}){0,8}"
    r")"
    r"(?:\s*\([^)]{0,60}\))?"
    r"[.'’]?\s+"
    r"(\S.*)$"
)
BIBLIOGRAPHY_START = re.compile(
    r"CONCISE BIBLIOGRAPHY|BIBLIOGRAPHY OF ENGLISH LITERATURE", re.I
)

OCR_SUBS = [
    (r"\bZhe\b", "The"),
    (r"\bTlie\b", "The"),
    (r"\bTbe\b", "The"),
    (r"\bte\b", "the"),  # too aggressive? skip
    (r"\bVurgil\b", "Virgil"),
    (r"\bAinéid\b", "Aeneid"),
    (r"\bShakspeare\b", "Shakespeare"),
    (r"\bEegister\b", "Register"),
    (r"\bEoman\b", "Roman"),
    (r"\bEomans\b", "Romans"),
    (r"\bBritisa\b", "British"),
    (r"\bErench\b", "French"),
    (r"\bQwr\b", "Our"),
    (r"\bLavy\b", "Lady"),
    (r"\bZady\b", "Lady"),
    (r"\bI7ll\b", "I'll"),
    (r"\b7va\b", "Tea"),
    (r"\bAllustons\b", "Allusions"),
    (r"ﬁ", "fi"),
    (r"ﬂ", "fl"),
    (r"ﬀ", "ff"),
    (r"’", "'"),
    (r"‘", "'"),
    (r"“", '"'),
    (r"”", '"'),
    (r"\u00ad", ""),
]


def clean_brewer_ocr(text: str) -> str:
    text = text.replace("\r\n", "\n").replace("\r", "\n").replace("\f", "\n")
    # Line-end hyphenation: keep intentional compounds (garden-walks) when
    # the continuation is lowercase and the left token is a short function word?
    # Default: join broken words; keep a hyphen when both sides look like a compound
    # that was already hyphenated in print (rare in this OCR).
    text = HYPHEN_BREAK.sub(r"\1\2", text)
    text = re.sub(r"(\w)-\s*\n\s*(\w)", r"\1\2", text)
    for pat, repl in OCR_SUBS:
        if pat == r"\bte\b":
            continue
        text = re.sub(pat, repl, text)
    lines_out: list[str] = []
    for line in text.split("\n"):
        s = line.strip()
        if not s:
            lines_out.append("")
            continue
        if PAGE_NUMBER.match(s) or DECORATIVE.match(s):
            continue
        # Running heads are short title-case words sitting alone.
        if RUNNING_HEAD.match(s) and " " not in s and len(s) <= 18 and not s.endswith("."):
            continue
        lines_out.append(s)
    text = "\n".join(lines_out)
    text = re.sub(r"[ \t]+", " ", text)
    text = re.sub(r"\n{3,}", "\n\n", text)
    return text


def join_brewer_lines(buf: list[str]) -> str:
    para = collapse_ws(" ".join(buf))
    # Rejoin OCR hyphenation that survived as "La- co'nia" / "im- prisoning".
    para = re.sub(r"(\w)- (\w)", r"\1\2", para)
    para = re.sub(r"(\w) - (\w)", r"\1-\2", para)
    return para


def parse_brewer(text: str, volume: str) -> list[dict]:
    cleaned = clean_brewer_ocr(text)
    m = BIBLIOGRAPHY_START.search(cleaned)
    if m and m.start() > len(cleaned) * 0.6:
        cleaned = cleaned[: m.start()]

    # Join wrapped lines into paragraphs, then split on headwords.
    paragraphs: list[str] = []
    buf: list[str] = []
    for line in cleaned.split("\n"):
        if not line.strip():
            if buf:
                paragraphs.append(join_brewer_lines(buf))
                buf = []
            continue
        buf.append(line.strip())
    if buf:
        paragraphs.append(join_brewer_lines(buf))

    entries: list[dict] = []
    current_title = None
    current_body: list[str] = []

    def flush() -> None:
        nonlocal current_title, current_body
        if not current_title:
            current_body = []
            return
        body = squash_blank(" ".join(current_body))
        body = collapse_ws(body)
        if len(body) >= 24 and len(current_title) >= 1:
            entries.append(
                {
                    "kind": "lore",
                    "title": current_title,
                    "author": "E. Cobham Brewer",
                    "body": body,
                    "source": f"Brewer's Dictionary of Phrase and Fable (1895, vol. {volume})",
                    "source_id": f"archive:dictionaryofphra0{volume}brew",
                }
            )
        current_title = None
        current_body = []

    for para in paragraphs:
        m = HEADWORD.match(para)
        if m:
            head = collapse_ws(m.group(1))
            rest = m.group(2).strip()
            # Reject OCR garbage heads (too many non-letters).
            letters = sum(c.isalpha() for c in head)
            if letters < max(1, len(head) // 3):
                if current_title:
                    current_body.append(para)
                continue
            # Avoid splitting on sentence starts that look like "The. Something"
            if head.lower() in {"the", "a", "an", "and", "but", "or"}:
                if current_title:
                    current_body.append(para)
                continue
            flush()
            current_title = head.strip(" .'’")
            current_body = [rest]
        elif current_title:
            current_body.append(para)
    flush()
    return entries


# ---------------------------------------------------------------------------
# SQLite
# ---------------------------------------------------------------------------

SCHEMA_SQL = """
PRAGMA journal_mode = OFF;
PRAGMA synchronous = OFF;
PRAGMA temp_store = MEMORY;

CREATE TABLE meta (
  key TEXT PRIMARY KEY,
  value TEXT NOT NULL
);

CREATE TABLE entries (
  id INTEGER PRIMARY KEY,
  kind TEXT NOT NULL CHECK (kind IN ('quote', 'lore')),
  title TEXT NOT NULL,
  author TEXT NOT NULL DEFAULT '',
  body TEXT NOT NULL,
  source TEXT NOT NULL,
  source_id TEXT NOT NULL DEFAULT ''
);

CREATE INDEX entries_kind ON entries(kind);

CREATE VIRTUAL TABLE entries_fts USING fts5(
  title,
  author,
  body,
  content = 'entries',
  content_rowid = 'id',
  tokenize = 'unicode61 remove_diacritics 2',
  prefix = '2 3',
  detail = column
);
"""


def build_db(entries: Iterable[dict], out: Path, detail: str = "column") -> dict:
    out.parent.mkdir(parents=True, exist_ok=True)
    if out.exists():
        out.unlink()
    schema = SCHEMA_SQL
    if detail != "column":
        schema = schema.replace("detail = column", f"detail = {detail}")
    con = sqlite3.connect(str(out))
    try:
        con.executescript(schema)
        rows = []
        for e in entries:
            rows.append({
                **e,
                "title": strip_gutenberg_italics(e["title"]),
                "author": strip_gutenberg_italics(e["author"]),
                "body": strip_gutenberg_italics(e["body"]),
                "source": strip_gutenberg_italics(e["source"]),
            })
        con.executemany(
            "INSERT INTO entries(kind, title, author, body, source, source_id) "
            "VALUES (:kind, :title, :author, :body, :source, :source_id)",
            rows,
        )
        con.execute("INSERT INTO entries_fts(entries_fts) VALUES('rebuild')")
        counts = {
            "quote": con.execute("SELECT count(*) FROM entries WHERE kind='quote'").fetchone()[0],
            "lore": con.execute("SELECT count(*) FROM entries WHERE kind='lore'").fetchone()[0],
            "total": con.execute("SELECT count(*) FROM entries").fetchone()[0],
        }
        meta = {
            "schema": "1",
            "tokenizer": "unicode61 remove_diacritics 2",
            "detail": detail,
            "built_at": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
            "quotes": str(counts["quote"]),
            "lore": str(counts["lore"]),
        }
        con.executemany("INSERT INTO meta(key, value) VALUES (?, ?)", list(meta.items()))
        con.commit()
        con.execute("VACUUM")
    finally:
        con.close()
    return counts


def fts_query(user: str) -> str:
    tokens = re.findall(r"[0-9A-Za-zÀ-ÿ']+", user.lower())
    tokens = [t.replace("'", "") for t in tokens if t.replace("'", "")]
    if not tokens:
        return ""
    # Prefix match each token; quote tokens so FTS operators in user text cannot leak.
    return " ".join(f'"{t}"*' for t in tokens)


def search(db: Path, query: str, kind: str, limit: int = 30) -> list[tuple]:
    match = fts_query(query)
    if not match:
        return []
    con = sqlite3.connect(f"file:{db}?mode=ro", uri=True)
    try:
        sql = """
        SELECT e.id, e.title, e.author, e.source,
               CASE
                 WHEN instr(snippet(entries_fts, 2, '[', ']', '…', 24), '[') > 0
                   THEN snippet(entries_fts, 2, '[', ']', '…', 24)
                 ELSE snippet(entries_fts, 0, '[', ']', '…', 16)
               END AS snip,
               bm25(entries_fts, 12.0, 4.0, 1.0) AS rank
        FROM entries_fts
        JOIN entries e ON e.id = entries_fts.rowid
        WHERE entries_fts MATCH ? AND e.kind = ?
        ORDER BY rank
        LIMIT ?
        """
        t0 = time.perf_counter()
        rows = con.execute(sql, (match, kind, limit)).fetchall()
        ms = (time.perf_counter() - t0) * 1000
        return rows, ms
    finally:
        con.close()


def verify(db: Path) -> None:
    print("▸ verifying", db, file=sys.stderr)
    con = sqlite3.connect(f"file:{db}?mode=ro", uri=True)
    quote_n = con.execute("SELECT count(*) FROM entries WHERE kind='quote'").fetchone()[0]
    lore_n = con.execute("SELECT count(*) FROM entries WHERE kind='lore'").fetchone()[0]
    print(f"  quotes={quote_n}  lore={lore_n}  total={quote_n + lore_n}")
    for sample in ("Labyrinth", "Laconic", "Lady of Shalott", "Lady of Shallott", "Aaron"):
        row = con.execute(
            "SELECT title, substr(body,1,80) FROM entries WHERE kind='lore' AND title LIKE ? LIMIT 1",
            (sample + "%",),
        ).fetchone()
        print(f"  brewer sample {sample!r}: {row}")
    # dying must not match Seedy via stemming
    dying = con.execute(
        "SELECT count(*) FROM entries_fts WHERE entries_fts MATCH 'dying'"
    ).fetchone()[0]
    seedy = con.execute(
        "SELECT count(*) FROM entries e JOIN entries_fts f ON f.rowid=e.id "
        "WHERE entries_fts MATCH 'dying' AND (e.body LIKE '%Seedy%' OR e.title LIKE '%Seedy%')"
    ).fetchone()[0]
    print(f"  MATCH dying hits={dying}; of those mentioning Seedy={seedy}")
    con.close()

    for q, kind in (("happy", "quote"), ("dying", "quote"), ("labyrinth", "lore"), ("prometheus", "lore")):
        rows, ms = search(db, q, kind)
        print(f"  query {kind}/{q!r}: {len(rows)} hits in {ms:.2f} ms")
        if rows:
            print(f"    top: {rows[0][1][:70]!r}  rank={rows[0][5]:.3f}")

    raw = db.stat().st_size
    gz_path = db.with_suffix(db.suffix + ".gz")
    with db.open("rb") as src, gzip.open(gz_path, "wb", compresslevel=9) as dst:
        dst.write(src.read())
    gz = gz_path.stat().st_size
    gz_path.unlink()
    print(f"  size uncompressed={raw/1e6:.2f} MB  gzipped={gz/1e6:.2f} MB")


def parse_all(cache: Path, skip_download: bool) -> list[dict]:
    bartlett = parse_bartlett(load_source("bartlett", cache, skip_download))
    print(f"  Bartlett quotes: {len(bartlett)}", file=sys.stderr)
    aesop = parse_aesop(load_source("aesop", cache, skip_download))
    print(f"  Aesop fables: {len(aesop)}", file=sys.stderr)
    bulfinch = parse_bulfinch(load_source("bulfinch", cache, skip_download))
    print(f"  Bulfinch chapters: {len(bulfinch)}", file=sys.stderr)
    brewer1 = parse_brewer(load_source("brewer1", cache, skip_download), "1")
    print(f"  Brewer vol. 1 entries: {len(brewer1)}", file=sys.stderr)
    brewer2 = parse_brewer(load_source("brewer2", cache, skip_download), "2")
    print(f"  Brewer vol. 2 entries: {len(brewer2)}", file=sys.stderr)
    return bartlett + aesop + bulfinch + brewer1 + brewer2


def main(argv: list[str] | None = None) -> int:
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--out", type=Path, default=DEFAULT_OUT)
    p.add_argument("--cache", type=Path, default=CACHE_DIR)
    p.add_argument("--from-dir", type=Path, default=None, help="read sources from this directory")
    p.add_argument("--skip-download", action="store_true")
    p.add_argument("--detail", choices=("full", "column"), default="column")
    p.add_argument("--verify-only", action="store_true")
    args = p.parse_args(argv)

    if args.verify_only:
        verify(args.out)
        return 0

    cache = args.from_dir or args.cache
    cache.mkdir(parents=True, exist_ok=True)
    print("▸ parsing sources", file=sys.stderr)
    entries = parse_all(cache, skip_download=args.skip_download or args.from_dir is not None)
    if len(entries) < 100:
        print("too few entries parsed", file=sys.stderr)
        return 1
    print(f"▸ writing {args.out} ({len(entries)} entries)", file=sys.stderr)
    counts = build_db(entries, args.out, detail=args.detail)
    print(f"  wrote quotes={counts['quote']} lore={counts['lore']}", file=sys.stderr)
    verify(args.out)
    return 0


if __name__ == "__main__":
    sys.exit(main())
