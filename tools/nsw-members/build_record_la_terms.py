"""Group parsed Part 4 lines into one record per LA term (election)."""
import json, re, collections

d = json.load(open('la_lines.json'))
L = d['lines']; FOOT = d['footnotes']

def is_term(r):
    return bool(re.search(r'\d', r['elected'])) and not r['electorate'].startswith('Member of the Legislative')

terms = []
cur_member = None   # dict with name parts
member_party = ''
i = 0
n = len(L)
# Precompute: a member block starts at a line with a name containing a comma (surname, given)
def starts_member(r):
    return bool(r['name']) and ',' in r['name']

blocks = []
member = None
term = None
prev = None
HON = {'kt','kcmg','cmg','kbe','cbe','obe','mbe','am','ao','oam','qc','kc','dso','mc','vd','ed','mla','junior','jnr','snr','mp'}
def is_start(r, prev):
    nm = re.sub(r'^[*\d\s]+', '', r['name']).strip()
    if not nm:
        return False
    newpage = prev is not None and prev['page'] != r['page']
    if prev is None:
        return True
    if not newpage and (r['y'] - prev['y']) < 16:
        return False  # continuation line inside a block (wrapped name, degrees, repeated surname)
    if not newpage:
        return True
    if newpage:
        head0 = nm.split(',', 1)[0].strip()
        if ',' in nm and head0[:1].isupper() and not re.fullmatch(r'([A-Z]\.){1,6}[A-Za-z]*\.?', head0.replace(' ', '')):
            return True
        if ',' not in nm and not re.search(r'\d', nm) and nm[:1].isupper() and not nm.startswith('Also'):
            return True
        return False
    # same block: continuation lines carry degrees/honours or the rest of a wrapped name
    if ',' not in nm:
        return False
    head = nm.split(',', 1)[0].strip()
    toks = [re.sub(r'[^a-z]', '', t.lower()) for t in head.split()]
    if all((t in HON or t == '') for t in toks):
        return False
    if head[:1].islower() or '(' in head:
        return False
    if re.fullmatch(r'([A-Z]\.){1,6}[A-Za-z]*\.?', head.replace(' ', '')) or re.search(r'\b(Dip|Grad|Hons|Bldg)\b', head):
        return False
    # a repeated surname on a later term line of the same person
    if member is not None:
        first = re.sub(r'^[*\d\s]+', '', member['name_lines'][0]).split(',', 1)[0].strip().lower()
        if head.lower() == first:
            return True
        return True
    return True

for k, r in enumerate(L):
    if is_start(r, prev):
        member = {'name_lines': [re.sub(r'^[*\d\s]+', '', r['name'])], 'terms': [], 'start': k}
        blocks.append(member)
        term = None
    elif member is not None and r['name']:
        member['name_lines'].append(r['name'])
    prev = r
    if member is None:
        continue
    if is_term(r):
        term = {'member': member, 'lines': [r]}
        member['terms'].append(term)
    elif term is not None:
        term['lines'].append(r)

out = []
for m in blocks:
    name = ' '.join(m['name_lines'])
    last_party = ''
    last_elect = ''
    for t in m['terms']:
        ls = t['lines']
        first = ls[0]
        party = next((x['party'] for x in ls if x['party']), '')
        if not party and first['name']:
            mm = re.search(r'\s((?:Ind\.\s+)?(?:A\.L\.P\.?|Lib\.?|Nat\.|Labor|C\.P\.|N\.P\.|Ind\.|Greens))$', first['name'])
            if mm: party = mm.group(1)
        if party: last_party = party
        else: party = last_party
        elect = first['electorate'] or next((x['electorate'] for x in ls if x['electorate']), '')
        if party and not elect and not re.search(r'\d', party):
            elect, party = party, last_party if last_party != party else ''
        party = re.sub(r'\s+\d+$', '', party).strip()
        if party in ('.', 'FACE'): party = ''
        reason_parts = []
        left_date = ''
        offices = []
        cur_off = None
        for x in ls:
            if x['left_reason']: reason_parts.append(x['left_reason'])
            if x['left_date'] and not left_date: left_date = x['left_date']
            if x['office']:
                if cur_off and (x['office'].startswith('and ') or not x['office_dates']):
                    cur_off['office'] += ' ' + x['office']
                    if x['office_dates']: cur_off['dates'] = (cur_off['dates'] + ' ' + x['office_dates']).strip()
                else:
                    cur_off = {'office': x['office'], 'dates': x['office_dates']}
                    offices.append(cur_off)
            elif x['office_dates'] and cur_off:
                cur_off['dates'] = (cur_off['dates'] + ' ' + x['office_dates']).strip()
            elif x['office_dates'] and not cur_off:
                cur_off = {'office': '', 'dates': x['office_dates']}
                offices.append(cur_off)
        reason = ' '.join(reason_parts).strip()
        notes = []
        def repl(mo):
            notes.append(FOOT.get(mo.group(1), ''))
            return ''
        reason = re.sub(r'\s*\b(\d{1,3})\b\s*$', repl, reason).strip()
        left_date_clean = left_date
        m2 = re.match(r'^(\d{1,3})\s+(\d{1,2}\s+\w+\.?,?\s+\d{4})$', left_date.strip())
        if m2:
            notes.append(FOOT.get(m2.group(1), '')); left_date_clean = m2.group(2)
        out.append({
            'block': m['start'],
            'record_name': name, 'party': party, 'electorate': elect, 'elected': first['elected'],
            'parliament': first['parliament'], 'left_reason': reason, 'left_date': left_date_clean,
            'notes': ' '.join(n for n in notes if n),
            'offices': '; '.join((o['office'] + (' (' + o['dates'] + ')' if o['dates'] else '')).strip() for o in offices),
            'page': first['page'],
        })

json.dump(out, open('la_terms.json', 'w'), indent=0)
print('member blocks', len(blocks), 'terms', len(out))
print(collections.Counter(re.sub(r'\d+', 'N', t['left_reason']) for t in out).most_common(25))
for t in out[:12]: print(t)
