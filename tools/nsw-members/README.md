# NSW members list

These scripts compiled the list of former and current NSW members, with their
parties, that `data/nsw/members.csv` takes its parties from. They use only the
Parliament of NSW's own sources:

- the member index and each member's profile record, from the search service
  behind the Parliament's members pages
- the [NSW Parliamentary Record](https://www.parliament.nsw.gov.au/members-and-electorates/members-and-ministers/nsw-parliamentary-record),
  Part 3 (Legislative Council) and Part 4 (Legislative Assembly), as PDFs

```sh
python3 tools/nsw-members/build_nsw_members.py            # uses files already downloaded
python3 tools/nsw-members/build_nsw_members.py --refresh  # downloads everything again
```

It needs Python 3 and `pdftotext` from poppler, and `openpyxl` only for the
spreadsheet copy. It writes `nsw_members_service_history.csv` (one row per
period of service, with the party the Record gives) and `nsw_members_all.csv`
(one row per member) beside the scripts. Downloads and outputs are gitignored.

`build_nsw_members.py` runs the others in turn:

1. `parse_record_la.py` and `parse_record_lc.py` read the words and their
   positions from each Record PDF and sort them into columns.
2. `build_record_la_terms.py` and `build_record_lc_terms.py` group those lines
   into one record per term.
3. `clean_record_la_parties.py` fixes text that spilled from one column into
   another, such as `Trade` for `Free Trade`.

The service history was then checked by hand against Wikipedia's lists of
members before its parties went into `data/nsw/members.csv`, for the rows
that end in 1991 or later. The Record gives a party only at each election,
so it can't date a change of party on its own.

The Parliament's site sits behind Cloudflare, so the downloads can be refused
from a server. Run them from your own computer.
