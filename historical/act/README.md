# Early ACT representation

These files support manual historical research. The bodies advised or administered the Territory before self-government. The earliest committee here was appointed in January 1921. Local electoral returns start with the Third Commissioner in 1929. The self-governing Legislative Assembly first sat on 11 May 1989. Keep the earlier bodies separate from that chamber, federal members and the daily importer.

## Recover a Gazette page

Use Ruby with CSV, curl and Poppler. Forced OCR also needs Tesseract with English data. From this directory, choose an output folder outside the repository.

```sh
ruby extract_act_gazettes.rb "$HOME/act-returns" 1929 1959 1982
ruby extract_act_gazettes.rb "$HOME/act-returns" 1959 --ocr
```

Omit the years for all [listed pages](gazettes.csv). The script checks cached page counts with `pdfinfo`, downloads missing or invalid issues, extracts the indicated PDF page and runs OCR if the text layer is empty. A failed page leaves any previous transcription intact. Other pages still run and the command exits nonzero. Forced OCR writes a separate text file. Review both versions against the page image. OCR misreads letters even in surnames, and the text layer often mixes adjacent columns. Watch for separate hospital board elections on the same page. The manifest uses one-based PDF pages, which can differ from printed page numbers and Gazette issue numbers. The two poll notices give scheduled dates only.

## Reading the records

- [Precursors](precursors.csv) identifies six people on the Federal Capital Advisory Committee, three original Federal Capital Commissioners appointed before the Commission began operating on 1 January 1925 and two elected Third Commissioners. The notices dated 4 February and 22 April 1929 identify James Frederick William Watson and Robert Mandeville Alcorn. [Watson resigned within six weeks](https://adb.anu.edu.au/biography/watson-james-frederick-fred-9001). The Commission was abolished on 1 May 1930. This is a partial list of officeholders. Marker dates describe specific events.
- [Advisory Council](advisory-council.csv) covers 19 Councils, 41 people and 100 records. These include 89 election wins and 11 appointments to elected seats, including two seats added in September 1952. Lewis Nott resigned and returned by appointment in the tenth Council. Months follow the [Libraries ACT roster](https://www.library.act.gov.au/find/history/frequentlyaskedquestions/personal_stories/act_advisory_council%2C_1930-1974/elected_members%2C_act_advisory_council%2C_1930-1974). Boundary months can occur in two successive terms. Avoid assigning a day from the polling date. The last meeting was on 9 September 1974.
- [Council offices](council-offices.csv) contains 35 chair and deputy chair records. Nine distinct appointed members appear in this file. Their office dates only establish service during those intervals. Other departmental representatives are outside this roster.
- [Advisory assemblies](advisory-assemblies.csv) covers the 1974 Legislative Assembly and both Houses of Assembly. There are 39 people and 61 mandates. Each of the three election returns identifies nine winners for Fraser and nine for Canberra. The seven additional records are replacements. Each result marker is the official announcement date. Last meetings or the closing date of the published business record are observational bounds on activity. Only 30 June 1986 is explicitly identified here as the expiry of the final House. Year-only and month-only values preserve source precision.
- The assembly records use short names for continuity. Party sequences and replacements use the supplementary rosters linked in each row. A slash shows a change within that term. The first supplementary roster labels the body 1975–79, but the [1974 return](https://www.legislation.gov.au/files/gazettes/historic/1974/1974GN84.pdf#page=75) and [ArchivesACT chronology](https://www.archives.act.gov.au/__data/assets/pdf_file/0009/562581/Functional_history_CMD.pdf#page=11) establish 1974. Six names link to earlier elected councillors and five to the later ACT people file. These links do not confer continuity of office.

## Decisions to check against the original records

- The [1957 Poll notice](https://www.legislation.gov.au/files/gazettes/historic/1957/1957GN46.pdf#page=7) calls for six members. The [annual index](https://www.legislation.gov.au/files/gazettes/historic/1957/1957Index.pdf) points to printed page 3013, but the available issue 53 scan jumps from 3011 to 3020. The six names rely on Libraries ACT.
- The [1959 return](https://www.legislation.gov.au/files/gazettes/historic/1959/1959GN60.pdf#page=9) includes Patrick Donnelly. Libraries ACT omits him. His affiliation is unknown and his September 1961 endpoint assumes full service. The return distinguishes him from Clement Augustine Donnelly on the Hospital Board. The [1970 return](https://www.legislation.gov.au/files/gazettes/historic/1970/1970GN83.pdf#page=15) includes Frederick James McCauley, while the library lists Pead twice. McCauley’s Labor affiliation follows his [biographical account](https://www.fwc.gov.au/documents/sites/awardsmodernfouryr/am201739-docker-attachment-a.pdf#page=20).
- The returns support Wilfred Ignatius Byrne, Philip Denny Day, Albert George Martin and Roy Raymond O’Keeffe. The library uses shorter or differing names. The 1957 Campbell entry follows the order of names in the 1959 return. Pead’s later Progress designation follows Libraries ACT, though the [secondary account](https://en.wikipedia.org/wiki/Members_of_the_Australian_Capital_Territory_Advisory_Council) describes him as Independent from 1967.
- The [chairs list](https://www.library.act.gov.au/find/history/frequentlyaskedquestions/personal_stories/act_advisory_council%2C_1930-1974/chairs%2C_act_advisory_council%2C_1930-1974) puts Goodwin’s end before his start and Nott’s start during another chair’s tenure. Those two dates remain blank. A 1941 handover is plausible but unverified.
- The [1982 return](https://www.legislation.gov.au/files/gazettes/historic/1982/1982GN26.pdf#page=70) places Robyn Walmsley in Fraser. Rosemary Follett’s Fraser division is inferred from replacing her, in conflict with the supplementary roster. Kevin Gill’s Canberra division likewise follows Maurene Horder. The exact 1985 handover dates need the appointment records. Trevor Kaine’s first departure uses the August 1977 resignation in the supplementary note over the inconsistent year in the table.

## Earlier proceedings

The [National Archives guide](https://www.naa.gov.au/sites/default/files/2020-02/research-guide-government-records-act.pdf) identifies these series at ArchivesACT. They are finding aids. Gazette text cannot verify a speech, vote or oath.

| Period | Records |
|---|---|
| 1930–74 | A4854 Advisory Council minutes, A7132 information cards from 1960 |
| 1974–79 | A7128 minutes, A9058 proof Hansard from 1974 |
| 1979–82 | A7129 minutes, A7003 master Hansard |
| 1982–86 | A7130 minutes, A7002 master Hansard |
| 1974–89 | A7188 member information cards |

National Archives series A6180, item 2/7/79/16, concerns the 1979 swearing-in. No dates have been inferred from those catalogue entries. Obtain the actual volumes before transcribing debates or linking individual oaths.

## Assembly debates from 1989

From the parser root, run the existing date-range fetcher directly. Use a dedicated working directory. This writes files locally and never calls the loader.

```sh
bundle exec ruby fetch-act.rb --output-dir="$HOME/act-debates" 1989-05-11 1989-12-31
```

Set the second date to the last day required, or run a year at a time. It selects the final PDF where available and records proof status. Check the output for unmatched speakers. The original PDFs are under `orig/act_pdfs` and each successful day has an XML file and source metadata under `orig/act_legislative_assembly_debates`. A repeated run uses the saved PDFs. This index starts with the self-governing Assembly. It cannot retrieve the earlier archive series listed above.
