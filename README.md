# The OpenAustralia Hansard Parser

Parses Hansard data from the Australian Parliament.

Included as the Parser component for OpenAustralia.org using git submodule. After a change merges here, the
submodule pointer in the umbrella [openaustralia repository](https://github.com/openaustralia/openaustralia) needs
bumping before production picks it up.

## INSTALL

See for installation instructions https://openaustralia.github.io/openaustralia/install-parser.html

### Minimal for development purely within this project

#### TWFY or openaustralia repo

You need to clone the TWFY repo for database schema and test setup:

```bash
cd ..
git clone git@github.com:openaustralia/twfy.git
```

Alternatively, you can clone the openaustralia repo with submodules:

```bash
cd ..
git clone git@github.com:openaustralia/openaustralia.git
cd openaustralia
git submodule init
git submodule update
```

This gives access to the DB schema needed for tests, and if you want to test the php and perl scripts from the other repos, those as well.

#### Local database

Use Docker to run MySQL 8.4 for testing:

```bash
make services-up  # Start MySQL in the background, once it's ready
```

If port 3306 is already in use, or you run more than one worktree at once, see
[Port clashes](AGENTS.md#port-clashes) in AGENTS.md.

The test configuration uses `root`/`root` credentials and `openaustralia_test` database automatically. The database schema is automatically loaded from `../twfy/db/schema.sql` when tests run.

#### If the app won't start

Startup fails loudly on purpose, so a broken setup gets noticed instead of hiding behind a container that looks fine.
If setup fails, or takes longer than `START_LIMIT` (5 minutes here, set in `.devcontainer/compose.yaml`), the `app`
container stops, `make up` reports the failure, and the dev container shows an error instead of opening.

To fix it:

1. `make status` shows which container stopped, and `make logs SERVICE=app` shows why.
2. `make shell` opens a shell in a fresh `app` container even when it has stopped, so you can rerun the setup by hand
   and fix the problem.
3. `make up`, or reopen the dev container, to start again.

On a slow machine, a longer limit can go in `.env`, for example `START_LIMIT=20m`.

#### Setup this (openaustralia-parser) repo

Install [mise](https://mise.jdx.dev) (preferred) or rbenv, plus the Ubuntu packages the gems need (see
`.devcontainer/Dockerfile`), then:

```bash
make setup # Ruby from .ruby-version, gems, configuration.yml and ../rblib, and starts MySQL
```

Edit `configuration.yml` as needed.

* Uncomment the development options so you dont need to configure twfy and have a working php

## USAGE by open australia

Called from the OpenAustralia.org web application (twfy - another git submodule AKA They Work For You):

* 1:37am daily — dailyupdate (staging + production)
  * `bundle exec parse-member-links.rb`
* 9:05am Mon-Fri — morningupdate (staging + production) — this is the one that calls parse-speeches.rb
  * `bundle exec parse-speeches.rb previous-working-day`
  * twfy's `scripts/stateupdate` loads reviewed member files and runs `sync-state.rb` for each enabled
    debate source. It compares the whole supported listing with the database by chamber and date.
  * `bundle exec sitemap.rb`
* These do not appear to call the parser
  * 4:23am Sunday — weeklyupdate (staging + production)
  * 10:00am Mon-Fri — alertmailer (staging + production)

### Updating a state by hand

On the server, `make update-<state>` does every step for `nsw`, `vic`, `sa`, `wa`, `act` or `nt`: it loads the state's
members, then fetches, parses and loads the days that are missing from the database or have changed. It runs twfy's
`scripts/stateupdate`, so it needs twfy beside this checkout, with its database settings in `conf/general`.

```sh
make update-vic DRY_RUN=1                       # list the days, and change nothing
make update-vic                                 # the newest 20 chamber days
make update-vic FROM=2026-09-01 TO=2026-09-30   # every one in the range
make update-vic FROM=2026-09-01                 # every one since
```

A day this has already loaded is skipped unless it has changed, even when it is in the range. A day loaded some other
way is loaded once more. `LIMIT=5` sets how many chamber days to do,
and `LIMIT=0` does them all. Search results include the new days after the next `morningupdate`.

## Dependencies

* `#{web_root}/rblib/config.rb` - required by `lib/configuration.rb`
  * clone from `https://github.com/openaustralia/rblib/`
  * `#{web_root}/twfy/conf/general` - used by MySociety::Config.set_file (can override in configuration.yml)
* `#{conf.web_root}/twfy/bin/run scripts/xml2db.pl` - called by `parse-speeches.rb`
* `#{conf.web_root}/twfy/bin/run scripts/xml2db.pl` (perl) - called by `parse-members.rb` (Use `--no-load` to skip)
* `#{conf.web_root}/twfy/bin/run scripts/mpinfoin.pl` (perl) - called by `parse-member-links.rb`

## USAGE for Developers

See [How to Install](https://openaustralia.github.io/openaustralia/install-parser.html) for detailed instructions

```shell
# create members information
bundle exec ./parse-members.rb --no-load

# to download images
mkdir -p ../openaustralia/twfy/www/docs/images/mpsXL
# export DEBUG=1 # to enable debugging output for request throttling
bundle exec ./member-images.rb
# 3 images per person in ../openaustralia/twfy/www/docs/images/{mps,mpsL,mpsXL}

# Stage original NSW member photos from a browser export (see below)
bundle exec ruby nsw-photos.rb --input=/path/to/nsw-photos.json --output-dir=/path/to/empty-directory

# Crontab runs:
bundle exec parse-member-links.rb
bundle exec parse-speeches.rb previous-working-day
bundle exec sitemap.rb

# Misc Utilities

# This splits and combines several large pdfs containing the Register of Members' Interests into one pdf per Senator/Member
# Unable to test without  data/register_of_interests/senate/2010_06.pdf and other pdfs being present
# (The pdfs do not exist on production or staging)
bundle exec ruby register-split.rb
```

### NSW member photos

The NSW Parliament listing may only be accessible in a browser. On its
[current members page](https://www.parliament.nsw.gov.au/members-and-electorates/members-and-ministers/all-members),
run this in the browser's developer console to save a JSON export. Check the
exported count against the page's result count; the request is limited to 200.

```javascript
(async () => {
  const response = await fetch('?num_ranks=200');
  if (!response.ok) throw new Error(`Member listing: HTTP ${response.status}`);
  const doc = new DOMParser().parseFromString(await response.text(), 'text/html');
  const items = [...doc.querySelectorAll('img[alt="Photo of member"]')].map(img => {
    const link = img.closest('a');
    const target = new URL(new URL(link.href).searchParams.get('url'));
    return { id: target.searchParams.get('memberId'), name: link.querySelector('h2').textContent.trim(), src: img.getAttribute('src') };
  });
  if (!items.length) throw new Error('No member photos found');
  const url = URL.createObjectURL(new Blob([JSON.stringify(items)], { type: 'application/json' }));
  const link = document.createElement('a');
  link.href = url;
  link.download = 'nsw-photos.json';
  link.click();
  setTimeout(() => URL.revokeObjectURL(url), 1000);
  console.log(`Exported ${items.length} member photos`);
})();
```

Run `nsw-photos.rb` with that export and an existing empty output directory.
It validates but does not crop or resize the originals, and names them by
OpenAustralia person ID (including cross-parliament links). It also accepts
the saved output of a browser tool that returns the same JSON array.
The [NSW Parliament's conditions](https://www.parliament.nsw.gov.au/copyright)
require the notice “© State of New South Wales through the Parliament of New
South Wales” when using the images and permission to modify them. The output is
for staging, not automatic publication; ensure attribution and compliant
presentation before using the images on the site.

### Victorian Hansard and members

The Parliament of Victoria has no documented API. `fetch-vic.rb` reads the same JSON its own Hansard pages use
(`/api/search/debate`) and saves each sitting day's debate pages, gzipped, under `orig/vic_legislative_*_debates`.
Days before 19 December 2018 are only published as PDF, so they are counted and skipped.

```
bundle exec ./fetch-vic.rb 2026-09-01 2026-09-30
```

`fetch-vic-members.rb` builds `people.csv` and `members.csv` from the Parliament's members list and member pages into
a folder of its own, so the result can be compared with `data/vic` before copying anything over. Fetched pages are
kept in `tmp/vic-members`, so a second run is quick. See `docs/data-updates.md` for the files.

```
bundle exec ./fetch-vic-members.rb tmp/vic-data
```

In twfy, `make docker-load-vic-members` then `make docker-load-vic` load them into the dev database.

`vic-photos.rb` puts the photo from each `data/vic` person's profile page on the Parliament's site into twfy's images
folder (`FILEIMAGEPATH`), in the three sizes `member-images.rb` makes for federal members, named by their OpenAustralia
person id. A linked person's federal photo is kept, and, as for federal members, a photo already there in every size
isn't fetched again, so a rerun on the server only fetches the missing ones. Pass `--force` to fetch every photo again,
and `--output-dir` to write somewhere else.

```
bundle exec ./vic-photos.rb
```

### Western Australian Hansard

The Parliament of Western Australia publishes each chamber's sitting day as one XML file, from April 2021 on (earlier
days are PDFs only). Its whole site is behind the same kind of firewall as South Australia's, and sends the XML as a
download, so `fetch-wa.rb` opens a page in a headless Chrome to pass the firewall's check and asks for each file from
inside it. It saves the day, with the sitting calendar's entry for it, under `orig/wa_*_debates`. A day saved in its
final form is not fetched again unless you pass `--refetch`; one saved as a draft is fetched again until it is final.

```
bundle exec ./fetch-wa.rb 2026-11-01 2026-11-30
```

The scheduled update starts in 2021, preferring XML to full-day PDFs. Three Assembly links in
2021–23 are multi-day estimates supplements. On 23 May 2024 it uses the published XML in place of the supplement.
For a manual earlier run set STATE_FIRST_YEAR or use the offline archive option. Availability varies by
year. The [historical archive](https://www.parliament.wa.gov.au/hansard/hansard1870to1995.nsf/)
and the modern calendar are separate systems. An empty calendar does not establish that the house did not sit.
A December 2026 calendar check found 7,400 PDF-only Council days from 5 December 1870 and 7,695
PDF-only Assembly days from 20 January 1891. The 1890 calendar was empty. Both houses first listed XML
on 29 April 2021. The calendar still has PDF-only days in 2024. Fetch those at
`/hansard/daily/{houseCode}/{date}`. A listing does not guarantee readable text or accurate OCR.

```sh
DRY_RUN=1 ../twfy/scripts/stateupdate wa
STATE_BACKFILL_LIMIT=3 ../twfy/scripts/stateupdate wa
WA_OFFLINE=1 WA_ARCHIVE_DIR=/absolute/path/to/full-days ../twfy/scripts/stateupdate wa
```

Manual and scheduled WA downloads share the same lock under `state-imports/wa.lock`. If another update is running, retry after it finishes.
The first run rechecks older PDF receipts. For pages without text, Poppler’s `pdftoppm` must confirm a blank page. A visible scan requires manual OCR review.

For offline imports, save complete original sitting days as `YYYYMMDD_Council.pdf` or
`YYYYMMDD_Assembly.pdf`, one per chamber and date. Session filenames such as
`A38 S1 20100223 All.pdf` are also recognised. The directory can have subdirectories and mix older and newer PDFs,
including dates from April 2021 onwards. Omit `WA_OFFLINE` to supplement the live index. For each chamber
and date, the update prefers live XML, then a live full-day PDF, then a local PDF if the calendar has neither.
The update needs Poppler's `pdftotext` and `pdftoppm`. It keeps each PDF,
writes page headings, recognises named speeches and preserves unrecognised text without assigning it
to a speaker. Check scans and multi-column pages against the originals before publishing. Scans without
a usable text layer need OCR and review before import. Never substitute a single speech or a proof for a day.

In twfy, `make docker-load-wa-members` then `make docker-load-wa` load the members and Hansard into the dev database.

`wa-photos.rb` puts the photo each member's Biographical Register entry shows into twfy's images folder
(`FILEIMAGEPATH`), as `vic-photos.rb` does for Victoria, for each person in `data/wa`. It reads the entries
`fetch-wa-members.rb` kept in `tmp/wa-members` and fetches only those missing, a second apart. A linked person's
federal photo is kept, and a photo already there in every size isn't read again. Pass `--output-dir` to write
somewhere else.

```
bundle exec ./wa-photos.rb
```

### South Australian Hansard and members

The Parliament of South Australia publishes a [Hansard Public API](https://hansardsearch.parliament.sa.gov.au/docs/api/index.html),
but its firewall answers anything that can't run its JavaScript check with a 403. `fetch-sa.rb` therefore asks the API
through a headless Chrome, using the Ferrum gem, and saves each sitting day's table of contents and subjects, as XML,
under `orig/sa_*_debates`. It needs Chrome or Chromium installed; set `BROWSER_PATH` if Ferrum can't find it.

```
bundle exec ./fetch-sa.rb 2026-11-01 2026-11-30
```

The members list and pages are not behind that firewall. `fetch-sa-members.rb` builds `people.csv` and `members.csv`
into a folder of its own, keeping the fetched list and pages in `tmp/sa-members`. See `docs/data-updates.md` for the
files.

```
bundle exec ./fetch-sa-members.rb tmp/sa-data
```

In twfy, `make docker-load-sa-members` then `make docker-load-sa` load them into the dev database.

### Northern Territory Assembly documents

See [Northern Territory Assembly documents](docs/nt-assembly-documents.md) for downloading the ministry and shadow
ministry PDFs and the suspended-members spreadsheet, including the browser-assisted approach. Download Territory
Stories debate PDFs with their source metadata, CC BY terms and citations using:

```sh
ruby fetch-nt-pdfs.rb ../nt-assembly-documents/nt-debates
```

NT Hansard runs by hand only, with `fetch-nt-pdfs.rb` then `parse-nt.rb`: `sync-state.rb` refuses `nt`, so twfy's
`scripts/stateupdate` won't fetch or parse NT PDFs on the server until the PDF parsing is sandboxed
([openaustralia/openaustralia#1187](https://github.com/openaustralia/openaustralia/issues/1187)).
A person can do every step with `make update-nt`, which `sync-state.rb` allows.

### Tasmanian member biographies and photos

For current Assembly members, prefer the colour portraits on the
[current members index](https://www.parliament.tas.gov.au/house-of-assembly/currentmembers). The site can refuse
ordinary HTTP and headless browsers. In a browser that can open it, paste `scripts/tas-browser-export.js` into the
developer console and run:

```js
await exportTasCurrentMembers()
```

This downloads the index and up to three member pages and portraits as a JSON Lines file. Check a small batch first;
then resume with `await exportTasCurrentMembers({ offset: 3, limit: 3 })`. The console reports the next offset.
If a request fails, completed records and any incomplete photo are saved and the resume offset is reported.

Import each export into the local cache, then stage selected IDs for review:

```sh
bundle exec ruby tas-biographies.rb --cache-only --input=/path/to/tas-current-index-export.jsonl
bundle exec ruby tas-biographies.rb --current-photos --output-dir=tmp/tas-photos --ids=111,133,136
```

The current-photo mode matches current Assembly names and electorates with the index and individual pages; it does
not change the biography CSV. Check `review.csv` and `manifest.csv` in the output directory. The manifest records
the profile and image source URLs and identifies people linked to other parliaments. Each run replaces those reports.
Omit `--ids` only after checking a small batch. By default existing output files are preserved. To replace them with
current portraits, pass `--replace-photos` **only** with `--current-photos`; it affects the output directory, not any
other location.

Inspect the staged images and destination, back up originals, then copy the three size directories to the image
store. Replacing a linked person's image also changes it wherever their shared person ID is used, including federal
pages. Current photos may be staged first in a shared output directory so that the historical importer below only
fills gaps. The cache and downloaded photos are ignored by Git; do not commit them. Check image reuse conditions
before publication.

#### Historical biographies and photos

The [Parliament's alphabetical index](https://www.parliament.tas.gov.au/visit-and-learn/historyindex/members/a)
links to biographies from 1856. Its site can refuse ordinary HTTP and headless browsers. In a browser that can open
the site, paste `scripts/tas-browser-export.js` into the developer console, then run:

```js
await exportTasMembers("a")
```

This downloads an index and at most three biographies and photos as a JSON Lines file. Check the first batch before
increasing the limit; to resume use, for example, `await exportTasMembers("a", { offset: 3, limit: 3 })`. The console
reports the next offset. If a request fails it saves completed records, reports the error and stops; resume at the
reported offset. Repeat for other letters as needed.

Import the export and test selected Tasmania IDs in a scratch directory first:

```sh
bundle exec ruby tas-biographies.rb --cache-only --input=/path/to/tas-a-export.jsonl
bundle exec ruby tas-biographies.rb --output-dir=tmp/tas-photos --ids=131,136
```

The cache under `tmp/tas-members` contains the downloaded pages and original photos and is not committed. The
importer reads the cache without another request, matches unique names against the index and biography (allowing
additional given names), fills
blank dates and positions and their biography source URL in `data/tas/people.csv`, and writes `review.csv` and three JPEG sizes in the output
directory. Unmatched or conflicting records need manual review. Full dates are ISO format; partial or invalid dates
are reported rather than guessed. Existing values are not overwritten. Omit `--ids` only after checking a small batch.
The output directory's existing files are preserved, including linked people's photos, but a scratch directory cannot
protect photos stored elsewhere: check the destination before copying staged images. Neither the cache nor the
downloaded photos should be committed. Check image reuse conditions before publication.

### ACT Hansard

The shared state update scans PDFs from the Eleventh Assembly opening on 6 November 2024.
Use explicit fetch-act.rb date ranges for earlier formats. The scheduled job compares the date and version with the ACT days in
twfy. Use `DRY_RUN=1 scripts/stateupdate act` in twfy to list missing days. Set `ACT_OFFLINE` to an absolute
path to a saved copy laid out as below to run the same comparison offline. HTML-only days are outside this import.

The site answers 403 to addresses outside Australia, so schedule the fetch on a host in Australia. To import an
authorised saved copy, run `bundle exec ./fetch-act.rb --offline=DIR --output-dir=tmp/pwdata FROM TO`. Put the original
`debates(PDF).htm` in DIR and preserve the paths under /hansard/ for the year listings and PDFs, including
`11th-assembly/2025/debates(PDF).htm` and `11th-assembly/2025/PDF/20250506.pdf`. The command makes no HTTP requests and
retains the official links. A saved copy cannot discover new publications.

hansard.act.gov.au lists each year's sitting days on a page such as `11th-assembly/2025/debates(PDF).htm`, with one
PDF a day: the final Weekly Hansard, or a proof until it is out. `fetch-act.rb` reads the pages for the years in the
range, saves the PDFs in `orig/act_pdfs` (a PDF already there isn't fetched again), and writes each day's folder under
`orig/act_legislative_assembly_debates`: `day.xml` with its headings, speeches, procedural text and divisions, and
`event.json` with its source and licence (CC BY-NC-ND 4.0). A final rewrites the folder of its proof. It needs
`pdftohtml` (poppler-utils), and matches speakers against `data/act` (see `docs/data-updates.md`).

```
bundle exec ./fetch-act.rb yesterday today
bundle exec ./fetch-act.rb --output-dir=tmp/pwdata 2025-05-06 2025-05-08
```

Run it from an address in Australia (see above). A day it can't read, such as one with a division that doesn't add up,
is reported and left unwritten, and the script exits 1.

## Backfilling a real local dev database

The steps above (`make services-up` + `bundle exec rspec`) get you a working *test* database, but that's
throwaway and only used by the spec suite. To actually run the parser against real Hansard data and see it land in
a browsable TWFY site, use `twfy`'s own dev stack instead:

```bash
# In the twfy checkout (sibling of this one)
cd ../twfy
make docker              # builds and starts the docker-compose stack (mysql + webhost)
make docker-db-migrate
make docker-db-seed
```

`twfy/conf/general` (symlinked from `shared/` at deploy time, but present directly in a docker dev checkout) points
`DB_HOST` at `mysql`, the docker-compose *internal* hostname - not reachable from your host shell. `twfy/Makefile.dev`
bridges this for you: it overrides `DB_HOST=127.0.0.1`, `DB_PORT` (mapped to `3306` by default) and `RAWDATA`
(this repo's `xml_path`, so downloaded/rewritten XML ends up somewhere sane) and calls this repo's scripts via
`bin/run`. From `twfy/`:

```bash
make -f Makefile.dev parse-members                       # seed people/electorates first
make -f Makefile.dev parse-speeches ARGS="2025.01.01 2025.01.31"   # backfill a real month
make -f Makefile.dev xapian-index                         # make the new speeches searchable
```

(Note the `-f Makefile.dev` - it's a separate file from `twfy`'s main `Makefile`, not included by it, so plain
`make parse-speeches` won't find the target.)

Without `--no-load` (the `Makefile.dev` targets don't pass it), `parse-speeches.rb` loads into the database
automatically as its last step - but only *once*, after every day in the range has been fetched and parsed. A
crash partway through a long range (a bad day's data, a network blip) means nothing from that run gets loaded, no
matter how much of the range succeeded before the crash. For a large backfill, prefer a handful of smaller date
ranges over one huge one, so a failure only costs you that chunk.

### Copying production's cached APH XML

`parse-speeches.rb` reads each day from the local `origxml` cache and only asks APH for days it doesn't have.
`make pull-xml` fills that cache from <https://data.openaustralia.org.au/origxml/> instead, so a development
checkout can parse real days without APH. It is a Go tool in `tools/pull-xml`, so it needs Go on the host:

```bash
make pull-xml                          # every day the server has, for both sources
make pull-xml YEAR=2025                # one year
make pull-xml SOURCE=origxml           # one source (origxml or scrapedxml) instead of both
make pull-xml ARGS="--from=2020-02-04 --to=2020-02-13"
make pull-xml ARGS=--dry-run           # list what the server has, download nothing
```

Make takes any `--option` for itself, so the year is `YEAR=2025`, not `--year=2025`, and the source is `SOURCE=`, not
`--source=` inside `ARGS`. Run directly (`cd tools/pull-xml && go run . --year=2025`), the tool takes `--year`, `--all`
or `--from` and `--to`, and one `--source` (origxml by default); it insists on one of them so a run can't copy the
whole archive by accident.

It fetches ten days at once (`--workers`), with a progress bar on a terminal. It copies a day only when it is missing
locally or newer on the server (`If-Modified-Since`, using the local file's modification time), and never overwrites
a local file that is newer, such as one refreshed from APH (`--force` does). It stops if the server answers 429 or
503, and `--delay` makes each worker wait between requests. A first run for every year is thousands of requests;
later runs are mostly "up to date" answers.
Production's copies were cached the morning after each sitting, so older days are still at proof stage.
`make pull-xml-test` runs its tests; CI doesn't run them.

The `scrapedxml` source is production's parsed output, which `xml2db.pl` loads into the database without running the
parser. Old days there were parsed before the parser wrote a `proof` attribute, so they load as unknown.

### Verifying what got loaded is actually correct

There's no local "before" baseline to diff against - a fresh dev DB has no prior parser run to compare with. The
useful comparison is against **production**, which is still real Hansard data, parsed and public:
<https://data.openaustralia.org.au/scrapedxml/> has the final per-day, per-house XML for every day production has
ever parsed. Pull the same date range you backfilled locally and diff structurally (speech counts, `speakername`
tallies, `approximate_wordcount` sums) rather than byte-for-byte, since cosmetic differences (eg how an em dash is
encoded) don't mean anything's wrong.

## Testing

`make test` runs the specs in Docker, as CI does (`make test ARGS=spec/lib/name_spec.rb` runs just one file), and
`make lint` runs RuboCop. They need nothing but Docker.

To run them on the host after `make setup`:

```bash
make services-up                 # Start MySQL via Docker, if it isn't running
EXCLUDE_NEWS=1 bundle exec rspec # as CI does; the sitemap's news section needs PHP
bundle exec rubocop
make down                        # Stop MySQL (make clobber also deletes its data)
```

[Qlty](https://qlty.sh) checks every pull request and shows its test coverage. To see the issues it finds without
signing in to qlty.sh, install the [Qlty CLI](https://qlty.sh/docs) and run it:

```bash
curl https://qlty.sh | sh          # install the Qlty CLI
qlty check --upstream origin/main  # the issues the pull request's check reports
qlty check --all                   # every file, not just your branch's changes
```

The specs load the schema from `../twfy/db/schema.sql` if you have it, else from `spec/fixtures/schema.sql`.

## Data updates

While we have largely automated data updates to [OpenAustralia.org](http://www.openaustralia.org.au/), the
parliamentary calendar and people records (and their ministerial roles) must be updated manually. Every
by-election, resignation, party change, general election and ministerial reshuffle is a hand edit to the CSV files
in `data/`.

The full workflows, file formats and conventions are documented in
[docs/data-updates.md](docs/data-updates.md). In short:

* **Someone leaves parliament**: fill in the end date and reason on their row in `data/representatives.csv` or
  `data/senators.csv`.
* **Someone enters parliament**: add a person row to `data/people.csv` and a membership row to the chamber file.
* **Someone changes party (or becomes Speaker)**: close their current membership row with reason `changed_party`
  and add a new one.
* **Ministerial reshuffle**: reconcile `data/ministers.csv` / `data/shadow-ministers.csv` against the tabled
  Ministerial Arrangements document.
* **Recess/sitting dates**: edit `recess.php` in the [twfy repository](https://github.com/openaustralia/twfy/),
  not this one.

Check any data change with `bundle exec ./parse-members.rb --no-load` before opening a PR.

## Refreshing proof days

Parliament publishes each day's Hansard as a proof (draft) first and finalises it later, and the parser caches the
first copy it fetches. `refresh-proof-days.rb` finds the days in the `origxml` cache that are still at proof stage
(without calling APH), fetches a fresh copy of up to `--limit` of them (default 100, each house's day counts as one),
and loads the changed days into the database. Nothing runs it on a schedule.

```
bundle exec ./refresh-proof-days.rb --limit=20
bundle exec ./refresh-proof-days.rb --no-load   # only generate the XML
```

**Deleting.** When APH has edited a day, the refreshed XML can lack gids that the earlier proof copy loaded.
`xml2db.pl` refuses to load a day with such gids unless it gets `--force`, so pass `--force` to have it delete them.
It still refuses if one of those gids has a comment, vote or edit queue entry and no gid redirect.

```
bundle exec ./refresh-proof-days.rb --limit=20 --force
```

**Order.** It starts at a day 12 months ago (`--around=DATE` changes it) and works outward, alternating between the
nearest day on or after that date and the nearest day before it, so each run reaches toward today and toward the
past together. On the same date the Representatives come before the Senate.

**Safety.** It never picks a day from the last 9 weeks. The alert mailer skips anything dated more than 8 weeks ago
(`AlertMaxAge` in twfy), so loading an older day again cannot email anyone, and the extra week covers the gap between a
run and the next mailer run. This applies to every mode.

**Rate limits.** If APH answers 403 or 429 (the agent has already retried with a growing wait), the script stops
at once, loads the days it finished, and leaves the rest for the next run. Nothing marks those days as done, so they
are still in the list next time.

`--unknown` works on the days we cannot yet say are proof or final instead: those whose `scrapedxml` has no `proof`
attribute, because the day was parsed before the parser wrote one. A day whose cached copy is final is parsed again
from the cache without calling APH, and a day whose cached copy is proof is refreshed from APH. Each day gets its
attribute, so it drops out of the list, and a daily run with a small `--limit` works through the backlog.

```
bundle exec ./refresh-proof-days.rb --unknown --limit=10
```

It keeps the cached copy unless the new one is valid, as `parse-speeches.rb --proof` does.

## Failures

Every weekday the `./parse-speeches.rb` script gets run by cron to parse and import new speeches into OpenAustralia.org.
From time to time this fails. We can see this when there's a missing day of debates on OpenAustralia.org on the
calendar, e.g. http://www.openaustralia.org.au/debates/?y=2017

![Probably a parser failure](https://user-images.githubusercontent.com/48945/31870296-ed69eb78-b7f8-11e7-93e7-9fe1c9b51337.png)

Or by checking the cron output which is emailed to the OAF `web-administrators` Google Group and posted in the
`#openaustralia-log` Slack channel. It will look something like this:

```
Start time: 2017-09-05 09:05:01 AEST
Parsing from APH to XML and loading into the database


parse-speeche:   0% |                                          | ETA:  --:--:--
parse-speeche:  50% |ooooooooooooooooooooo                     | ETA:  00:00:19
./../openaustralia-parser/lib/hansard_parser.rb:197:in `throw': uncaught throw `2017-09-04 senate: Couldn't figure out who Brockman, S is in division (voting no)' (NameError)
        from ../../openaustralia-parser/lib/hansard_parser.rb:197:in `parse_date_house'
        from ../../openaustralia-parser/lib/hansard_parser.rb:193:in `map'
        from ../../openaustralia-parser/lib/hansard_parser.rb:193:in `parse_date_house'
        from ../../openaustralia-parser/lib/hansard_parser.rb:159:in `each'
        from ../../openaustralia-parser/lib/hansard_parser.rb:159:in `parse_date_house'
        from ../../openaustralia-parser/parse-speeches.rb:94
Xapian indexing
Running rssgenerate
./sitemap.rb:386:in `notify_search_engines': uninitialized constant Sitemap::PINGMYMAP_API_URL (NameError)
        from ./sitemap.rb:453
Writing sitemap file (/srv/www/www.openaustralia.org/current/twfy/www/docs/sitemaps/sitemap1.xml.gz)...
Writing sitemap file (/srv/www/www.openaustralia.org/current/twfy/www/docs/sitemaps/sitemap2.xml.gz)...
Writing sitemap file (/srv/www/www.openaustralia.org/current/twfy/www/docs/sitemaps/sitemap3.xml.gz)...
Writing sitemap file (/srv/www/www.openaustralia.org/current/twfy/www/docs/sitemaps/sitemap4.xml.gz)...
Writing sitemap file (/srv/www/www.openaustralia.org/current/twfy/www/docs/sitemaps/sitemap5.xml.gz)...
Writing sitemap file (/srv/www/www.openaustralia.org/current/twfy/www/docs/sitemaps/sitemap6.xml.gz)...
Writing sitemap file (/srv/www/www.openaustralia.org/current/twfy/www/docs/sitemaps/sitemap7.xml.gz)...
Writing sitemap file (/srv/www/www.openaustralia.org/current/twfy/www/docs/sitemaps/sitemap8.xml.gz)...
Writing sitemap file (/srv/www/www.openaustralia.org/current/twfy/www/docs/sitemaps/sitemap9.xml.gz)...
Writing sitemap file (/srv/www/www.openaustralia.org/current/twfy/www/docs/sitemaps/sitemap10.xml.gz)...
Writing sitemap file (/srv/www/www.openaustralia.org/current/twfy/www/docs/sitemaps/sitemap11.xml.gz)...
Whole thing done time: 2017-09-05 10:40:40
```

You can see in the output above there's an exception thrown by the parser. It's complaining about not being able to
figure out who the person is that's voted in a division. This is one of the most common failures. The fix is
to add the person or an alternative name for them (see [docs/data-updates.md](docs/data-updates.md)) and run the
parser again for the missing
days.

The other most common failure is that APH has published something wacky. To fix this you need to delete the cache for
that day and run the parser again.

Once you've loaded the speeches, you'll need to [index](#Indexing)
the days you just loaded.

### Indexing

After you've fixed a parsing issue and loaded in data from the missing
days, you may need to manually add those dates to the index. The
`morningupdate` cron job normally indexes yesterday's speeches, but if
that's missed we don't have anything that will automatically find and
index the missing days.

However, this is fairly easy to do. To index all speeches between the
25th June 2018 and 17th August 2018:

```
export XAPIANDB=/srv/www/production/shared/search/searchdb
/srv/www/production/current/twfy/search/index.pl $XAPIANDB daterange2018-06-25 2018-08-17
xapian indexing debate 2018-06-25
xapian indexing lords 2018-06-25
xapian indexing debate 2018-06-26
xapian indexing lords 2018-06-26
xapian indexing debate 2018-06-27
xapian indexing lords 2018-06-27
xapian indexing debate 2018-06-28
xapian indexing lords 2018-06-28
xapian indexing debate 2018-08-13
xapian indexing lords 2018-08-13
xapian indexing debate 2018-08-14
xapian indexing lords 2018-08-14
xapian indexing debate 2018-08-15
xapian indexing lords 2018-08-15
xapian indexing debate 2018-08-16
xapian indexing lords 2018-08-16

```

### Skipping email alerts after fixing a scraper failure

If you've fixed a failure and you load lots of missing data into OpenAustralia.org it will automatically send lots of
email alerts the next day. This probably isn't what the subscribers want so you need a way to skip sending email alerts
for the data you've just loaded.

**tl;dr** Bump the timestamp and batch number in `alerts-lastsent` which is in `twfy/scripts`.

The `alerts-lastsent` file has two lines, the first is a Unix timestamp and the second is a batch ID.

After you've loaded debates into the DB and run [indexing](#Indexing) update the first line to the current time as this
will be later than the index you just did - you can find out the time with `date +%s`. Then increment the batch ID on
the second line and save the file.

Now when you run `alertmailer.php` it shouldn't send out alerts for any of the debates you've just loaded. There's more
detail in this helpful email from mySociety's Matthew Somerville.

> > I've never quite understood the relationship between the alert
> > emailer and the xapian index. Unfortunately, looking through the code
> > hasn't helped me much. :-(
>
> Sorry, it's all a bit strewn about. I'll try and explain below.
>
>> Let's say I make some fixes to the parser and I regenerate all the XML
> > files. I then reload this into the database and do a xapian reindex on
> > everything. How can I do this without generating spurious email alerts
> > the next day for any pages that have changed?
>
> Unbelievably, it might just work, although there are a number of extra things you can do if you're worried about it (
> or just test it better than we ever did ;) ). Here's the full process of how email alerts runs, then some history, and
> then some actually maybe useful stuff ;)
>
> 1. Firstly, the database. When you load data with xml2db.pl, a brand new GID gets new created and modified timestamps
     set to NOW(). When you reload data, if the GID is the same then only the modified timestamp is updated to NOW(),
     the created doesn't change ever.
>
> 2. When running a Xapian index with index.pl, if you use "sincefile" as we do, then it only indexes GIDs that have a
     modified column dated since the last time it ran. If you run Xapian index with a date range etc., then it will
     index or reindex everything on those dates.
>
> 3. Whatever is decided to be indexed, each gets a new batch number (that goes up 1 each time you run Xapian indexing
     and it indexes something), and also gets a "created" value consisting of its hansard created column concatenated
     with its hpos.
>
> 4. When you run the alert email script, it only fetches those GIDs that have: a) a *batch number* larger than the
     highest batch number last time the script was run; b) a *created* higher than the last time the script was run; c)
     is later than the manual date given in the script (line 174ish).
>
>
> So let's do a worked example. You've fixed a parser bug which has caused 10 GIDs on 2001-01-01 to change, and 5 new
> GIDs to appear on 2002-02-02. You ran the email alert script yesterday, before doing this, up to batch 100. You reload
> the XML for those two days, the 10 GIDs on 2001-01-01 get their modified column updated, the 5 new GIDS on 2002-02-02
> get inserted. You reindex with sincefile, and those 15 GIDs get indexed (or you reindex with those two dates and
> everything on those 2 days gets indexed), with batch ID 101. You run the email alert script, which will only return
> things: * in batch ID 101 * created since yesterday - ie the 5 new GIDs from 2002-02-02, but not the 10 from
> 2001-01-01.
>
>
> Hope that makes sense. Now, the original theory was that people would want to be alerted to new stuff even if it was
> old. But it turns out that a) they don't (they'll complain saying why have they got an alert for old stuff), b) all of
> our old "new" stuff wasn't actually new, but was because of parser fixes or because they make spelling corrections and
> our model means everything on that day gets a new GID in that case - which is awful but it's too late to change now...
>
> So what we do. I try to make sure any changing of old content isn't added/indexed along with new stuff - ie. run major
> changes during holidays etc.. Then when the loading/indexing is done, I can manually bump the batch number/ timestamp
> in
> the alerts-lastsent file so that the alert script thinks it's been run on that data already and will just ignore it.
>
> If there's some new stuff indexed as well, which you do want to send alerts for, then that's what the manual date in
> the alert script is for, to just say "ignore anything before this date completely". Bit yucky, I know, but then so's
> everything.
>
>
> Phew, hope that's of use to you, and happy Easter!
>
> ATB,
> Matthew

## To run the tests

    bundle exec rake

This runs the RSpec suite (also available directly via `bundle exec rspec`). There is currently no CI, so a green
local run is the only gate.

## To run style and coding checks

    bundle exec rubocop

## To check for security updates

Either check [Dependabot alerts](https://github.com/openaustralia/openaustralia-parser/security/dependabot)
for the main branch, taking note of when the last check was run, **or** run manually on current branch:

    bundle exec ruby-audit
    bundle exec bundle-audit

## Gotchas

### `count` is used as an identifier but isn't how many of anything

Many instances have a `*_count` or `count` property that serves as a unique identifier.
Despite the name, it does not mean "how many"! It can be:
- the number of instances created so far, making it volatile if rows are added or removed in the source data, or
- read directly from a file (eg `data/people.csv`), and is not always sequential nor increasing in value.

### `id` is not always a unique identifier for an instance

Period for instance has a `id` property that will not be unique when a person serves multiple times for the same house
in different capacities, eg for a different party.

## Copyright & License

Copyright OpenAustralia Foundation Limited. Licensed under the Affero GPL. See the LICENSE.txt file for more details.
