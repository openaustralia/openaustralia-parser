import unittest
import tempfile
from pathlib import Path
from unittest.mock import patch
from scripts import extract_tas_hansard as archive


class HistoryTest(unittest.TestCase):
    def test_year_follows_batches_and_skips_other_years(self):
        pages = [
            b'<a href="/doc/H19901001.pdf"></a><a href="/doc/H19921201.pdf"></a>'
            b'<a id="isys_var_nextbatch" href="/search/isysquery/x/11-20/list/">Next</a>',
            b'<a href="/doc/C19901001.pdf"></a><a href="/doc/H19901001.pdf"></a>',
        ]
        with patch.object(archive, "fetch", side_effect=pages):
            links = [link.split("/")[-1] for _, link in archive.candidates(1990)]
        self.assertEqual(links, ["H19901001.pdf", "C19901001.pdf"])

    def test_index_cannot_redirect_the_download_to_another_site(self):
        page = b'<a href="https://example.org/doc/H19820304.pdf">unrelated</a>'
        with patch.object(archive, "fetch", return_value=page):
            self.assertEqual(list(archive.candidates(1982)), [])

    def test_repeated_batch_is_an_error(self):
        page = b'<a id="isys_var_nextbatch" href="/search/isysquery/x/11-20/list/">Next</a>'
        with patch.object(archive, "fetch", return_value=page):
            with self.assertRaisesRegex(ValueError, "repeated"):
                list(archive.candidates(1982))

    def test_word_and_pdf_versions_do_not_overwrite_each_other(self):
        from zipfile import ZipFile

        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            doc = root / "debate.docx"
            with ZipFile(doc, "w") as output:
                output.writestr("word/document.xml", """
                    <w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
                      <w:p><w:r><w:t>First</w:t></w:r></w:p><w:p><w:r><w:t>Second</w:t></w:r></w:p>
                    </w:document>""")
            (root / "debate.txt").write_text("PDF")
            with patch.object(archive, "fetch", return_value=doc.read_bytes()):
                saved, _ = archive.collect(archive.BASE + "/debate.docx", root, False)
            self.assertEqual(saved.with_suffix(".docx.txt").read_text(), "First\nSecond")
            self.assertEqual((root / "debate.txt").read_text(), "PDF")

    def test_year_uses_date_filter_for_modern_results(self):
        pages = [
            b'<a id="isys_var_nextbatch" href="/search/isysquery/x/11-20/list/">Next</a>',
            b'<a href="/doc/HA%201%20March%202014.docx">Download</a>',
        ]
        with patch.object(archive, "fetch", side_effect=pages) as request:
            result = list(archive.candidates(2014))
        self.assertEqual(len(result), 1)
        self.assertIn("/2014%2001%2001-2014%2012%2031/filter/date/", request.call_args.args[0])

    def test_date_filtered_archive_retains_undated_parts_and_duplicate_names(self):

        pages = [
            b'<a id="isys_var_nextbatch" href="/search/isysquery/x/11-20/list/">Next</a>',
            b'<a href="/1/doc/H14APR1.pdf"></a><a href="/2/doc/SPEECH.pdf"></a>'
            b'<a id="isys_var_nextbatch" href="/search/isysquery/y/11-20/list/">Next</a>',
            b'<a href="/11/doc/speech.pdf"></a>',
        ]
        with patch.object(archive, "fetch", side_effect=pages) as request:
            results = list(archive.candidates(1992))
        self.assertIn("/1992%2001%2001-1992%2012%2031/filter/date/", request.call_args_list[1].args[0])
        self.assertEqual([link.split("/")[-1] for _, link in results],
                         ["H14APR1.pdf", "SPEECH.pdf", "speech.pdf"])


    def test_same_name_on_different_links_keeps_both_sources_across_reordered_runs(self):
        first = archive.BASE + "/1/doc/SPEECH.pdf"
        second = archive.BASE + "/2/doc/SPEECH.pdf"
        page = f'<a href="{first}"></a><a href="{second}"></a>'.encode()
        with patch.object(archive, "fetch", return_value=page):
            links = list(archive.candidates(archive.date(1997, 1, 1)))
            self.assertEqual([link for _, link in links], [first, second])
        with tempfile.TemporaryDirectory() as tmp, patch.object(archive.subprocess, "check_output", return_value=b"Text " * 40):
            with patch.object(archive, "fetch", side_effect=[b"%PDF-A", b"%PDF-B"]) as fetch:
                for url, content in [(first, b"%PDF-A"), (second, b"%PDF-B"), (second, b"%PDF-B"), (first, b"%PDF-A")]:
                    path, _ = archive.collect(url, Path(tmp), False)
                    self.assertEqual(path.read_bytes(), content)
                self.assertEqual(fetch.call_count, 2)

    def test_invalid_cache_survives_failed_download_and_recovers(self):
        url = archive.BASE + "/doc/H1997.pdf"
        failure = archive.subprocess.CalledProcessError(1, ["pdftotext"])
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            path = root / (archive.sha256(url.encode()).hexdigest()[:16] + "_H1997.pdf")
            path.write_bytes(b"%PDF-broken")
            path.with_suffix(".txt").write_text("prior")
            with patch.object(archive, "fetch", side_effect=[b"%PDF-bad", b"%PDF-fixed"]), \
                    patch.object(archive.subprocess, "check_output", side_effect=[failure] * 3 + [b"New " * 40]):
                with self.assertRaises(archive.subprocess.CalledProcessError):
                    archive.collect(url, root, False)
                self.assertEqual(path.read_bytes(), b"%PDF-broken")
                self.assertEqual(path.with_suffix(".txt").read_text(), "prior")
                self.assertEqual(archive.collect(url, root, False), (path, "text"))
                self.assertEqual(path.read_bytes(), b"%PDF-fixed")
                self.assertEqual(next(root.glob("*.previous")).read_bytes(), b"%PDF-broken")

    def test_mixed_pdf_recovers_a_scan_between_searchable_pages(self):
        paragraph = b"Parliament " * 20
        with tempfile.TemporaryDirectory() as tmp, patch.object(archive.subprocess, "run") as render:
            pdf = Path(tmp) / "volume.pdf"
            with patch.object(archive.subprocess, "check_output",
                              side_effect=[paragraph + b"\f\f" + paragraph + b"\f", b"Recovered"]):
                self.assertEqual(archive.extract(pdf, False), "ocr")
            self.assertEqual(render.call_count, 1)
            self.assertIn("2", render.call_args.args[0])
            self.assertEqual(pdf.with_suffix(".txt").read_bytes(), paragraph + b"\fRecovered\f" + paragraph)

    def test_strict_open_xml_debate(self):
        from io import BytesIO
        from zipfile import ZipFile

        doc = BytesIO()
        with ZipFile(doc, "w") as archive_file:
            archive_file.writestr("word/document.xml", """
                <w:document xmlns:w="http://purl.oclc.org/ooxml/wordprocessingml/main">
                  <w:body><w:p><w:r><w:t>Assembly</w:t></w:r></w:p></w:body>
                </w:document>""")
        self.assertEqual(archive.word_text(doc), "Assembly")
