# Retrieve historical Tasmanian parliamentary records

Run this manually with Python 3.10 or later, Poppler (`pdftotext` and `pdftoppm`) and Tesseract with English data. It is independent of the scheduled results watcher. Store downloads outside the checkout.

```sh
python3 scripts/extract_tas_hansard.py /tmp/tas-records 1979-09-11 2014-05-06
python3 scripts/extract_tas_hansard.py /tmp/tas-records --year 1979 --year 1980
python3 scripts/extract_tas_hansard.py /tmp/tas-records --pdf 'https://www.parliament.tas.gov.au/__data/assets/pdf_file/0021/107193/1825-Legislative-Council-1825-1826.pdf'
python3 scripts/extract_tas_hansard.py /tmp/tas-records --ocr --pdf /path/to/scanned-paper.pdf
```

For dates from 1979 through 1991 the tool searches the [scanned archive](https://search.parliament.tas.gov.au/search/HouseHistoricalHansard.html). It filters search results by the date embedded in each PDF filename. From 1992 it uses [Hansard search](https://search.parliament.tas.gov.au/) and downloads candidate PDFs and Word documents across the returned pages. Check the date and chamber printed inside each candidate. The phrase can occur in later debates. The index can omit documents, return more than one page or offer another format. An empty result requires investigation.

Use one `--pdf` per early paper, local scan or official Parliament PDF. Each download is saved with extracted UTF-8 text and logged in `sources.csv`. Search links can be reused when the temporary document URLs expire. The tool runs OCR on individual PDF pages with little or no text, retaining the other pages in order. Forced OCR also uses `pdfinfo`. Use `--ocr` for an unreliable existing text layer. A failed request or conversion is recorded, remaining work continues and the command returns a nonzero status. A repeat run reuses downloads for the same URL. A changed catalogue URL downloads a fresh copy.

Read the original roster and any exceptions to the swearing-in statement before adding ceremony records. The [chronology](https://www.parliament.tas.gov.au/visit-and-learn/how-parliament-works/parlsessions) records openings and dissolutions. It does not prove individual oaths. [Early records](https://www.parliament.tas.gov.au/visit-and-learn/history/early-records-of-the-tasmanian-parliament) and the [1825–1856 Council lists](https://www.parliament.tas.gov.au/visit-and-learn/history/mlcs1825to1855) predate the searchable debates. No text is published or loaded automatically.


A year search follows the index’s Next links. For multi-page results from 1992 onwards, it applies Parliament’s date filter and keeps PDF and DOCX parts such as H14APR1.pdf that omit the year. Check printed dates against catalogue dates. Filenames include a hash of the full source URL or local path to keep identically named results separate across runs. Unfiltered searches still require the year in the filename. DOCX text follows paragraph order and excludes embedded images. Keep both formats for comparison where available. Use repeated `--year` arguments for a batch. Search results depend on text recognition, indexing and file naming. Compare the manifest with the actual sitting calendars. Older papers require explicit PDF links or local files. The script does not assume that an empty search proves the chamber did not sit.

Run `python3 -m unittest discover -s spec/history` to check pagination, duplicate names and external links.

### Historical Tasmanian records

The [Council lists](https://www.parliament.tas.gov.au/visit-and-learn/history/mlcs1825to1855) cover appointments from December 1825.
The [biographical register](https://www.parliament.tas.gov.au/__data/assets/pdf_file/0022/54184/finalised20bio20register201825-1980.pdf)
distinguishes by-elections, ministerial by-elections, recounts and seats assigned during redistributions.
Check individual [parliamentary biographies](https://www.parliament.tas.gov.au/visit-and-learn/historyindex/members/a)
against the [parliamentary chronology](https://www.parliament.tas.gov.au/visit-and-learn/how-parliament-works/parlsessions)
and election returns. Preserve established person and membership ids even when an earlier period is found.

Pre-party service can have an empty party. Use the existing reason vocabulary and leave unrepresentable
recounts and district transfers blank. Older dates can reflect month or year precision. See the historical PR
for assumptions and unresolved cases. Keep the verified ceremony dates separate. The historical extraction
tool is a manual research aid. No scheduled job reads the downloaded debates.
