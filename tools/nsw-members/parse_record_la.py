"""Parse NSW Parliamentary Record Part 4 (LA alphabetical roll) into terms."""
import re, html, json, sys, collections

def pages(fn): return open(fn).read().split('<page ')[1:]
def words(p):
    return [dict(x0=float(a), y0=float(b), x1=float(c), y1=float(d), t=html.unescape(w))
            for a,b,c,d,w in re.findall(r'<word xMin="([\d.]+)" yMin="([\d.]+)" xMax="([\d.]+)" yMax="([\d.]+)">([^<]*)</word>', p)]

PARTY_WORDS = {'Free','Trade','Labor','Labour','Lib','Lib.','A.L.P.','A.L.P','Nat.','Nat','Ind.','Ind','Protect.','Prog.','Prog','C.P.','U.A.P.','N.P.','Fed.','Ref.','Dem.','N.C.P.','U.C.P.','Greens','S.F.F.'}
COLS = ['name','party','electorate','elected','parliament','office','office_dates','left_reason','left_date']

def parse(fn):
    out = []
    footnotes = {}
    for pi, p in enumerate(pages(fn)):
        ws = words(p)
        # header anchors
        aff = [w for w in ws if w['t'] == 'Affiliation']
        if not aff: continue
        party_x = aff[0]['x0']
        HT = aff[0]['y0'] + 12
        HB = aff[0]['y1'] + 6
        name_hdr = [w for w in ws if w['t'] == 'Name' and abs(w['y0']-aff[0]['y0']) < 15]
        name_x = name_hdr[0]['x0'] if name_hdr else 72
        dist = [w for w in ws if w['t'] == 'District'][0]['x0']
        elec = min(w['x0'] for w in ws if w['t'] == 'Election') - 22
        parl = [w for w in ws if w['t'] == 'Parliament' and w['y0'] < HT][0]['x0']
        office = [w for w in ws if w['t'] == 'Office' and w['y0'] < HT]
        office_x = min(w['x0'] for w in office) if office else parl + 30
        hdr_bottom = HB
        # footnotes start
        foot_y = 521
        # footnotes: lines near the bottom starting with a footnote number at the left margin
        lines_all = []
        for w in sorted([w for w in ws if w['y0'] > HB and w['y0'] < 530], key=lambda w: (w['y0'], w['x0'])):
            if lines_all and abs(lines_all[-1][0]['y0'] - w['y0']) < 3: lines_all[-1].append(w)
            else: lines_all.append([w])
        foot_start = 521
        for ln in lines_all:
            ln = sorted(ln, key=lambda w: w['x0'])
            if ln[0]['y0'] > 480 and ln[0]['x0'] < 80 and re.fullmatch(r'\d{1,3}', ln[0]['t']):
                foot_start = min(foot_start, ln[0]['y0'] - 2)
        foot_y = foot_start
        data = [w for w in ws if w['y0'] > HB and w['y0'] < foot_y]
        foots = [w for w in ws if foot_y <= w['y0'] < 530]
        vac = [w for w in ws if w['t'] == 'Vacation']
        manner = [w for w in ws if w['t'] in ('manner', 'In')]
        m_x = min(w['x0'] for w in manner) - 8 if manner else 672
        seat = [w for w in ws if w['t'] == 'Seat' and w['y0'] < HT]
        S = dist - 257.2  # shift relative to A-L layout
        # fixed boundaries measured from word positions (A-L coordinates), shifted by the name column offset
        base = [(b_party_unused if False else 183.5, 'name'), (222, 'party'), (300, 'electorate'), (368, 'elected'),
                (404, 'parliament'), (560, 'office'), (678.5, 'office_dates'), (718, 'left_reason')]
        bounds = []
        prev = -1
        for edge, c in base:
            bounds.append((prev, edge + S)); prev = edge + S
        bounds.append((prev, 9999))
        def col(w):
            for i,(a,b) in enumerate(bounds):
                if w['x0'] >= a and w['x0'] < b: return COLS[i]
            return COLS[-1]
        # lines
        lines = []
        for w in sorted(data, key=lambda w: (w['y0'], w['x0'])):
            if lines and abs(lines[-1][0]['y0'] - w['y0']) < 3: lines[-1].append(w)
            else: lines.append([w])
        for ln in lines:
            cells = collections.defaultdict(list)
            for w in sorted(ln, key=lambda w: w['x0']):
                cells[col(w)].append(w['t'])
            # long names can run into the party column: move trailing party words out of the name
            nm = cells.get('name', [])
            k = len(nm)
            while k > 0 and nm[k-1].strip('.,') in PARTY_WORDS:
                k -= 1
            if k < len(nm) and k > 0:
                cells['party'] = nm[k:] + cells.get('party', [])
                cells['name'] = nm[:k]
            rec = {c: ' '.join(cells.get(c, [])) for c in COLS}
            rec['page'] = pi + 1
            rec['y'] = round(ln[0]['y0'], 1)
            out.append(rec)
        # footnotes
        fl = []
        for w in sorted(foots, key=lambda w: (w['y0'], w['x0'])):
            if fl and abs(fl[-1][0]['y0'] - w['y0']) < 3: fl[-1].append(w)
            else: fl.append([w])
        for ln in fl:
            txt = ' '.join(w['t'] for w in sorted(ln, key=lambda w: w['x0']))
            m = re.match(r'^(\d+)\s+(.*)', txt)
            if m: footnotes[m.group(1)] = m.group(2)
            elif footnotes: 
                k = list(footnotes)[-1]; footnotes[k] += ' ' + txt
    return out, footnotes

if __name__ == '__main__':
    recs = []; foots = {}
    for fn in sys.argv[1:]:
        r, f = parse(fn); recs += r; foots.update(f)
    json.dump({'lines': recs, 'footnotes': foots}, open('la_lines.json', 'w'), indent=0)
    print(len(recs), 'lines', len(foots), 'footnotes')
