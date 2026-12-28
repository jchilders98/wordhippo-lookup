#!/usr/bin/env python3
"""ETL unit tests: parsers, FTS5 ranking/snippets, dying≠Seedy, OCR cleanup."""
from __future__ import annotations

import sqlite3
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "tools"))
import build_reference as br  # noqa: E402

FIX = ROOT / "Tests" / "etl_fixtures"


class ParserTests(unittest.TestCase):
    def test_bartlett_quotes_and_skips_footnotes(self):
        entries = br.parse_bartlett((FIX / "bartlett.txt").read_text())
        bodies = [e["body"] for e in entries]
        authors = {e["author"] for e in entries}
        self.assertTrue(any("happy few" in b for b in bodies))
        self.assertTrue(any("To be, or not to be" in b for b in bodies))
        self.assertTrue(any("gladly teche" in b for b in bodies))
        self.assertIn("WILLIAM SHAKESPEARE", authors)
        self.assertIn("GEOFFREY CHAUCER", authors)
        self.assertFalse(any(b.startswith("[11-1]") for b in bodies))
        self.assertTrue(all(e["kind"] == "quote" for e in entries))
        self.assertGreaterEqual(len(entries), 4)
        festive = next(e for e in entries if "festive scenes" in e["body"])
        self.assertEqual(festive["author"], "William A. Muhlenberg (1796–1877)")
        self.assertTrue(festive["body"].startswith("Oh, leave the gay and festive scenes"))
        self.assertNotIn("MISCELLANEOUS", festive["author"])
        self.assertNotIn("_", festive["body"])
        self.assertNotIn("_I would not live alway._", festive["body"])

    def test_aesop_fables(self):
        entries = br.parse_aesop((FIX / "aesop.txt").read_text())
        titles = [e["title"] for e in entries]
        self.assertIn("The Fox And The Grapes", titles)
        self.assertIn("The Goose That Laid The Golden Eggs", titles)
        grapes = next(e for e in entries if "Grapes" in e["title"])
        self.assertIn("hungry Fox", grapes["body"])
        self.assertEqual(grapes["kind"], "lore")

    def test_bulfinch_chapters(self):
        entries = br.parse_bulfinch((FIX / "bulfinch.txt").read_text())
        titles = [e["title"] for e in entries]
        self.assertTrue(any("Prometheus" in t for t in titles))
        self.assertTrue(any("Introduction" in t for t in titles))
        self.assertTrue(all(e["kind"] == "lore" for e in entries))

    def test_gutenberg_italics_and_misc_author(self):
        self.assertEqual(br.strip_gutenberg_italics("_I would not live alway._"), "I would not live alway.")
        self.assertEqual(
            br.format_misc_author("WILLIAM A. MUHLENBERG", "1796-1877"),
            "William A. Muhlenberg (1796–1877)",
        )
        entries = br.parse_bartlett((FIX / "bartlett.txt").read_text())
        self.assertFalse(any("_" in e["body"] or "_" in e["title"] or "_" in e["source"] for e in entries))

    def test_brewer_ocr_headwords(self):
        entries = br.parse_brewer((FIX / "brewer.txt").read_text(), "2")
        by_title = {e["title"]: e for e in entries}
        self.assertIn("Labyrinth", by_title)
        self.assertIn("Laconic", by_title)
        self.assertIn("Lady of Shallott", by_title)
        self.assertIn("Aaron", by_title)
        self.assertIn("garden-walks", by_title["Labyrinth"]["body"])
        self.assertTrue(by_title["Laconic"]["body"].startswith("Very concise"))
        self.assertIn("Laconia", by_title["Laconic"]["body"].replace("'", "").replace("’", ""))
        self.assertNotIn("BIBLIOGRAPHY", " ".join(by_title))
        self.assertFalse(any("Night Thoughts" in e["body"] for e in entries))


class FTSTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.db = Path(self.tmp.name) / "ref.sqlite"
        bartlett = br.parse_bartlett((FIX / "bartlett.txt").read_text())
        lore = (
            br.parse_aesop((FIX / "aesop.txt").read_text())
            + br.parse_bulfinch((FIX / "bulfinch.txt").read_text())
            + br.parse_brewer((FIX / "brewer.txt").read_text(), "2")
        )
        # Extra rows for stemming / ranking checks.
        extra = [
            {
                "kind": "quote",
                "title": "A seedy coat",
                "author": "ANON",
                "body": "He wore a seedy coat.",
                "source": "test",
                "source_id": "test",
            }
        ]
        br.build_db(bartlett + lore + extra, self.db)

    def tearDown(self):
        self.tmp.cleanup()

    def test_prefix_and_title_boost(self):
        rows, ms = br.search(self.db, "happy", "quote")
        self.assertGreaterEqual(len(rows), 1)
        self.assertLess(ms, 50)
        self.assertIn("happy", rows[0][1].lower() + rows[0][4].lower())

    def test_dying_does_not_match_seedy(self):
        con = sqlite3.connect(f"file:{self.db}?mode=ro", uri=True)
        hits = con.execute(
            "SELECT e.title, e.body FROM entries_fts f JOIN entries e ON e.id=f.rowid "
            "WHERE entries_fts MATCH 'dying'"
        ).fetchall()
        con.close()
        blob = " ".join(t + " " + b for t, b in hits).lower()
        self.assertNotIn("seedy", blob)

    def test_snippet_marks_query(self):
        rows, _ = br.search(self.db, "labyrinth", "lore")
        self.assertGreaterEqual(len(rows), 1)
        self.assertEqual(rows[0][1], "Labyrinth")
        self.assertIn("[", rows[0][4])
        self.assertIn("Labyrinth", rows[0][4])

    def test_schema_uses_unicode61_not_porter(self):
        con = sqlite3.connect(f"file:{self.db}?mode=ro", uri=True)
        sql = con.execute("SELECT sql FROM sqlite_master WHERE name='entries_fts'").fetchone()[0]
        con.close()
        self.assertIn("unicode61", sql)
        self.assertIn("remove_diacritics 2", sql)
        self.assertNotIn("porter", sql.lower())


if __name__ == "__main__":
    unittest.main(verbosity=2)
