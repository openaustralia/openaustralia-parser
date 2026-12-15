#!/usr/bin/env python3
"""
Build a list of all historical (former + current) members of the NSW Parliament,
both houses, from official Parliament of NSW sources only.

Sources (all parliament.nsw.gov.au):
 1. Member index (the search behind the Former members and All members pages):
    https://search.parliament.nsw.gov.au/s/search.json?collection=pon1~sp-members&profile=members-former&query=!FunDoesNotExist:padrenull&num_ranks=200&start_rank=1
    (same with profile=members-current)
 2. Per-member record (the data behind each member profile page
    https://www.parliament.nsw.gov.au/members-and-electorates/members-and-ministers/members-details?memberId=NNN):
    https://search.parliament.nsw.gov.au/s/cache?collection=pon1~ds-pims-members&url=https%3A%2F%2Fponsw%2Fmember%2FNNN&profile=members-former
 3. NSW Parliamentary Record, Part 4 (LA alphabetical roll, party + how the seat was vacated),
    Part 3 (LC rolls) - PDFs linked from
    https://www.parliament.nsw.gov.au/members-and-electorates/members-and-ministers/nsw-parliamentary-record
 4. Current members export (for current party / contact columns):
    https://www.parliament.nsw.gov.au/members-and-electorates/members-and-ministers/downloadable-lists

Usage: python3 build_nsw_members.py [--refresh]
"""
import os, re, sys, json, time, html, glob, subprocess, collections, datetime
import urllib.request, urllib.parse
import xml.etree.ElementTree as ET

BASE = os.path.dirname(os.path.abspath(__file__))
XML_DIR = os.path.join(BASE, 'members_xml')
CUR_DIR = os.path.join(BASE, 'current_xml')
REC_DIR = os.path.join(BASE, 'record')
UA = {'User-Agent': 'Mozilla/5.0 (research script; polite rate)'}
DELAY = 0.4
REFRESH = '--refresh' in sys.argv

SEARCH = 'https://search.parliament.nsw.gov.au/s/search.json?collection=pon1~sp-members&profile={profile}&query=%21FunDoesNotExist%3Apadrenull&num_ranks=200&start_rank={start}'
CACHE = 'https://search.parliament.nsw.gov.au/s/cache?collection=pon1~ds-pims-members&url=https%3A%2F%2Fponsw%2Fmember%2F{id}&profile={profile}'
PROFILE_PAGE = 'https://www.parliament.nsw.gov.au/members-and-electorates/members-and-ministers/members-details?memberId={id}'
RECORD_PDF = 'https://www.parliament.nsw.gov.au/_media/documents/members-and-electorates/parliamentary-record/nsw-parliamentary-record-{part}'
RECORD_PARTS = ['part-3.pdf', 'part-4-la-members-a-l.pdf', 'part-4-la-members-m-z.pdf.pdf']


def get(url, binary=False):
    for attempt in range(4):
        try:
            with urllib.request.urlopen(urllib.request.Request(url, headers=UA), timeout=60) as r:
                data = r.read()
            time.sleep(DELAY)
            return data if binary else data.decode('utf-8', 'replace')
        except Exception as e:
            print('retry', url, e, file=sys.stderr)
            time.sleep(3 * (attempt + 1))
    raise RuntimeError('failed ' + url)


def valid_xml(path):
    try:
        ET.parse(path)
        return True
    except Exception:
        return False


def member_ids(profile):
    ids, start = [], 1
    while True:
        d = json.loads(get(SEARCH.format(profile=profile, start=start)))['response']['resultPacket']
        res = d['results']
        for r in res:
            m = re.search(r'memberId=(\d+)', r.get('liveUrl', ''))
            if m:
                ids.append(m.group(1))
        total = d['resultsSummary']['totalMatching']
        start += 200
        if start > total or not res:
            break
    return list(dict.fromkeys(ids))


def download():
    os.makedirs(XML_DIR, exist_ok=True); os.makedirs(CUR_DIR, exist_ok=True); os.makedirs(REC_DIR, exist_ok=True)
    former = member_ids('members-former')
    current = member_ids('members-current')
    print(f'index: {len(former)} former, {len(current)} current', file=sys.stderr)
    json.dump({'former': former, 'current': current}, open(os.path.join(BASE, 'member_ids.json'), 'w'))
    for mid in former:
        p = os.path.join(XML_DIR, mid + '.xml')
        if REFRESH or not os.path.exists(p) or not valid_xml(p):
            open(p, 'w').write(get(CACHE.format(id=mid, profile='members-former')))
    for mid in current:
        p = os.path.join(CUR_DIR, mid + '.xml')
        if REFRESH or not os.path.exists(p) or not valid_xml(p):
            open(p, 'w').write(get(CACHE.format(id=mid, profile='members-current')))
    for part in RECORD_PARTS:
        p = os.path.join(REC_DIR, part.replace('.pdf.pdf', '.pdf'))
        if REFRESH or not os.path.exists(p):
            open(p, 'wb').write(get(RECORD_PDF.format(part=part), binary=True))
        b = p[:-4] + '.bbox'
        if REFRESH or not os.path.exists(b):
            subprocess.run(['pdftotext', '-layout', '-bbox-layout', p, b], check=True)
    return former, current


# ---------------------------------------------------------------- helpers
MONTHS = {m: i for i, m in enumerate(['jan', 'feb', 'mar', 'apr', 'may', 'jun', 'jul', 'aug', 'sep', 'oct', 'nov', 'dec'], 1)}

def parse_date(s):
    """'Wed 13 February 1889' or '13 Feb., 1889' or '13 Feb 1889' -> date"""
    if not s:
        return None
    s = s.replace(',', ' ').replace('.', ' ')
    m = re.search(r'(\d{1,2})\s+([A-Za-z]{3,9})\s+(\d{4})', s)
    if not m:
        return None
    mon = MONTHS.get(m.group(2)[:3].lower())
    if not mon:
        return None
    try:
        return datetime.date(int(m.group(3)), mon, int(m.group(1)))
    except ValueError:
        return None

def iso(d):
    return d.isoformat() if d else ''

def clean(s):
    return re.sub(r'\s+', ' ', html.unescape(s or '')).strip()


def norm_surname(s):
    s = clean(s).lower().replace('’', "'").replace('‘', "'")
    s = re.sub(r"^(sir|dame)\s+", '', s)
    return re.sub(r'[^a-z]', '', s)

def given_tokens(s):
    s = clean(s).lower().replace('’', "'")
    s = re.sub(r'\(.*?\)', ' ', s)
    toks = [re.sub(r'[^a-z]', '', t) for t in s.split()]
    skip = {'sir', 'dame', 'the', 'hon', 'mr', 'mrs', 'ms', 'dr', 'rev'}
    return [t for t in toks if t and t not in skip]


# ---------------------------------------------------------------- member records
HOUSE_LA = 'Member of the NSW Legislative Assembly'
HOUSE_LC = 'Member of the NSW Legislative Council'
HOUSE_LC_ALT = {'LC Member'}
HOUSE_LA_ALT = {'LA Member'}

OFFICE_RE = re.compile(
    r'^(Speaker|Deputy Speaker|Acting Speaker|Assistant Speaker|President|Deputy President|Acting President|Assistant President|'
    r'Chairman of Committees|Chair of Committees|Deputy Chairman of Committees|Temporary (Speaker|Chair)|'
    r'Leader|Deputy Leader|Acting Leader|.*\bWhip\b|Parliamentary Secretary|Cabinet Secretary|'
    r'Representative of (the )?Government|Vice[- ]President of (the )?Executive Council|Premier|Deputy Premier|'
    r'Minister|Secretary for|Colonial Secretary|Colonial Treasurer|Attorney[- ]General|Solicitor[- ]General|Postmaster[- ]General)',
    re.I)

def is_committee(name, ptype):
    if ptype in ('CommitteeMemberships', 'CommInqMemberships'):
        return True
    return bool(re.search(r'Committee|Commlttee|Commitment|\bBill No\.?\s*\d|No\.\s*\d+$', name))

def load_members(former, current):
    members = {}
    for mid in former + current:
        path = os.path.join(CUR_DIR, mid + '.xml') if mid in current else os.path.join(XML_DIR, mid + '.xml')
        if mid in current and not os.path.exists(path):
            path = os.path.join(XML_DIR, mid + '.xml')
        d = ET.parse(path).getroot().find('DetailBody')
        bio = d.find('Biography')
        rec = {
            'member_id': mid,
            'is_current': mid in current,
            'title': clean(d.findtext('Title')),
            'first_name': clean(d.findtext('FirstName')),
            'preferred': clean(d.findtext('Preferred')),
            'surname': clean(d.findtext('LastName')),
            'display_name': clean(d.findtext('TitleName')),
            'gender': clean(d.findtext('Gender')),
            'date_of_birth': iso(parse_date(d.findtext('DateOfBirth'))),
            'date_of_death': iso(parse_date(d.findtext('DateofDeath'))),
            'status': clean(d.findtext('FormerMemberStatus')) or ('Current' if mid in current else ''),
            'party_record': clean(d.findtext('Party')),
            'house_current': clean(d.findtext('HouseName')),
            'electorate_current': clean(d.findtext('Electorate')),
            'party_activity': clean(bio.findtext('PartyActivity')) if bio is not None else '',
            'profile_url': PROFILE_PAGE.format(id=mid),
            'positions': [],
        }
        for p in list(d.findall('PriorPositions')) + list(d.findall('CurrentPositions')):
            rec['positions'].append({
                'name': clean(p.findtext('PositionName')),
                'type': clean(p.findtext('PositionTypeName')),
                'start': parse_date(p.findtext('EffectiveFrom') or p.findtext('Start')),
                'end': parse_date(p.findtext('EffectiveTo') or p.findtext('End')),
                'notes': clean(p.findtext('Notes')),
                'is_current': (p.findtext('IsCurrent') or '').strip() == 'true',
            })
        members[mid] = rec
    return members


def overlaps(a0, a1, b0, b1, tol=0):
    a1 = a1 or datetime.date(2100, 1, 1)
    b1 = b1 or datetime.date(2100, 1, 1)
    if not a0 or not b0:
        return False
    return a0 <= b1 + datetime.timedelta(days=tol) and b0 <= a1 + datetime.timedelta(days=tol)

def within(inner0, outer0, outer1, tol=3):
    if not inner0 or not outer0:
        return False
    outer1 = outer1 or datetime.date(2100, 1, 1)
    return outer0 - datetime.timedelta(days=tol) <= inner0 <= outer1 + datetime.timedelta(days=tol)


def build_service(m):
    ps = m['positions']
    house_rows = []
    for p in ps:
        if p['name'] == HOUSE_LA or p['name'] in HOUSE_LA_ALT:
            house_rows.append(('Legislative Assembly', p))
        elif p['name'] == HOUSE_LC or p['name'] in HOUSE_LC_ALT:
            house_rows.append(('Legislative Council', p))
    elect = [p for p in ps if p['name'].startswith('Member for ')
             and not re.search(r'Committee|Leader|Whip|representative', p['name'], re.I)]
    rows = []
    used_elect = set()
    for house, p in house_rows:
        if house == 'Legislative Assembly':
            es = [e for i, e in enumerate(elect) if within(e['start'], p['start'], p['end'])]
            for e in es:
                used_elect.add(id(e))
            if es:
                for e in es:
                    rows.append(dict(house=house, electorate=e['name'][len('Member for '):], start=e['start'], end=e['end'],
                                     notes='; '.join(x for x in [e['notes'], p['notes']] if x), current=e['is_current']))
                continue
        rows.append(dict(house=house, electorate='', start=p['start'], end=p['end'], notes=p['notes'], current=p['is_current']))
    # electorates with no house row (a few members lack the house line)
    for e in elect:
        if id(e) not in used_elect:
            rows.append(dict(house='Legislative Assembly', electorate=e['name'][len('Member for '):], start=e['start'],
                             end=e['end'], notes=e['notes'], current=e['is_current']))
    # dedupe identical rows
    seen, out = set(), []
    for r in sorted(rows, key=lambda r: (r['start'] or datetime.date(1800, 1, 1), r['house'], r['electorate'])):
        k = (r['house'], r['electorate'], r['start'], r['end'])
        if k in seen:
            continue
        seen.add(k)
        out.append(r)
    return out


def offices_of(m):
    mins, offs = [], []
    for p in m['positions']:
        n = p['name']
        if n in (HOUSE_LA, HOUSE_LC) or n in HOUSE_LA_ALT or n in HOUSE_LC_ALT or n.startswith('Member for '):
            continue
        if is_committee(n, p['type']):
            continue
        span = f"{n} ({iso(p['start'])} to {iso(p['end']) if p['end'] else 'current'})"
        if p['type'] == 'Ministries':
            mins.append((p['start'], span))
        elif OFFICE_RE.search(n):
            offs.append((p['start'], span))
    key = lambda t: t[0] or datetime.date(1800, 1, 1)
    return [s for _, s in sorted(mins, key=key)], [s for _, s in sorted(offs, key=key)]


# ---------------------------------------------------------------- Parliamentary Record Part 4 (LA)
def parse_record_la():
    script = os.path.join(BASE, 'parse_record_la.py')
    group = os.path.join(BASE, 'build_record_la_terms.py')
    cwd = REC_DIR
    subprocess.run([sys.executable, script, 'part-4-la-members-a-l.bbox', 'part-4-la-members-m-z.bbox'], cwd=cwd, check=True, stdout=subprocess.DEVNULL)
    subprocess.run([sys.executable, group], cwd=cwd, check=True, stdout=subprocess.DEVNULL)
    subprocess.run([sys.executable, os.path.join(BASE, 'clean_record_la_parties.py')], cwd=BASE, check=True, stdout=subprocess.DEVNULL)
    return json.load(open(os.path.join(REC_DIR, 'la_terms.json')))


def split_record_name(name):
    # 'Abbott, Sir Joseph Palmer, Kt.' -> surname, given
    name = clean(name)
    if ',' not in name:
        return norm_surname(name), []
    sur, rest = name.split(',', 1)
    rest = re.sub(r'\b(Kt|KCMG|KCMG\.|K\.C\.M\.G\.?|CMG|CBE|OBE|MBE|AM|AO|QC|Q\.C\.|KC|K\.C\.|DSO|D\.S\.O\.|MC|VD|MLA)\b', ' ', rest)
    return norm_surname(sur), given_tokens(rest)


def norm_el(s):
    s = clean(s).lower().replace('\u2019', "'")
    s = re.sub(r'^the\s+', '', s)
    return re.sub(r'[^a-z]', '', s)

def block_surname(name):
    name = re.sub(r'^[*\d\s]+', '', clean(name))
    if ',' in name:
        return norm_surname(name.split(',', 1)[0])
    return norm_surname(name.split(' ')[0]) if name else ''

def parse_record_lc():
    subprocess.run([sys.executable, os.path.join(BASE, 'parse_record_lc.py')], cwd=REC_DIR, check=True, stdout=subprocess.DEVNULL)
    subprocess.run([sys.executable, os.path.join(BASE, 'build_record_lc_terms.py')], cwd=REC_DIR, check=True, stdout=subprocess.DEVNULL)
    return json.load(open(os.path.join(REC_DIR, 'lc_terms.json')))

def lc_dates(t):
    """candidate dates for the start of an LC record term"""
    out = []
    for k in ('entered', 'elected', 'writ'):
        d = parse_date(t.get(k, ''))
        if d:
            out.append(d)
        else:
            m = re.search(r'([A-Z][a-z]+)\.?,?\s+(\d{4})', t.get(k, '') or '')
            if m and MONTHS.get(m.group(1)[:3].lower()):
                out.append(('month', int(m.group(2)), MONTHS.get(m.group(1)[:3].lower())))
    return out

def match_lc_record(terms, members, service):
    rows = []
    for mid, rs in service.items():
        for i, r in enumerate(rs):
            if r['house'] == 'Legislative Council':
                rows.append((mid, i, r))
    by_sur = collections.defaultdict(list)
    for x in rows:
        by_sur[norm_surname(re.sub(r'\s+(AM|AO|OAM|OBE|MBE|CBE|AC)$', '', members[x[0]]['surname'].strip()))].append(x)
    by_sur_loose = collections.defaultdict(list)
    for x in rows:
        k = norm_surname(members[x[0]]['surname'])
        by_sur_loose[k[:5]].append(x)
    matched = collections.defaultdict(list)
    stats = collections.Counter()
    unmatched = []
    for t in terms:
        nm = re.sub(r'\s+\d+$', '', t['record_name'] or '')
        nm = re.sub(r'\s*\(\d+\)\.?$', '', nm)
        sur = norm_surname(nm.split(',', 1)[0]) if ',' in nm else norm_surname(nm.split(' ')[0])
        giv = given_tokens(nm.split(',', 1)[1]) if ',' in nm else given_tokens(' '.join(nm.split(' ')[1:]))
        cands = by_sur.get(sur, [])
        if not cands and len(sur) >= 5:
            # spelling variants such as Buzacot/Buzacott: compare on the first 5 letters, require a given-name match
            cands = [x for x in by_sur_loose.get(sur[:5], []) if giv and given_tokens(members[x[0]]['first_name'])[:1] == giv[:1]]
        if not cands:
            stats['no_surname'] += 1; unmatched.append(t); continue
        starts = lc_dates(t)
        left = parse_date(t.get('left', ''))
        scored = []
        for mid, i, r in cands:
            sc = 0
            for d in starts:
                if isinstance(d, tuple):
                    if r['start'] and r['start'].year == d[1] and r['start'].month == d[2]:
                        sc = max(sc, 3)
                elif r['start'] and abs((r['start'] - d).days) <= 3:
                    sc = max(sc, 5)
                elif r['start'] and r['start'] <= d and (r['end'] is None or d <= r['end']):
                    sc = max(sc, 2)
            if left and r['end'] and abs((r['end'] - left).days) <= 3:
                sc += 4
            mg = given_tokens(members[mid]['first_name'])
            if giv and mg and (giv[0] == mg[0] or set(giv) & set(mg)):
                sc += 1
            scored.append((sc, mid, i))
        scored.sort(reverse=True)
        if scored and scored[0][0] >= 3 and (len(scored) == 1 or scored[0][0] > scored[1][0] or scored[0][1] == scored[1][1]):
            stats['matched'] += 1
            matched[(scored[0][1], scored[0][2])].append(t)
        else:
            stats['unmatched'] += 1; unmatched.append(t)
    still = []
    for t in unmatched:
        nm = re.sub(r'\s*\(\d+\)\.?$', '', re.sub(r'\s+\d+$', '', t['record_name'] or ''))
        sur = norm_surname(nm.split(',', 1)[0]) if ',' in nm else norm_surname(nm.split(' ')[0])
        cands = by_sur.get(sur, []) or [x for x in by_sur_loose.get(sur[:5], []) if len(sur) >= 5]
        ds = [d for d in lc_dates(t) if not isinstance(d, tuple)]
        left = parse_date(t.get('left', ''))
        hit = []
        for mid, i, r in cands:
            for d in ds + ([left] if left else []):
                if r['start'] and r['start'] <= d and (r['end'] is None or d <= r['end']):
                    hit.append((mid, i)); break
        if len(set(h[0] for h in hit)) == 1:
            matched[hit[0]].append(t); stats['matched_by_overlap'] += 1
        else:
            still.append(t)
    unmatched = still
    stats['unmatched'] = len(unmatched)
    json.dump(unmatched, open(os.path.join(BASE, 'record_lc_unmatched.json'), 'w'), indent=0)
    return matched, stats

def match_record_to_members(terms, members, service):
    """Attach each LA record term to a service row by election date + electorate, with surname as tiebreak."""
    rows = []
    for mid, rs in service.items():
        for i, r in enumerate(rs):
            if r['house'] == 'Legislative Assembly':
                rows.append((mid, i, r))
    bystart = collections.defaultdict(list)
    for x in rows:
        if x[2]['start']:
            bystart[x[2]['start']].append(x)
    matched = collections.defaultdict(list)
    stats = collections.Counter()
    unmatched = []
    for t in terms:
        ed = parse_date(t['elected'])
        ld = parse_date(t['left_date'])
        sur = block_surname(t['record_name'])
        c = []
        if ed:
            for dd in range(-4, 5):
                c += bystart.get(ed + datetime.timedelta(days=dd), [])
        if not c and ld:
            c = [x for x in rows if x[2]['end'] and abs((x[2]['end'] - ld).days) <= 3]
        if len(c) > 1:
            ce = [x for x in c if norm_el(x[2]['electorate']) and norm_el(x[2]['electorate']) == norm_el(t['electorate'])]
            if not ce and t['party']:
                ce = [x for x in c if norm_el(x[2]['electorate']) == norm_el(t['party'])]
            if ce:
                c = ce
        if len(c) > 1 and sur:
            cs = [x for x in c if norm_surname(members[x[0]]['surname']) == sur]
            if not cs:
                cs = [x for x in c if sur in norm_surname(members[x[0]]['first_name'] + members[x[0]]['surname'])]
            if cs:
                c = cs
        if len(c) > 1 and ld:
            cl = [x for x in c if x[2]['end'] and abs((x[2]['end'] - ld).days) <= 3]
            if cl:
                c = cl
        if len(c) != 1 and ed:
            # profile rows often merge consecutive parliaments for the same electorate,
            # so a later election can fall inside an earlier row
            cc = [x for x in rows if x[2]['start'] and x[2]['start'] <= ed and (x[2]['end'] is None or ed <= x[2]['end'])
                  and norm_el(x[2]['electorate']) and norm_el(x[2]['electorate']) == norm_el(t['electorate'] or t['party'])]
            if len(cc) > 1 and sur:
                cs = [x for x in cc if norm_surname(members[x[0]]['surname']) == sur]
                if cs:
                    cc = cs
            if len(cc) > 1:
                cs = [x for x in cc if x in c]
                if len(cs) == 1:
                    cc = cs
            if len(cc) == 1:
                c = cc
        if len(c) == 1:
            stats['matched'] += 1
            matched[(c[0][0], c[0][1])].append(t)
        elif len(c) == 0 and ed:
            cc = [x for x in rows if x[2]['start'] and x[2]['start'] <= ed and (x[2]['end'] is None or ed <= x[2]['end'])
                  and norm_el(x[2]['electorate']) == norm_el(t['electorate'])]
            if cc:
                stats['contained'] += 1
                for x in cc:
                    matched[(x[0], x[1])].append(t)
            else:
                stats['unmatched'] += 1
                unmatched.append(t)
        else:
            stats['ambiguous' if len(c) > 1 else 'unmatched'] += 1
            unmatched.append(t)
    json.dump(unmatched, open(os.path.join(BASE, 'record_la_unmatched.json'), 'w'), indent=0)
    return matched, stats


# ---------------------------------------------------------------- main
def main():
    former, current = download()
    members = load_members(former, current)
    service = {mid: build_service(m) for mid, m in members.items()}
    la_terms = parse_record_la()
    matched, stats = match_record_to_members(la_terms, members, service)
    print('record LA match stats:', dict(stats), file=sys.stderr)
    lc_terms = parse_record_lc()
    lc_matched, lc_stats = match_lc_record(lc_terms, members, service)
    print('record LC match stats:', dict(lc_stats), file=sys.stderr)

    svc_rows, mem_rows = [], []
    for mid, m in members.items():
        mins, offs = offices_of(m)
        rows = service[mid]
        houses = sorted(set(r['house'] for r in rows))
        for i, r in enumerate(rows):
            parties, reasons, notes, recs = [], [], [], []
            if r['house'] == 'Legislative Assembly':
                rec = [t for t in matched.get((mid, i), [])]
                for t in rec:
                    if t['party'] and t['party'] not in parties: parties.append(t['party'])
                    if t['left_reason'] and t['left_reason'] not in reasons: reasons.append(t['left_reason'])
                    if t['notes'] and t['notes'] not in notes: notes.append(t['notes'])
                    recs.append(f"{t.get('electorate_full') or t['electorate']} {t['elected']}–{t['left_date']} ({t['parliament']})".strip())
            else:
                rec = [t for t in lc_matched.get((mid, i), [])]
                for t in rec:
                    if t['left_reason'] and t['left_reason'] not in reasons: reasons.append(t['left_reason'])
                    if t.get('remarks') and t['remarks'] not in notes: notes.append(t['remarks'])
                    recs.append(f"{t.get('district','')} {t['entered']}–{t['left']}".strip())
                if r['electorate'] == '' and rec and rec[0].get('district'):
                    r = dict(r, electorate=rec[0]['district'])
            party = '; '.join(parties)
            party_src = 'Parliamentary Record Part 4' if party else ''
            if not party and m['party_record'] and (m['is_current'] or len(rows) == 1 or r is rows[-1]):
                party = m['party_record']; party_src = 'member profile'
            # ministries/offices overlapping this service row
            def overlap_list(items):
                out = []
                for p in m['positions']:
                    pass
                return out
            row_mins, row_offs = [], []
            for p in m['positions']:
                n = p['name']
                if n in (HOUSE_LA, HOUSE_LC) or n in HOUSE_LA_ALT or n in HOUSE_LC_ALT or n.startswith('Member for ') or is_committee(n, p['type']):
                    continue
                if not overlaps(p['start'], p['end'], r['start'], r['end']):
                    continue
                span = f"{n} ({iso(p['start'])} to {iso(p['end']) if p['end'] else 'current'})"
                if p['type'] == 'Ministries':
                    row_mins.append(span)
                elif OFFICE_RE.search(n):
                    row_offs.append(span)
            left_reason = '; '.join(reasons)
            if r['current'] or (m['is_current'] and r['end'] is None):
                left_reason = left_reason or 'Still a member'
            svc_rows.append({
                'member_id': mid,
                'surname': m['surname'],
                'name': m['first_name'],
                'title': m['title'],
                'is_current_member': 'yes' if m['is_current'] else 'no',
                'house': r['house'],
                'electorate': r['electorate'],
                'party': party,
                'party_source': party_src,
                'entered': iso(r['start']),
                'left': iso(r['end']),
                'left_reason': left_reason,
                'left_reason_notes': '; '.join(notes),
                'service_notes': r['notes'],
                'ministries_during_service': '; '.join(row_mins),
                'offices_during_service': '; '.join(row_offs),
                'record_terms': '; '.join(recs),
                'profile_url': m['profile_url'],
            })
        first = min((r['start'] for r in rows if r['start']), default=None)
        last_end = None if any(r['end'] is None for r in rows) else max((r['end'] for r in rows if r['end']), default=None)
        parties = []
        for i in range(len(rows)):
            for t in matched.get((mid, i), []):
                if t['party'] and t['party'] not in parties: parties.append(t['party'])
        if m['party_record'] and m['party_record'] not in parties:
            parties.append(m['party_record'])
        mem_rows.append({
            'member_id': mid,
            'title': m['title'],
            'name': m['first_name'],
            'preferred_name': m['preferred'],
            'surname': m['surname'],
            'display_name': m['display_name'],
            'gender': m['gender'],
            'date_of_birth': m['date_of_birth'],
            'date_of_death': m['date_of_death'],
            'status': 'Current' if m['is_current'] else (m['status'] or 'Former'),
            'is_current_member': 'yes' if m['is_current'] else 'no',
            'houses': '; '.join(houses),
            'electorates': '; '.join(dict.fromkeys(r['electorate'] for r in rows if r['electorate'])),
            'parties': '; '.join(parties),
            'party_activity_text': m['party_activity'],
            'first_entered': iso(first),
            'last_left': '' if m['is_current'] else iso(last_end),
            'service_summary': '; '.join(
                f"{r['house']}{' – ' + r['electorate'] if r['electorate'] else ''}: {iso(r['start'])} to {iso(r['end']) or ('current' if m['is_current'] else '?')}"
                for r in rows),
            'ministries': '; '.join(mins),
            'offices': '; '.join(offs),
            'profile_url': m['profile_url'],
        })

    import csv
    svc_rows.sort(key=lambda r: (r['surname'].lower(), r['name'].lower(), r['entered']))
    mem_rows.sort(key=lambda r: (r['surname'].lower(), r['name'].lower()))
    for fn, rows in [('nsw_members_service_history.csv', svc_rows), ('nsw_members_all.csv', mem_rows)]:
        with open(os.path.join(BASE, fn), 'w', newline='') as f:
            w = csv.DictWriter(f, fieldnames=list(rows[0].keys()))
            w.writeheader(); w.writerows(rows)
    try:
        from openpyxl import Workbook
        wb = Workbook()
        for k, (title, rows) in enumerate([('Members', mem_rows), ('Service history', svc_rows)]):
            ws = wb.active if k == 0 else wb.create_sheet()
            ws.title = title
            ws.append(list(rows[0].keys()))
            for r in rows:
                ws.append(list(r.values()))
            ws.freeze_panes = 'A2'
        wb.save(os.path.join(BASE, 'nsw_historical_members.xlsx'))
    except ImportError:
        pass
    c = collections.Counter(r['house'] for r in svc_rows)
    print('members:', len(mem_rows), 'current:', sum(1 for r in mem_rows if r['is_current_member'] == 'yes'))
    print('service rows by house:', dict(c))
    print('members by house:', dict(collections.Counter(r['houses'] for r in mem_rows)))

if __name__ == '__main__':
    main()
