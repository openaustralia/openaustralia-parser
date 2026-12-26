#!/usr/bin/env python3
"""Fetch Tasmania Hansard from Parliament's public index for selected sitting dates.

Run manually. Keep raw documents and text outside the repository. Results include
candidates for review because a debate can mention a different sitting day.
"""
import argparse
import csv
from datetime import date
from xml.etree import ElementTree
from zipfile import ZipFile, BadZipFile
from html.parser import HTMLParser
from http.client import HTTPException
import os
import re
import shutil
import sys
from hashlib import sha256
from urllib.error import URLError
from pathlib import Path
import subprocess
import tempfile
import time
from urllib.parse import quote, unquote, urljoin, urlsplit
from urllib.request import urlopen

HOST = "search.parliament.tas.gov.au"
BASE = "https://" + HOST


class Documents(HTMLParser):
    def __init__(self):
        super().__init__()
        self.links = []
        self.next_page = None

    def handle_starttag(self, tag, attrs):
        href = dict(attrs).get("href") or ""
        if tag == "a" and dict(attrs).get("id") == "isys_var_nextbatch":
            target = urljoin(BASE, href)
            if target.startswith(BASE + "/search/isysquery/") and target.endswith("/list/"):
                self.next_page = target
        if tag == "a" and "/doc/" in href and href.lower().endswith((".pdf", ".docx")):
            link = urljoin(BASE, href)
            if link.startswith(BASE + "/") and link not in self.links:
                self.links.append(link)


def query(day):
    year = day if isinstance(day, int) else day.year
    database = "HistoricalHansard" if year < 1992 else "Hansard"
    phrase = str(day) if isinstance(day, int) else f"{day:%A} {day.day} {day:%B %Y}"
    return (BASE + "/Search/search/search?IW_FIELD_ADVANCE_PHRASE=" + quote(phrase)
            + "&IW_DATABASE=" + database + "&IW_SORT=-9")


def fetch(url):
    time.sleep(1)
    with urlopen(url, timeout=90) as response:
        return response.read()


def extract(pdf, force_ocr):
    text = pdf.with_suffix(".txt")
    # A volume can contain both searchable pages and scans. Keep good text
    # layers, OCR sparse pages separately and hold only one page image at a time.
    data = subprocess.check_output(["pdftotext", "-layout", str(pdf), "-"]) if not force_ocr else None
    if data is None:
        info = subprocess.check_output(["pdfinfo", str(pdf)], env=dict(os.environ, LC_ALL="C"))
        count = re.search(rb"^Pages:\s+(\d+)", info, re.MULTILINE)
        if not count:
            raise ValueError("unknown PDF page count")
        pages = [b""] * int(count[1])
    else:
        pages = data.removesuffix(b"\f").split(b"\f")
    method = "text"
    with tempfile.TemporaryDirectory(dir=text.parent) as tmp:
        for index, page in enumerate(pages):
            if len(page.strip()) > 120:
                continue
            number = str(index + 1)
            subprocess.run(["pdftoppm", "-gray", "-r", "300", "-f", number, "-l", number,
                            "-singlefile", str(pdf), tmp + "/page"], check=True)
            result = subprocess.check_output(["tesseract", tmp + "/page.pgm", "stdout", "-l", "eng"])
            if result.strip():
                pages[index] = result
                method = "ocr"
        transcript = b"\f".join(pages)
        if not transcript.strip():
            raise ValueError("no text extracted")
        output = Path(tmp) / "transcript.txt"
        output.write_bytes(transcript)
        output.replace(text)
    return method


def candidates(day):
    year = day if isinstance(day, int) else day.year
    if year < 1979 or year > date.today().year:
        raise ValueError("use --pdf for material outside the Hansard index")
    search = page = query(day)
    filtered = False
    visited = set()
    seen = set()
    while page:
        if page in visited:
            raise ValueError("repeated results page")
        visited.add(page)
        result = Documents()
        result.feed(fetch(page).decode("utf-8", errors="replace"))
        if page == search and isinstance(day, int) and year >= 1992 and result.next_page:
            filtered = True
            # Apply Parliament's date-bar filter before fetching hundreds of
            # pages containing incidental references to the same year.
            root = result.next_page.rsplit("/", 3)[0]
            page = f"{root}/{year}%2001%2001-{year}%2012%2031/filter/date/"
            continue
        for link in result.links:
            name = unquote(urlsplit(link).path.split("/")[-1])
            if isinstance(day, int):
                if not filtered and str(year) not in name:
                    continue
            elif year < 1992 and day.strftime("%Y%m%d") not in name:
                continue
            # Two chambers can both have a SPEECH97.pdf in one search.
            if link not in seen:
                seen.add(link)
                yield search, link
        page = result.next_page
        if page and isinstance(day, int):
            batch = re.search(r"/(\d+)-\d+/list/$", page)
            if batch:
                start = int(batch[1])
                page = page[:batch.start()] + f"/{start}-{start + 99}/list/"


def word_text(document):
    ns = "{http://schemas.openxmlformats.org/wordprocessingml/2006/main}"
    with ZipFile(document) as archive:
        member = archive.getinfo("word/document.xml")
        if member.file_size > 100_000_000:
            raise ValueError("oversized Word document")
        root = ElementTree.fromstring(archive.read(member))
    # Some parliamentary Word exports use Strict Open XML.
    strict = "{http://purl.oclc.org/ooxml/wordprocessingml/main}"
    if root.tag == strict + "document":
        ns = strict
    return "\n".join("".join(t.text or "" for t in paragraph.iter(ns + "t"))
                     for paragraph in root.iter(ns + "p"))


def collect(source, directory, force_ocr):
    parts = urlsplit(source)
    if parts.scheme:
        if parts.scheme != "https" or parts.netloc not in (HOST, "www.parliament.tas.gov.au"):
            raise ValueError("expected a local PDF or a Parliament HTTPS link")
    name = unquote(parts.path.split("/")[-1])
    is_word = name.lower().endswith(".docx")
    if not is_word and not name.lower().endswith(".pdf"):
        raise ValueError("expected a PDF or DOCX")
    filename = re.sub(r"[^a-zA-Z0-9_.-]", "_", name)
    # Temporary search URLs and ordering may change between runs. Never assign an
    # existing file to a different source merely because the basename matches.
    identity = source if parts.scheme else str(Path(source).resolve())
    filename = sha256(identity.encode()).hexdigest()[:16] + "_" + filename
    directory.mkdir(parents=True, exist_ok=True)
    pdf = directory / filename
    suffix = ".docx.txt" if is_word else ".txt"

    def transcribe(document):
        if not is_word:
            return extract(document, force_ocr)
        text = word_text(document)
        if not text.strip():
            raise ValueError("no text in Word document")
        document.with_suffix(suffix).write_text(text, encoding="utf-8")
        return "docx"

    if parts.scheme and pdf.exists():
        try:
            return pdf, transcribe(pdf)
        except (ValueError, BadZipFile, KeyError, ElementTree.ParseError, subprocess.CalledProcessError) as error:
            if isinstance(error, subprocess.CalledProcessError) and error.cmd[0] == "tesseract":
                raise
            print(pdf, error, "retrying download", file=sys.stderr)

    # Stage both outputs so a bad response cannot displace an existing source.
    with tempfile.TemporaryDirectory(dir=directory) as tmp:
        staged = Path(tmp) / filename
        if parts.scheme:
            data = fetch(source)
            if not data.startswith(b"PK" if is_word else b"%PDF"):
                raise ValueError("wrong download format")
            staged.write_bytes(data)
        else:
            shutil.copyfile(source, staged)
        method = transcribe(staged)
        if pdf.exists():
            previous = sha256(pdf.read_bytes()).hexdigest()
            if previous != sha256(staged.read_bytes()).hexdigest():
                backup = directory / (previous + ".previous")
                if not backup.exists():
                    os.link(pdf, backup)
        staged.replace(pdf)
        staged.with_suffix(suffix).replace(pdf.with_suffix(suffix))
    return pdf, method


def run(args):
    args.destination.mkdir(parents=True, exist_ok=True)
    failures = 0
    with (args.destination / "sources.csv").open("a", newline="") as output:
        writer = csv.writer(output)
        if not output.tell():
            writer.writerow(["request", "document", "method", "search", "source", "error"])
        for item in args.days + args.year + args.pdf:
            try:
                urls = list(candidates(item)) if isinstance(item, (date, int)) else [("", item)]
                if not urls:
                    raise ValueError("no matching document links in the search results")
            except (ValueError, OSError, HTTPException, URLError) as error:
                print(item, error, file=sys.stderr)
                writer.writerow([item, "", "", query(item), "", str(error)])
                failures += 1
                continue
            folder = args.destination / (str(item) if isinstance(item, (date, int)) else "papers")
            for search, link in urls:
                try:
                    pdf, method = collect(link, folder, args.ocr)
                    writer.writerow([item, pdf, method, search, link, ""])
                    print(pdf, method)
                except (ValueError, OSError, HTTPException, URLError, subprocess.CalledProcessError, BadZipFile, KeyError, ElementTree.ParseError) as error:
                    writer.writerow([item, "", "", search, link, str(error)])
                    print(link, error, file=sys.stderr)
                    failures += 1
                output.flush()
    return int(failures > 0)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("destination", type=Path)
    parser.add_argument("days", nargs="*", type=date.fromisoformat)
    parser.add_argument("--year", action="append", type=int, default=[], help="search all result pages for a year")
    parser.add_argument("--pdf", action="append", default=[], help="local PDF or Parliament HTTPS PDF")
    parser.add_argument("--ocr", action="store_true", help="OCR even when a text layer exists")
    args = parser.parse_args()
    if not args.days and not args.pdf and not args.year:
        parser.error("supply a sitting date, --year or --pdf")
    sys.exit(run(args))
