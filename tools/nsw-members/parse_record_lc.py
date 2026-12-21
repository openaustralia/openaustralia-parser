"""Parse NSW Parliamentary Record Part 3 (Legislative Council rolls) into term rows."""
import re, html, json, collections

def pages(fn): return open(fn).read().split('<page ')[1:]
def words(p):
    return [dict(x0=float(a), y0=float(b), x1=float(c), t=html.unescape(w))
            for a, b, c, d, w in re.findall(r'<word xMin="([\d.]+)" yMin="([\d.]+)" xMax="([\d.]+)" yMax="([\d.]+)">([^<]*)</word>', p)]

def lines_of(ws):
    out = []
    for w in sorted(ws, key=lambda w: (w['y0'], w['x0'])):
        if out and abs(out[-1][0]['y0'] - w['y0']) < 3: out[-1].append(w)
        else: out.append([w])
    return [sorted(l, key=lambda w: w['x0']) for l in out]

DOTS = re.compile(r'^[.…_]+$')
DATE_RE = re.compile(r'\d{1,2}\s+[A-Z][a-z]+\.?,?\s+\d{4}')

# layout: (name_max, col bounds list as (start, name)), expressed by word x0
LAYOUTS = {
    'A':  dict(name_max=183, cols=[(183, 'appointed'), (232, 'office'), (348, 'office_dates'), (405, 'remarks')], start='appointed'),
    'B1': dict(name_max=222, cols=[(222, 'appointed'), (270, 'office'), (393, 'office_dates'), (450, 'remarks')], start='appointed'),
    'B2': dict(name_max=150, cols=[(150, 'district'), (255, 'elected'), (298, 'office'), (393, 'office_dates'), (448, 'remarks')], start='elected'),
    'C':  dict(name_max=185, cols=[(185, 'writ'), (236, 'took_seat'), (286, 'ceased'), (334, 'cause'), (405, 'remarks')], start='took_seat'),
    'D':  dict(name_max=172, cols=[(172, 'elected'), (222, 'term'), (262, 'commenced'), (312, 'ceased'), (360, 'cause'), (410, 'remarks')], start='commenced'),
    'E':  dict(name_max=180, cols=[(180, 'elected'), (240, 'parliament'), (290, 'commenced'), (350, 'ceased'), (400, 'cause'), (458, 'remarks')], start='commenced'),
}

def layout_for(page_no, text):
    if page_no <= 3: return 'A'
    if page_no <= 5: return 'B1'
    if page_no <= 9: return 'B2'
    if page_no <= 28: return 'C'
    if page_no <= 41: return 'D'
    if page_no == 42: return None
    return 'E'

def parse(fn):
    rows = []
    member = None
    for pi, p in enumerate(pages(fn)):
        pno = pi + 1
        ws = words(p)
        text = ' '.join(w['t'] for w in ws)
        lay = layout_for(pno, text)
        if lay is None: continue
        L = LAYOUTS[lay]
        ls = lines_of(ws)
        # data begins after the column header block: find first line with a name in caps at left margin
        started = False
        for ln in ls:
            y = ln[0]['y0']
            if y > 800: continue
            first = ln[0]
            line_text = ' '.join(w['t'] for w in ln)
            if not started:
                if first['x0'] < 75 and re.match(r'^[A-Z*][A-Z\'’-]{2,}', first['t']) and not line_text.startswith(('ALPHABETICAL', 'PART', 'NOTE', 'APPOINTED', 'FROM')):
                    started = True
                else:
                    continue
            if line_text.startswith('Part ') or re.match(r'^\d+$', first['t']) and len(ln) < 3:
                continue
            cols = collections.defaultdict(list)
            name_words = []
            for w in ln:
                if DOTS.match(w['t']):
                    continue
                if w['x0'] < L['name_max'] and not (w['x0'] > 150 and lay == 'B2'):
                    name_words.append(w['t']); continue
                col = None
                for start, cname in L['cols']:
                    if w['x0'] >= start - 6: col = cname
                cols[col].append(w['t'])
            name = ' '.join(name_words).strip()
            rec = {c: ' '.join(cols.get(c, [])).strip() for _, c in L['cols']}
            is_new_member = bool(name) and re.match(r'^[A-Z*][A-Z\'’-]{1,}', name.split()[0]) and ',' in name + ' ' and not name.startswith('(')
            has_dates = any(DATE_RE.search(v) or re.search(r'\d{4}', v) for k, v in rec.items() if k not in ('remarks', 'office', 'term', 'parliament'))
            if is_new_member:
                member = name
            rec.update(member=member, name_text=name, layout=lay, page=pno, y=round(y, 1), new_member=is_new_member)
            rows.append(rec)
    return rows

if __name__ == '__main__':
    rows = parse('part-3.bbox')
    json.dump(rows, open('lc_lines.json', 'w'), indent=0)
    print(len(rows), 'lines')
