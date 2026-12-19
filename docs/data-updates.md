# Updating the data files

While speech parsing is automated, the parliamentary calendar and the people records (and their ministerial roles)
are updated by hand. This is a routine workflow, not an anomaly: every by-election, resignation, party change,
general election and ministerial reshuffle lands here as an edit to a CSV file in `data/`.

This guide describes each workflow and the file formats. The conventions are distilled from the ~90 data-update PRs
merged since 2018, and from the parser code that reads these files (`lib/people_csv_reader.rb`, `lib/name.rb`).

## The files

| File | One row per | Date format |
|---|---|---|
| `data/people.csv` | person | `d.m.yyyy` |
| `data/representatives.csv` | period of service (stint) in the House | `d.m.yyyy` |
| `data/senators.csv` | period of service (stint) in the Senate | `d.m.yyyy` |
| `data/ministers.csv` | person-portfolio period in the ministry | `dd/mm/yyyy` |
| `data/shadow-ministers.csv` | person-portfolio period in the shadow ministry | `dd/mm/yyyy` |
| `data/nsw/people.csv` | NSW member | |
| `data/nsw/members.csv` | period of service in a NSW chamber | `d.m.yyyy` |
| `data/vic/people.csv` | Victorian member | |
| `data/vic/members.csv` | period of service in a Victorian chamber | `d.m.yyyy` |
| `data/sa/people.csv` | South Australian member | |
| `data/sa/members.csv` | period of service in a South Australian chamber | `d.m.yyyy` |
| `data/wa/people.csv` | Western Australian member | |
| `data/wa/members.csv` | period of service in a Western Australian chamber | `d.m.yyyy` |
| `data/wa/sources.csv` | supplementary sources for a period of service | |
| `data/wa/review.csv` | Western Australian record or party history to check | |
| `data/person-links.csv` | state member who is also someone in another parliament | |

**The two date formats are different.** Members files use dots (`21.5.2022`); ministers files use slashes
(`13/05/2025`). Always use 4-digit years: the date parser accepts `14.2.18` silently and produces the year 18
(this bug reached the live site once).

Lines starting with `#` in the members files are comments, used to delimit election cohorts
(e.g. `# New reps from 2025 election`).

### data/people.csv

Columns: `person count, aph id, name, birthday, alt name` (plus extra unnamed alt-name columns).

- **person count** — the person's permanent identifier, *not* a count (see Gotchas in the README). Append new
  people at the bottom with the next sequential number. Gaps are tolerated (1030 was skipped historically) but never
  create one deliberately, and never reuse a skipped or removed number.
- **aph id** — the identifier assigned by aph.gov.au, found in the URL of the person's APH profile page, e.g.
  `https://www.aph.gov.au/Senators_and_Members/Parliamentarian?MPID=8GH` gives `8GH`. Older IDs are short
  alphanumerics; modern ones are 6-digit numbers.
- **name** — the person's preferred/common name, as Hansard uses it.
- **alt name** — full legal name(s) and any variants Hansard uses (e.g. `Sean Bell` with alt `Sean Frederick Bell`;
  `Raff Ciccone` with alt `Rafael Ciccone`). Add alt names retroactively when the parser fails to match a variant.

### data/representatives.csv and data/senators.csv

Columns: `member count, person count, name, Division, State/Territory, Date of election, Type of election,
Date ceased to be a Member, reason, Most recent party`.

- **member count** — the stint's permanent identifier. Append-only, next sequential number.
- **person count** — leave blank unless two people share a name; it is only read to disambiguate name matches
  against `people.csv` (`lib/people_csv_reader.rb`).
- **Division** — the electorate (House only; blank for senators, who get State/Territory instead).
- **Date of election / Type of election** — when and how the stint began. A blank type means general election;
  otherwise: `by_election`, `section_15` (Senate casual vacancy), `changed_party`, and rarer ones such as
  `declared_elected`, `recount`, `high_court`.
- **Date ceased to be a Member / reason** — how the stint ended. A blank end date means still serving. Reasons in
  use: `resigned`, `retired`, `defeated`, `died`, `changed_party`, `still_in_office`.
- **Most recent party** — an abbreviation mapped to a full party name in `lib/people_csv_reader.rb` (`ALP`, `LIB`,
  `NPA`, `GRN`, `PHON`, `IND`, ...). **A new party means a code change** — see below.

Presiding officers are modelled as pseudo-parties: when someone becomes Speaker, Deputy Speaker, President or
Deputy President of the Senate, close their party stint with reason `changed_party` and open a new stint with
"party" `SPK`, `CWM` (Chairman of Committees, i.e. Deputy Speaker), `PRES` or `DPRES` respectively — and reverse
it when they cease. (`ANTI-SOC` is a historical pseudo-party that also passes through.)

### data/ministers.csv and data/shadow-ministers.csv

Columns: `Name, From, To, Position`.

- **Name** must match the official ministry list formatting *including honorifics*: `The Hon Anthony Albanese MP`,
  `Senator the Hon Penny Wong`, `The Hon Dr Andrew Leigh MP`. The name parser accepts `The Hon` but **not** bare
  `Hon`, and post-nominals (`AM`, `CSC`, `KC`, ...) must be in the whitelist in `lib/name.rb` — an unknown one
  crashes the parse.
- One row per person per position: a person holding four portfolios gets four rows. "Positions" include roles like
  *Leader of the House*, *Manager of Opposition Business* and *Minister for X in the Senate*.
- A blank **To** date means they still hold the position.
- Row order doesn't matter to the parser. Convention: keep a person's rows together — add new rows adjacent to
  their existing block; there is no global ordering.

### data/nsw/people.csv and data/nsw/members.csv

New South Wales members, kept apart from the federal files. NSW Hansard prints the Parliament's own member id with
every speech, so these files link that id to a person and need no name matching. `parse-members.rb` does not read
them. Load them into twfy's database with `php artisan hansard:load-nsw-members ../openaustralia-parser/data/nsw`, run in
the twfy folder, and run it again after any edit. It checks both files first and saves nothing if a line is wrong,
naming the file and line.

The Parliament publishes spreadsheets of current and former members, ministers and office holders on its
[downloadable lists](https://www.parliament.nsw.gov.au/members-and-electorates/members-and-ministers/downloadable-lists)
page. Use them as the source for the party, dates and offices in these files. The page is behind a browser check, so
download the files by hand; the parser can't fetch them.

`data/nsw/people.csv` has one row per person. Columns: `nsw id, title, first name, last name`.

- **nsw id** - the number in `data-value` on the speaker's name in the saved Hansard (`MemberSpeech-H`). It never
  changes, so it is the key. twfy derives the person's id from it (3,000,000 plus the id), so there is no id of our
  own to allocate.
- **title, first name, last name** - as Hansard prints them, with the case fixed (`The Hon`, `Mr`, `Ms`, `Dr`). Split
  the name by hand where the last name has several words, such as `Di Pasqua`.

Hansard prints the Speaker and the President by office, not by name. `bundle exec ./fill-nsw-names.rb` fills each
blank name in both files from the Parliament's Hansard "by speaker" search, which gives the preferred first name, last
name and title for a member id. It never changes a name already there. Add `--dry-run` to see the names first.

`data/nsw/members.csv` has one row for each period of service, as the federal chamber files do. Columns: `member id,
nsw id, name, chamber, electorate, party, date of election, type of election, date ceased to be a member, reason`.

- **member id** - the row's permanent id in twfy's database, like the federal `member count`. It is 3,000,000 plus the
  NSW id times ten plus a digit from 1 to 9: 1 for a first period in the Assembly, 2 for a first period in the
  Council, and 3 to 9 for later periods, such as after a change of party. Never reuse one. twfy finds a person's rows
  by this range, so the load refuses an id outside it for the person.
- **nsw id** - links the row to a person in `people.csv`.
- **name** - the person's first and last name, written beside the id so the file can be read and checked by eye. The
  load stops, naming the line, if the name is not the one `people.csv` has for that id, which catches a mistyped id.
  Leave it blank only for someone `people.csv` has no name for.
- **chamber** - `Legislative Assembly` or `Legislative Council`.
- **electorate** - blank for the Council.
- **party** - the party, which the Hansard doesn't carry. It is filled in for everyone who sat in 1991 or later,
  including their earlier periods, as the Parliament's structured Hansard starts in September 1991 (the federal files
  cover their era the same way). Rows for people who left before 1991 are mostly blank.
  Current members' parties are as the Parliament's members list prints them. Former members' parties come from the
  [NSW Parliamentary Record](https://www.parliament.nsw.gov.au/members-and-electorates/members-and-ministers/nsw-parliamentary-record)
  and the members' profiles on the Parliament's site (compiled by `tools/nsw-members/`), checked against Wikipedia.
  A party that was renamed during a row, such as `National Party` to `The Nationals`, is the same party and takes the
  name it had at the end of the row, as in the federal files. A change of party closes the row with `changed_party`
  and starts a new one on the same day, dated from the Record, a member's profile or Wikipedia, never from an
  election day alone.
- **date of election, type of election** - when and how the period began. Dates are written `d.m.yyyy`. The type uses
  the values in twfy's `member` table (`general_election`, `by_election`, `changed_party`, ...). Unlike the federal
  files, a blank type means unknown, not a general election.
- **date ceased to be a member, reason** - how it ended (`resigned`, `retired`, `died`, `changed_party`, ...). A blank
  end date means still in the chamber.

A person can have several rows, but never two at once. The load refuses rows for one person that overlap. A period
ending on a date and the next one starting the same date is fine, and on that day Hansard speeches go to the later row.

For former members, adjacent terms in the same electorate may be combined. Where electorate dates leave gaps within
a chamber period, rows with a blank electorate record the chamber service without assigning a seat. Unknown party
affiliations are left blank. `data/nsw/former-members-review.csv` lists profiles not imported because their chamber
periods conflict or are missing, and imported profiles whose electorate histories were omitted. Check the linked
Parliament profile and resolve each entry before removing it.

A speech read out in the other chamber is printed under the original member's id, so a person's rows are for the
chamber they sit in, not wherever they were seen speaking.

### data/vic/people.csv and data/vic/members.csv

Members of the Parliament of Victoria, laid out as the NSW files are, with a `vic id` column in place of `nsw id`.
Load them into twfy's database with `php artisan hansard:load-state-members vic ../openaustralia-parser/data/vic`,
run in the twfy folder, or `make docker-load-vic-members`.

- **vic id** - the member's number on the Parliament's website. Its Hansard links every speaker to
  `/members/<vic id>`, and the same number names their photo in its members list. twfy derives the person's id from
  it (4,000,000 plus the id).
- **member id** - 4,000,000 plus the vic id times ten plus a digit from 1 to 9, as for NSW: 1 for a first period in
  the Assembly, 2 for a first period in the Council, 3 to 9 for later periods.

`fetch-vic-members.rb` builds both files from the Parliament's own pages (see the README). What it can and cannot
find:

- **Party** comes with dates on a current member's page, so their rows split where it changed. A former member's page
  gives one party with no dates, which goes on each of their rows. Split those by hand with `changed_party`.
- **Dates** come from each member's page, which lists every electorate they held with its dates. A former member's
  page notes that start dates after 1900 are election dates and earlier ones are when the member was sworn in. The
  type of election and reason are always blank. The pages often end a period on the day the next starts, and a few
  overlap, so each period ends the day before the next one starts.
- **House** is on a former member's page for each electorate, but a current member's page gives it only for their
  current one. The house of an earlier electorate comes from the former members' pages, which name the house of each
  electorate they list.
- **Titles** are written as the NSW files have them: "Hon." becomes `The Hon`, and dots are dropped (`The Hon Dr`).
- **Names** are split at the last word, keeping a "de" or "van" before it with the last name. Check names with
  several words in the last name by hand.
- **review.csv** lists the people it could not add: those with no photo in the members list, who have no number to
  be found (all former members), those whose page gave no electorate, and those with an earlier electorate whose house
  it could not find.

The Speaker and President speak under their own member number, so their rulings go to them once they are in the
files.

### data/sa/people.csv and data/sa/members.csv

Members of the Parliament of South Australia, laid out as the Victorian files are, with an `sa id` column. Load them
into twfy's database with `php artisan hansard:load-state-members sa ../openaustralia-parser/data/sa`, run in the
twfy folder, or `make docker-load-sa-members`.

- **sa id** - the member's number in the Parliament's members list (`pm_Id`). Its Hansard API names every speaker by
  the same number, and their page is `https://www.parliament.sa.gov.au/Search/Member?type=member&id=<sa id>`. twfy
  derives the person's id from it (5,000,000 plus the id).
- **member id** - 5,000,000 plus the sa id times ten plus a digit from 1 to 9, as for NSW: 1 for a first period in the
  House of Assembly, 2 for a first period in the Legislative Council, 3 to 9 for later periods.

`fetch-sa-members.rb` builds both files from the Parliament's own members list and pages (see the README). What it
can and cannot find:

- **Periods** come from the "Electoral History" on each member's page, which has a row for each district, house and
  party, with dates. A period that ends on the day the next starts ends the day before instead. Some pages end with a
  row that has no house and the reason the last period ended in its district column: it gives that period its reason
  and is left out. A row with no start date that ends with another row is a repeat, and is left out too.
- **Parties** are as the page names them, except "Unknown", which is left blank.
- **Reasons** come from the same rows, coded as twfy codes them: "Not Re-elected" is `general_election_standing`,
  "Changed Party" is `changed_party`, which also starts the next period, and so on (`REASONS` in
  `lib/sa_members_fetcher.rb`). Any other reason is left blank, which twfy reads as unknown.
- **Names** are the list's first and last names, with "Hon" written `The Hon` and honours such as "AM" or "KC" left off
  the last name.
- **review.csv** lists the people it could not add: those whose page has no electoral history, a period with no start
  date, a period in neither chamber, or more than nine periods.

### data/wa/people.csv, data/wa/members.csv and data/wa/review.csv

Keep verified oaths and affirmations in `swearing-in.csv`, separately from the service dates used by
the loader. Each row gives the ceremony date (`d.m.yyyy`), chamber, space-separated member ids from
`members.csv` and a parliamentary source. A returning member can appear several times under one id.
Include only people covered by the record, excluding absentees. A missing entry means the date has
yet to be verified. Never infer a date from the sitting calendar alone.

Run `bundle exec ./fetch-wa-members.rb --cache-dir=tmp/wa-refresh tmp/wa-output` with Chrome or Chromium installed.
Use a new cache folder for each update. Reuse the same folder to resume an interrupted download.
Compare the three files with `data/wa/` and merge individual changes. The exporter refuses to overwrite
a directory containing `sources.csv`. Keep the reviewed service periods, original ids and sources.
In particular Percy Ferguson's second seat is outside the register's list of service periods, and
Patrick Lynch's retirement year refers to federal service. Use the dated state service in their biographies.

- **wa id** comes from the [Biographical Register](https://www.parliament.wa.gov.au/Parliament/Library/MPHistoricalData.nsf/ScreenMemberBios).
  Its `viewMemberFMID` list supplies the FileMaker member number and name. Each biography gives the service history.
  The [Assembly](https://www.parliament.wa.gov.au/parliament/memblist.nsf/WebCurrentMembLA) and
  [Council](https://www.parliament.wa.gov.au/parliament/memblist.nsf/WebCurrentMembLC) lists give current names, seats and parties.
  Their profile pages link back to the register.
- **person id** is 8,000,000 plus the wa id unless `data/person-links.csv` links the person to another parliament.
  Check candidates with `bundle exec ./find-state-duplicates.rb --state=wa`.
- **member id** is 8,000,000 plus the wa id plus a digit. The register numbers end in zero and can have six digits.
  Use 1 for the first Assembly period, 2 for the first Council period and 3 to 9 for later periods in either house.
  For example, WA id 500010 has member id 8500012 for its first Council period.
- **Dates** describe service. For a Council election the term can start months after polling day.
  The statewide Council replaced the regions on 22 May 2025. A change of house, seat or party starts a new period.
- **review.csv** gives the name, source URL and reason. A party-only review keeps
  the dated service with the party blank. Other entries stay out of both import files, including duplicate ids,
  incomplete dates and conflicting Assembly seat histories. twfy reads only `people.csv` and `members.csv`.
- **sources.csv** records supplementary evidence by member id. The register supplies the identity.
  Where its history is incomplete, check the linked Wikipedia biography or term list, including notes
  on defections, recounts and vacancies. Match the chamber, seat and dates as well as the surname.
  Keep the original member id on the first part of a split period. New periods use unused digits.
  Compare each new register export against these rows before importing. A blank historical party is
  unknown or undated and must never be treated as Independent.
- **Party coverage** includes every period in either house that overlaps 1 January 1970 or later.
  Include members elected earlier, such as Earl Douglas (Doug) Cash, MLA for Mirrabooka from 1968 to 1971.
  His register entry (740) lacks a usable service period. Keep his manually sourced row on refresh.
- Keep the register's explicit party changes on refresh. Walter McPharlin joined the National Party
  on 3 November 1978 and Sam Piantadosi became Independent on 21 April 1996. See the biographies
  linked in `sources.csv`. The Council lists in the 1977, 1978 and 1979 Parliamentary Digests place
  Thomas McNeil in National Country, then Independent, then National Party.
  Preserve the Independent period (8501734) before the existing Nationals WA period (8501733).
- For disputed party changes, check the Speaker's or Council President's statement about the
  member's recorded affiliation. Use any explicit effective date, otherwise use the date of the
  formal acknowledgement. Cite the statement and note any conflicting evidence. For example,
  the [Speaker acknowledged Dadour's Independent status on 13 October 1983](https://www.parliament.wa.gov.au/hansard/daily/lh/1983-10-13/pdf/download#page=69)
  after his suspension on 12 October. The register gives 1984.
- Preserve Hendy Cowan's Independent period (8000996) in Merredin. The Speaker's
  [23 August ruling](https://www.parliament.wa.gov.au/hansard/daily/lh/1978-08-23/pdf/download#page=1) gives
  28 August 1978 as his effective resignation from National Country and directs the Assembly to
  record him as Independent. The [12 October statement](https://www.parliament.wa.gov.au/hansard/daily/lh/1978-10-12/pdf/download#page=1)
  records the National Party designation. These dates track the Assembly's records.
- The same rulings cover Matt Stephens in Stirling. Use the Speaker's 23 August 1978 designation
  for the start of his Independent period (8005005). The Speaker did not give the date of Stephens's
  resignation letter. The Assembly recorded him as National Party on 12 October 1978.
- The 1988 Council list and the 15 December farewell identify Sandy Lewis as Liberal.
  Keep his final period (8002964) through 21 May 1989. Leave the withdrawn id 8002965 unused.
- Retain the official term start even if an oath was taken later. For example, check the
  [Council terms](https://www.parliament.wa.gov.au/WebCMS/WebCMS.nsf/resources/file-mlc-list/%24file/MLC%20List%205%20September%202025.pdf)
  separately from the proceedings. Multi-day volumes and later reports can give earlier ceremony dates.
- Check the parliamentary affiliation when a resignation and admission fall on different dates.
  The Council's 2007–08 annual report dates Shelley Archer's Independent service to 21 November,
  after the 15 November announcement.
- Keep 27 July 2000 for Tom Helm's move to Independent. The register's party field gives
  27 June, but the electoral history and end of his shadow ministry both give 27 July.
  [Helm's June speech](https://www.parliament.wa.gov.au/hansard/daily/uh/2000-06-29/pdf/download#page=34) and
  [August confirmation](https://www.parliament.wa.gov.au/hansard/daily/uh/2000-08-16/pdf/download#page=35) support that sequence.
- **Entry and departure reasons** follow the individual terms in the
  [WA Parliamentary Handbook, 26th edition](https://www.parliament.wa.gov.au/WebCMS/webcms.nsf/resources/file-parliamentary-handbook/%24file/Parliamentary%20Handbook%2026th%20Edition.pdf)
  and the register. Check the election tables on pages 404–405, including northern districts and
  periodic Council elections. Check asterisks on Council entries. One marks a by-election and two
  mark a recount. Leave recounts and administrative boundary changes blank where the loader has
  no matching reason. An explicit appointment to a new province uses `appointed`.
  Use `general_election_standing` for a recorded defeat, `retired` for retirement and
  `general_election` when only the election boundary is established.
- Document uncertain dates and their supporting evidence in the pull request. When correcting
  a party change, end the preceding period on the previous day and update `sources.csv`.
- **Country Party history** records the organisation to which a member belonged. National Alliance
  was the electoral alliance with the DLP in 1974. Keep the Country Party label for its members until
  the WA organisation became National Country on [28 July 1974](https://www.page.org.au/wp-content/uploads/2017/07/History-Brochure-September-2006.pdf#page=6).
  This dates the state name change, not individual defections. The federal change came in 1975.
  Some term lists apply a single label to the entire term and Gayfer's biography gives 1975.
  The breakaway party formed in 1978 uses the existing Nationals WA label. The organisations reunited in
  October 1984, but the parliamentary National Country Party dissolved on 29 January 1985.
  Crane, Jones and Old joined the Liberals that day and Gayfer joined the Nationals.
- **Conflicting dates** include John Bowler's departure from Labor. Use 27 February 2007 from the
  Carpenter Ministry chronology. The 2006 date in the Assembly list predates his service as a Labor
  minister later that year.
- **Current membership** follows Parliament when secondary sources lag. For example, Jonathan Huston
  is listed as Independent from 25 June 2026. Ben Dawkins and Austin Letts Trump share WA id 100060.
  Keep former names available to match debates without creating a second person.
- **Corrections made by hand**, to carry over when the files are made again: Robin Chapple (100380), Rick Mazza
  (100450) and Charles Smith (100490), whose entries give no period the fetcher can read; Adele Farina (100420),
  whose entry ends her term on 22 May 2021 instead of 21 May; and Paul Brown (100540), whose entry ends his term on
  22 May 2017 although it says he resigned on 6 February 2017.

In twfy run `php artisan hansard:load-state-members wa ../openaustralia-parser/data/wa` or `make docker-load-wa-members`.

### data/person-links.csv

Marks people in different parliaments as the same person: a state member who was also federal, or who moved from one
state to another. One row per state member who is linked. Columns: `person id, state, state id, name`.

- **person id** - the id the person keeps on the site (`member.person_id`), which is the id of the person they are
  linked to. For someone who was ever federal, that is `10000` plus their `person count` in `data/people.csv`, so
  `person count` 555 is `10555`. For someone who only sat in states, pick the first state's own id, such as `3002085`
  (3,000,000 plus the NSW id), and give each later state's row that same id. Pick it once and never change it.
- **state** - the state, `NSW`, `VIC`, `SA` or `WA`.
- **state id** - the person's id in that state's own files, such as the `nsw id` in `data/nsw/people.csv`.
- **name** - the person's name, so the file can be checked by eye. For NSW it must match `people.csv`.

Federal members need no row, because their id is already the one in **person id**. Load the state's members again
after changing this file (`hansard:load-nsw-members`, or `hansard:load-state-members vic`), which re-points their rows.

The spec in `spec/lib/person_links_spec.rb` fails if a row names a person who is missing from the files, points at an
id that no federal or state person has, has the wrong name, or lists a state person twice.

Workflows, as for the federal files:
- **Someone leaves:** fill in the end date and reason on their last row.
- **Someone changes party, or becomes Speaker or President:** fill in the end date on their current row with reason
  `changed_party`, and add a new row starting the same date with type of election `changed_party` and the new party.
- **Someone enters (a by-election, or a vacancy filled):** add them to `people.csv` if they are new, and a new row to
  `members.csv` with the type `by_election`, or whatever applies, and the next member id.

The first rows came from the speakers in the Hansard saved so far, so a member who has not spoken yet is missing.
Two ids, 23 (the Speaker) and 133 (the President), only ever appear labelled by office, so their names are blank. A
person with no last name is not loaded, and the command says who was left out.
Link someone to their federal record later with a column here, not by adding them to the federal files.

## Workflows

### Someone leaves parliament

Fill in the end date and reason on their existing row in `data/representatives.csv` or `data/senators.csv`. That's
the whole change. If they were a minister, also close their rows in the ministers file (usually as part of the
consequent reshuffle).

### Someone enters parliament (by-election, Senate casual vacancy)

Two records:

1. A new person row at the bottom of `data/people.csv` (next `person count`, their `aph id`, name, birthday,
   alt names).
2. A new stint row at the bottom of the chamber file with `Type of election` set to `by_election` or `section_15`.

Make both edits in the same PR so the data can't land half-applied.

### Someone changes party (or becomes Speaker/President)

In the chamber file: fill the end date on their current stint with reason `changed_party`, and append a new stint
starting the same date with `Type of election` `changed_party` and the new party (or pseudo-party — see above).

### General election

Lots of the above at once, plus a hard ordering constraint: the files are parsed as people → members → ministers,
and each layer must name-match against the previous one. Land the changes in this order:

1. `data/people.csv` — all new entrants
2. `data/representatives.csv` and `data/senators.csv` — closed and new stints
3. `data/ministers.csv` / `data/shadow-ministers.csv` — the new ministry, once sworn in

A ministry PR that names people whose election results haven't been merged yet cannot parse.

### Ministerial reshuffle

The authoritative sources are the *Ministerial Arrangements* / *Shadow Ministerial Arrangements* documents tabled
in parliament (findable in Hansard via ParlInfo), the PM&C ministry list, and the APH shadow ministry list.
Reconcile the relevant CSV against the new list: fill `To` dates (the reshuffle date) on every position that
changed hands or was abolished, and add new rows starting that date. Note the official lists sometimes lag
reality by days — it's fine to wait for them.

### Updating recess and sitting dates in the calendar

The calendar on OpenAustralia.org is driven by `recess.php` in the
[web application's repository](https://github.com/openaustralia/twfy/) (`www/includes/easyparliament/recess.php`),
not by this repo. Specify the date ranges parliament is in *recess* — i.e. NOT sitting. This is unintuitive and
easy to get the wrong way around, so take care. Check by viewing the calendar page for that year on a development
copy: non-sitting dates should be grey and say "recess" on hover.

## When a data update needs a code change

- **New party**: add the abbreviation → full-name mapping to `parse_party` in `lib/people_csv_reader.rb`. An
  unmapped abbreviation raises `Unrecognised party` when the files are parsed.
- **New post-nominal honour** (e.g. someone with `CSC` joins the ministry list): add it to `valid_post_titles` in
  `lib/name.rb`, or the parse crashes with `Can't find <name>`.

## Checking your changes

Required before opening a PR touching these files:

```
bundle exec ./parse-members.rb --no-load
```

This parses all five CSV files and generates the members XML without writing to the database — it catches
unmatchable names, bad dates, unknown parties and honorific problems. If you've touched postcode data, also run
`bundle exec ./postcodes.rb --no-load`.

Optionally, run the test suite (`bundle exec rake`) for extra assurance, and if you have a local development copy
of OpenAustralia.org, run `./parse-members.rb` without flags and check the changes loaded correctly.

## PR conventions

- One PR per event (a by-election, a resignation, a reshuffle), touching whichever files that event requires.
- Cite your sources in the PR description: the APH profile page, the tabled Ministerial Arrangements document,
  the PM&C ministry list, or a news report.
- Respect the general-election ordering above across PRs.
- After a PR merges here, the umbrella repository's (`openaustralia/openaustralia`) submodule pointer must be
  bumped before production picks the change up.

## Pitfalls

- `d.m.yyyy` in members files vs `dd/mm/yyyy` in ministers files; 2-digit years parse silently as the literal
  year (`18`, not `2018`).
- `Hon` without `The` is rejected by the name parser.
- Regenerating the members XML can renumber ministerial-office (`moffice`) IDs consumed downstream; ministry
  changes are riskier than member changes and historically get an extra verification pass before deployment.
- A closed PR doesn't mean rejected — maintainers sometimes commit the same change directly.
- The most common production failure ("Couldn't figure out who X is in division") is fixed by adding the missing
  person or alt name using the workflows above, then re-running the parser for the missing days (see "Failures"
  in the README).
