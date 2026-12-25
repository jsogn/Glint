from contextlib import closing
import hashlib
import io
import json
from pathlib import Path
import sqlite3
import sys
import tempfile
import unittest
from unittest.mock import patch
from zipfile import ZipFile

import build_spanish_dictionary as builder


# Adapted CC BY-SA 4.0 examples from CEDICT Translations. See cedict-es/NOTICE.txt.
SAMPLE = """#! entries=8
#! language=es
#! license=https://creativecommons.org/licenses/by-sa/4.0/
學校 学校 [xue2 xiao4] /escuela/CL:所[suo3]/
謝謝 谢谢 [xie4 xie5] /agradecer/gracias/gracias/
設計 设计 [she4 ji4] /diseñar; planear/diseño; plan/
主機名 主机名 [zhu3 ji1 ming2] /nombre de host (de un ordenador en red)/
早上好 早上好 [zao3 shang5 hao3] /¡Buenos días!/
辦 办 [ban4] /ocuparse de; tratar; organizar/establecer; fundar; gestionar; dirigir/tramitar; investigar; procesar/oficina/
打開天窗說亮話 打开天窗说亮话 [da3 kai1 tian1 chuang1 shuo1 liang4 hua4] /(no) andarse con rodeos; (no) andar con medias palabras/
結合律 结合律 [jie2 he2 lu:4] /ley asociativa (xy)z = x(yz) (matemáticas)/
""".encode()
SAMPLE_SHA256 = hashlib.sha256(SAMPLE).hexdigest()


class SpanishSenseTests(unittest.TestCase):
    def test_source_annotations_are_filtered_per_sense(self):
        for text in [
            "CL:pares", "clasificador para caballos", "apellido Ding", "pronunciación [da3]",
            "pron. en Taiwán [sang1 men2 xing1]", "también pr. [yao1]", "véase también [da3]",
            "ver [da3]", "variante de [da3]", "abrev. de China",
        ]:
            self.assertEqual(builder.senses(text), [], text)
        self.assertEqual(
            builder.senses("lit. una luz (nota; otra); fig. ver la luz/ver con buenos ojos algo"),
            ["ver la luz", "ver con buenos ojos algo"],
        )

    def test_valid_phrases_preserve_accents_punctuation_and_prepositions(self):
        for text in [
            "a veces", "¿qué tal?", "¡Buenos días!", "vitamina [B1]", "él／ella", "España",
            "pronunciación correcta", "apellido de soltera", "clasificador de documentos",
            "persona que vende libros", "nombre de host", "variante de carácter chino",
        ]:
            self.assertEqual(builder.senses(text), [text], text)

    def test_parentheses_keep_negation_and_formula_groups(self):
        self.assertEqual(
            builder.senses("(no) andarse con rodeos; (no) andar con medias palabras"),
            ["no andarse con rodeos; no andar con medias palabras"],
        )
        self.assertEqual(builder.senses("(ni) una sola persona/(nadie)"), ["ni una sola persona", "nadie"])
        self.assertEqual(builder.senses("simplemente (no) poder"), ["simplemente no poder"])
        self.assertEqual(builder.senses("(no) nunca más; (no) más"), ["nunca más; no más"])
        self.assertEqual(builder.senses("óxido de manganeso(iv)"), ["óxido de manganeso（IV）"])
        self.assertEqual(builder.senses("f(x)"), ["f（x）"])
        self.assertEqual(builder.senses("hermano(s) y hermana(s)"), ["hermano（s） y hermana（s）"])
        self.assertEqual(builder.senses("ley asociativa (xy)z = x(yz) (matemáticas)"), ["ley asociativa （xy）z = x（yz）"])

    def test_only_redundant_names_and_short_standalone_literals_are_recovered(self):
        self.assertEqual(
            builder.senses("Lago Daming en Jinan 濟南|济南[Ji3 nan2], Shandong"),
            ["Lago Daming en Jinan, Shandong"],
        )
        self.assertEqual(builder.senses("véase 江[jiang1]/usado en 江[jiang1]/variante de 江[jiang1]"), [])
        self.assertEqual(builder.senses("véase Jiang Ziya 姜子牙[Jiang1 Zi3 ya2]"), [])
        self.assertEqual(builder.senses("lit. amigo del blog"), ["amigo del blog"])
        self.assertEqual(builder.senses("lit. mangas cortadas; fig. referencia a 典[dan3]"), [])
        self.assertEqual(builder.senses("lit. un texto largo que no cabe en una sola línea"), [])

    def test_synonyms_keep_their_group_and_first_occurrence(self):
        self.assertEqual(
            builder.senses("uno; dos (nota / nota; otra)/dos; tres/uno"),
            ["uno; dos", "tres"],
        )


class SpanishDictionaryTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name).resolve()
        self.output = self.root / "build"
        self.archive = self.output / builder.ARCHIVE
        self.catalog = self.root / "catalog.json"
        self.catalog.write_bytes(builder.CATALOG.read_bytes())
        for change in (
            patch.object(builder, "CATALOG", self.catalog),
            patch.dict(builder.MANIFEST, sourceChecksum=SAMPLE_SHA256),
        ):
            change.start()
            self.addCleanup(change.stop)

    def test_sqlite_aliases_deduplication_and_source_order(self):
        database = self.root / "dictionary.sqlite3"
        stats = builder.build_database(SAMPLE, database)
        self.assertEqual(stats, {"sourceEntries": 8, "rows": 25, "queryTerms": 15})
        with closing(sqlite3.connect(database)) as db:
            self.assertEqual(db.execute("SELECT DISTINCT source_lang, target_lang FROM entries").fetchall(),
                             [("zh-Hans", "es")])
            for term, expected in [
                ("學校", ["escuela"]), ("学校", ["escuela"]), ("谢谢", ["agradecer", "gracias"]),
                ("设计", ["diseñar; planear", "diseño; plan"]), ("主机名", ["nombre de host"]),
            ]:
                rows = db.execute("SELECT target FROM entries WHERE source=? ORDER BY source_order", (term,))
                self.assertEqual([row[0] for row in rows], expected)

    def test_bad_inputs_never_replace_an_existing_archive(self):
        builder.package(SAMPLE, self.output)
        original = self.archive.read_bytes()
        with self.assertRaisesRegex(ValueError, "SHA256"):
            builder.package(SAMPLE + b"\n", self.output)
        for bad in [
            SAMPLE.replace(b"entries=8", b"entries=9"), SAMPLE.replace(b"language=es", b"language=en"),
            SAMPLE.replace(b"by-sa", b"by-nc"), SAMPLE + b"broken\n",
        ]:
            with patch.dict(builder.MANIFEST, sourceChecksum=hashlib.sha256(bad).hexdigest()):
                with self.assertRaises(ValueError):
                    builder.package(bad, self.output)
        self.assertEqual(self.archive.read_bytes(), original)

    def test_archive_and_catalog_use_distinct_source_database_and_zip_checksums(self):
        original = self.catalog.read_bytes()
        entry = builder.package(SAMPLE, self.output)
        archive = self.archive.read_bytes()
        with ZipFile(self.archive) as bundle:
            self.assertEqual(set(bundle.namelist()), {
                "manifest.json", "dictionary.sqlite3", "provenance.json", "LICENSE.txt", "NOTICE.txt",
            })
            for file in ("LICENSE.txt", "NOTICE.txt"):
                self.assertEqual(bundle.read(file), (builder.ASSETS / file).read_bytes())
            embedded = json.loads(bundle.read("manifest.json"))
            self.assertEqual(embedded["sourceChecksum"], hashlib.sha256(SAMPLE).hexdigest())
            self.assertEqual(embedded["source"], "catalog")
            self.assertEqual(embedded["translationTargets"], ["es"])
            self.assertEqual((embedded["role"], embedded["priority"]), ("authoritative", 2))
            provenance = json.loads(bundle.read("provenance.json"))
            self.assertEqual(provenance["sourceSHA256"], hashlib.sha256(SAMPLE).hexdigest())
            self.assertEqual(provenance["databaseSHA256"], hashlib.sha256(bundle.read("dictionary.sqlite3")).hexdigest())
        self.assertEqual(entry["sha256"], hashlib.sha256(archive).hexdigest())
        self.assertEqual(entry["sizeBytes"], len(archive))
        local = json.loads((self.output / "catalog.json").read_bytes())["plugins"]
        self.assertEqual(local[-1], dict(entry, url=self.archive.as_uri()))
        self.assertEqual(self.catalog.read_bytes(), original)
        builder.package(SAMPLE, self.output)
        self.assertEqual(self.archive.read_bytes(), archive)

    def test_build_cannot_overwrite_the_shipped_catalog(self):
        original = self.catalog.read_bytes()
        with self.assertRaisesRegex(ValueError, "separate directory"):
            builder.package(SAMPLE, self.catalog.parent)
        self.assertEqual(self.catalog.read_bytes(), original)

    def test_registration_requires_matching_release_and_keeps_other_plugins(self):
        entry = builder.package(SAMPLE, self.output)
        original = self.catalog.read_bytes()
        with patch.dict(builder.MANIFEST, priority=3):
            with self.assertRaisesRegex(ValueError, "current manifest"):
                builder.register_release(self.output)
        with patch.object(builder, "urlopen", return_value=io.BytesIO(b"other ZIP")):
            with self.assertRaisesRegex(ValueError, "Published ZIP"):
                builder.register_release(self.output)
        self.assertEqual(self.catalog.read_bytes(), original)
        for _ in range(2):
            with patch.object(builder, "urlopen", return_value=io.BytesIO(self.archive.read_bytes())):
                builder.register_release(self.output)
        others = [p for p in json.loads(original)["plugins"] if p["id"] != entry["id"]]
        self.assertEqual(json.loads(self.catalog.read_bytes())["plugins"], others + [entry])


if __name__ == "__main__":
    if sys.argv[1:2] == ["--fixture"]:
        with patch.dict(builder.MANIFEST, sourceChecksum=SAMPLE_SHA256):
            builder.package(SAMPLE, Path(sys.argv[2]))
    else:
        unittest.main()
