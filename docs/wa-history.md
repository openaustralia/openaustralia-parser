# Extracting Western Australian records by hand

Run from the parser root with the Ruby bundle, Chrome, Poppler and Tesseract with English data. Use an empty directory outside the parser and the live import tree. These commands only produce files for review.

```sh
bundle exec ruby scripts/extract_wa_history.rb --minutes 1832-01-01 1870-12-31 "$HOME/wa-history"
bundle exec ruby scripts/extract_wa_history.rb 1870-12-05 1870-12-31 "$HOME/wa-history"
bundle exec ruby scripts/extract_wa_history.rb --ocr 1891-01-20 1891-01-20 "$HOME/wa-history"
```

The first command reads the [Council minutes index](https://www.parliament.wa.gov.au/Parliament/Library/Minutes1832to1870.nsf/vwMainBackground?OpenView&Count=100). It retrieves whole years, the membership list, preface and foreword. Prefer these parliamentary transcriptions for handwriting. Four members took the oath at the first meeting on 7 February 1832. Roe took it on 9 June.

The second form reads the Hansard calendar. Set the last argument before the directory to the final date you need. Run a year at a time to bound retries. The earliest indexed Council debate is 5 December 1870. The Assembly begins in the calendar on 20 January 1891. The 1890 calendar was empty on review. An empty calendar or a failed file produces a nonzero exit. Reruns reuse downloaded documents. Remove a corrupt or superseded cached file before retrying.

The same calendar rules as the daily loader exclude multi-day Assembly estimates supplements and select the published XML on 23 May 2024. Entirely blank OCR results fail and can be retried.

Re-run extraction on cached PDFs to check for a final scanned page. When a PDF needs OCR, the extractor moves any previous parsed XML to a checksum-named `.superseded` file before transcription.

Each chamber day has a source URL, format and SHA-256 in `source.json`. The script retains the original XML or PDF. A PDF accepted by the existing parser also has `parsed.xml`. Failed PDF validation or forced OCR produces page-separated `ocr.txt` for comparison with the original. A failed header can indicate the wrong chamber or date. Use the recorded format from the latest successful extraction and inspect all OCR, including empty pages and names. Keep historical OCR outside the scheduled import.

## Membership evidence

Start with the [Parliamentary Handbook](https://www.parliament.wa.gov.au/WebCMS/webcms.nsf/resources/file-parliamentary-handbook/%24file/Parliamentary%20Handbook%2026th%20Edition.pdf), [Biographical Register](https://www.parliament.wa.gov.au/Parliament/Library/MPHistoricalData.nsf/ScreenMemberBios) and the minutes. Review local identifiers against office, name and tenure, especially for acting appointments and people with identical names. Blank party fields include service before organised parties. The PR lists approximate boundaries. Verify dates against the cited records before using them to resolve a disputed attribution.

An oath row requires a named member or a documented group ceremony with a known roll. Remove absentees and seats awaiting returns. A speech or vote immediately after a ceremony cannot establish attendance by itself.
