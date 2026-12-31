# Northern Territory Assembly documents

The Legislative Assembly's [Previous Assemblies page](https://parliament.nt.gov.au/members/previous-assemblies)
links to the former ministry and shadow ministry PDFs. Some PDFs cover several assemblies: follow every link rather
than expecting one file per assembly. The page also links to a **Members Suspended** spreadsheet; it is an XLSX,
not a PDF.

## Debates

Northern Territory debates are available through Territory Stories, separately from the Parliament's members and
ministry documents:

- [15th Assembly (2024 onwards)](https://territorystories.nt.gov.au/?collection=15th%20assembly%202024%20-)

Run from the parser checkout:

```sh
bundle exec ./fetch-nt-pdfs.rb
```

This script doesn't need a browser or Copilot. It saves into `orig/nt_pdfs` under the configured `xml_path`, or under
`PATH` with `--output-dir=PATH`. It downloads the entire collection, including daily debates, drafts, indexes and
minutes of proceedings. On 13 December 2026 it listed 168 PDFs.
Use `--collection='NAME'` for another Territory Stories collection and `--delay=SECONDS` to change the default
half-second pause between requests.

The script uses Territory Stories' own `/api/search` and `/api/full_record` endpoints and the PDF download paths
they provide. It checks that the listing is complete, checks each record's licence, and rejects non-PDF responses.
Rerunning it checks the current records, adds new files and downloads replacements when the source metadata changes.
It retains files removed from the collection; `manifest.json` describes the last successful run.

Each PDF uses its numeric handle as the filename, with matching `.json` source metadata and `.citation.txt`
attribution, licence and source links. Titles in the metadata and manifest identify drafts and indexes. Keep these
sidecars with the PDFs and carry their attribution and licence links into any parsed or published output.
`collection.json` saves the original listing, `manifest.json` includes download URLs and SHA-256 checksums, and
`LICENSE-CC-BY-4.0.txt` saves the licence terms.

The citations follow the Territory Stories acknowledgement format, which the site says may need modification.
The script preserves the original metadata rather than treating a generated citation as authoritative. Some records
name CC BY 4.0 but omit its URL; the citation identifies when it supplies the canonical URL from that explicit label.
The script stops for review if a record does not specify CC BY 4.0. Indicate changes when publishing adapted material and check
the site's [copyright and cultural protocols](https://lant.nt.gov.au/copyright-and-northern-territory-library-content).

## Downloading

Open the page in a browser and save each PDF link into a folder, along with the Members Suspended spreadsheet if it is
accessible. Keep the original filenames. Check each link was saved and that the PDFs open; do not treat an error page
as a document.

The downloads can also be automated with Copilot using the shared browser page:

1. Open the Previous Assemblies page in the browser and share it with Copilot. Ask it to download every linked
   ministry and shadow ministry PDF and the Members Suspended spreadsheet into a specified local folder.
2. The browser can fetch the linked documents from the page. If its download facility cannot save files locally,
   Copilot can use a temporary receiver bound to `127.0.0.1` and transfer the browser-fetched bytes to it. Restrict
   the receiver to the Parliament page's origin and the chosen folder, validate filenames and PDF/XLSX signatures,
   do not overwrite existing files, and stop the receiver when finished.
3. Compare saved files with the page's links and report any failed downloads. Do not copy a login or error page
   into the folder as if it were the requested document.

Direct command-line requests may receive a Cloudflare challenge, so a fully unattended downloader is not reliable.
On 13 December 2026 the browser-assisted method saved all 16 linked PDFs, but the Members Suspended XLSX returned
HTTP 403 and a Squiz Matrix permission/login page even in the browser. If that still happens, obtain access or
contact the Legislative Assembly rather than assuming the spreadsheet was downloaded.

## Members workbook

The page's "Members First to Fifteenth Assemblies (1974 to Current)" link is an Excel workbook, not a PDF (it was a
PDF up to the 14th Assembly). `build-nt-members.rb` reads it into `data/nt`.

- One sheet per Assembly. Row 4 gives the Assembly's dates ("Fifth Assembly: Elected on 7 March 1987 until 27 October
  1990"). Below a header row are the columns Member, Electorate Division, From, To, Party Affiliation and Remarks, and
  a party key in column H.
- Dates are Excel day numbers (45528 is 24 August 2024). An Assembly's last rows end on election day, the same day the
  next Assembly's rows start.
- A row with no member carries more of the row above: a second date, the rest of a remark, or a division's note such as
  "(Formerly Millner)".
- Party changes within an Assembly are shown as "ALP / IND / TA", with the dates, if any, only in the remarks. The
  builder keeps the first party and lists the person in `review.csv`.
- No one has an id. People are matched across Assemblies by last name, and first names with the same initial
  ("Terrance" and "Terence" Mills) or a name in brackets that is the other's first name ("William (Bill) Carl Yan" and
  "Bill Yan"). Dawn and Delia Lawrie are different people.
- It is the only source found for changes during the 15th Assembly: Kat McNamara (Nightcliff, NT Greens) resigned 9
  February 2026, Edward Smelt from 23 March 2026, Yingiya Mark Guyula (Mulka) resigned 19 August 2026, Yiwarr McGrath
  from 16 September 2026.

Mistakes found in the workbook "as at 16 September" (year cut off in the file name), downloaded 13 December 2026:

- 13th Assembly: Robyn Lambley's remarks ("Joined Territory Alliance 18/3/20 ...") are on Lawrence Costa's row.
- 14th Assembly: Manuel Brown's To (23 August 2022) is before his From (21 March 2023).
- 14th Assembly: Michael Gunner's To is 27/7/2024, but his remark says he resigned on 27 July 2022, and Brent Potter
  held Fannie Bay from 30 July 2022.
- Several members' rows run past a by-election that replaced them (Wesley Lanhupuy in Arnhem, Shane Stone in Port
  Darwin, and others): `review.csv` lists every division held by two people at once.
- Some members leave mid-Assembly with no remark saying why (Marshall Perron on 29 May 1995, among others); their
  reason is left blank rather than guessed.

The suspended members spreadsheet is behind a login (see TODO.md).
