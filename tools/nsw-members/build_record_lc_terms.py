"""Group parsed Part 3 lines into one record per LC term."""
import json, re, collections
R = json.load(open('lc_lines.json'))

def starts_term(r):
    lay = r['layout']
    if lay in ('A', 'B1'): return bool(re.search(r'\d{4}', r.get('appointed', '')))
    if lay == 'B2': return bool(re.search(r'\d{4}', r.get('elected', '')))
    if lay == 'C': return bool(re.search(r'\d{4}', r.get('writ', '') + r.get('took_seat', '') + r.get('ceased', '')))
    return bool(re.search(r'\d{4}', r.get('elected', '') + r.get('commenced', '') + r.get('ceased', '')))

terms = []
cur = None
prev_member_key = None
for r in R:
    key = (r['member'], r['layout'])
    if starts_term(r):
        cur = {'layout': r['layout'], 'member': r['member'], 'name_extra': [], 'lines': [r], 'page': r['page']}
        terms.append(cur)
    elif cur is not None and r['member'] == cur['member']:
        cur['lines'].append(r)
        if r.get('name_text') and not r.get('new_member'):
            cur['name_extra'].append(r['name_text'])
    else:
        cur = None

out = []
for t in terms:
    ls = t['lines']; lay = t['layout']
    def join(col):
        return ' '.join(x.get(col, '') for x in ls if x.get(col, '')).strip()
    remarks = join('remarks')
    if lay in ('A', 'B1', 'B2'):
        entered = ls[0].get('appointed') or ls[0].get('elected') or ''
        m = re.match(r'^(.*?)\s*[,.]?\s*((?:\d{1,2}\s+)?[A-Z][a-z]+\.?,?\s+\d{4})?\.?$', remarks)
        reason = remarks
        left = ''
        mm = re.search(r'((?:\d{1,2}\s+)?[A-Z][a-z]+\.?,?\s+\d{4})', remarks)
        if mm: left = mm.group(1)
        district = join('district') if lay == 'B2' else ''
    else:
        entered = ls[0].get('took_seat') or ls[0].get('commenced') or ls[0].get('writ') or ls[0].get('elected') or ''
        left = ls[0].get('ceased', '') or join('ceased')
        reason = join('cause')
        district = ''
    reason = re.sub(r'[\s.]+$', '', re.sub(r'\s*\.\s*\.\s*(\.\s*)*', ' ', reason)).strip(' .,')
    out.append({
        'layout': lay, 'record_name': t['member'], 'district': district,
        'entered': entered, 'elected': ls[0].get('elected', ''), 'writ': ls[0].get('writ', ''),
        'left': left, 'left_reason': reason, 'remarks': remarks if lay not in ('A', 'B1', 'B2') else '',
        'page': t['page'],
    })
json.dump(out, open('lc_terms.json', 'w'), indent=0)
print('terms', len(out), collections.Counter(o['layout'] for o in out))
print(collections.Counter(re.sub(r'\d+', 'N', o['left_reason'])[:50] for o in out).most_common(40))
