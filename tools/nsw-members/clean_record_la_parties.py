"""Clean party values parsed from Parliamentary Record Part 4 (LA).

Fixes layout spill-over: parts of a party or electorate name that landed in the
party column (e.g. 'Trade' for 'Free Trade', 'Cumberland' split from
'Cumberland (North Riding)'), footnote numbers, degrees and dates.
Only text printed in the Record itself is used.
"""
import json, re, collections

P = 'record/la_terms.json'
T = json.load(open(P))

ELECT_PREFIX = {  # party cell -> start of the electorate it was split from
    'Cumberland': '(', 'Cook': 'and ', 'Clarence': 'and ', 'and St. Vincent': '(',
}
DEGREES = {'M.A.', 'M.C.', 'Th.C.', 'B.D.S., D.Orth.,'}
ELECT_NAMES = {'Marrickville', 'Manly', 'Lytton', 'Liverpool', 'Cumberland', 'Cook', 'Clarence', 'and St. Vincent'}
JUNK = re.compile(r'^(\d+|(Jan|Feb|Mar|Apr|May|June?|July?|Aug|Sep|Oct|Nov|Dec)[a-z]*\.,?\s+\d{4}\.?|Th\.C\.|M\.C\.|M\.A\.)$')

blocks = collections.defaultdict(list)
for t in T:
    blocks[t['block']].append(t)

stats = collections.Counter()
for b, ts in blocks.items():
    block_parties = [t['party'] for t in ts]
    orig_blank = [not (t['party'] or '').strip() for t in ts]
    for idx, t in enumerate(ts):
        p = (t['party'] or '').strip()
        if not p:
            continue
        name = t['record_name'] or ''
        elect = t['electorate'] or ''
        new = p
        if p == 'Trade' and re.search(r'\bFree\s*$', name.split(' Free')[0] + ' Free' if ' Free' in name else ''):
            new = 'Free Trade'
        elif p == 'Trade' and 'Free Trade' in block_parties:
            new = 'Free Trade'
        elif p in ELECT_PREFIX:
            new = ''  # electorate fragment; electorate text is left as printed
            t['electorate_full'] = (p + ' ' + elect).strip()
        elif p in ('Marrickville', 'Manly', 'Lytton'):
            new = ''
        elif p == 'Liverpool':
            new = ''; t['electorate_full'] = 'Liverpool ' + elect
        elif p in DEGREES or JUNK.match(p):
            new = ''
        elif p == '& Sett.':
            new = 'Farm. & Sett.'
        elif p == '& C.P.':
            new = 'U.A.P. & C.P.'
        elif p == 'Lib. and':
            new = 'Lib. and Ref.'
        elif p == 'The University' and elect.startswith('of Sydney'):
            new = ''
            t['electorate_full'] = 'The University of Sydney'
        elif p == 'B.D.S., D.Orth.,':
            new = ''
        if new != p:
            stats[(p, new)] += 1
            t['party'] = new
    # fill blanks created above (or originally blank) from the nearest party in the same member block,
    # only when that block shows exactly one distinct party
    good = set(t['party'] for t in ts if t['party'])
    if len(good) == 1:
        only = next(iter(good))
        for t, ob in zip(ts, orig_blank):
            if not t['party'] and not ob:
                t['party'] = only
                stats['filled_from_block'] += 1

for (a, b), n in sorted(stats.items(), key=lambda x: -x[1]) if all(isinstance(k, tuple) for k in stats) else []:
    pass
for k, n in stats.most_common():
    print(n, k)
json.dump(T, open(P, 'w'), indent=0)
C = collections.Counter(t['party'] for t in T)
print(sorted(C.items(), key=lambda x: -x[1]))
import collections as c2
print('abbrevs', {k:C[k] for k in ['A.L.P.','C.P.','N.P.','U.A.P.']})
