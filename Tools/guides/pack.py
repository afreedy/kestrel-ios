#!/usr/bin/env python3
"""Makes iOS/App/Guides/*.json from recorded Settings pages, our own cards and the
names of Windows' settings pages.

  pack.py VERSION RECORDING.jsonl [...] --ipad RECORDING.jsonl --windows launch-settings.md

The Windows addresses come from Microsoft's windows-dev-docs (CC BY 4.0, see NOTICE)."""
import json, re, sys
from pathlib import Path
from cards import CARDS, SAY, WIN
out = Path(__file__).resolve().parents[2] / 'iOS/App/Guides'
args, kinds, now = sys.argv[1:], {'iphone': [], 'ipad': [], 'windows': []}, 'iphone'
version = args.pop(0)
for arg in args:
    if arg.startswith('--'): now = arg[2:]
    else: kinds[now].append(arg)

# Long lists of things rather than settings, and pages about this one device.
skip_pages = re.compile(r'Fonts >|Dictionary|Serial|Certificate|iOS Version|Language >|Akan|Dictation Shortcut|Display Mode|> Content$|> Scrolling|> Font$|> Size$|System Services|> Siri$|Text Replacement$|One-Handed')
odd = re.compile(r'^(Off|On|\d.*|Name|Akan|English.*|Welcome.*|Capsule.*|.*framework.*|Add New.*|Region|Calendar|.{46,}|Siri)$')

def recorded(files):
    pages = {}
    for file in files:
        for line in open(file):
            page = json.loads(line)
            # An iPhone describes the page that slid over this one too. These end here.
            labels = [r['label'] for r in page['rows']]
            if page['path'] == ['General'] and 'VPN & Device Management' in labels: page['rows'] = page['rows'][:labels.index('VPN & Device Management') + 1]
            pages[' > '.join(page['path'])] = page
    found = {}
    for name, page in pages.items():
        if skip_pages.search(name) or not page['path']: continue
        # A page opened over another still describes the one below it.
        below = {r['label'] for r in pages.get(' > '.join(page['path'][:-1]), {'rows': []})['rows']} if len(page['path']) > 1 else set()
        # A sheet that adds nothing still shows the page under it.
        if below and len({r['label'] for r in page['rows']} & below) >= 0.8 * len(below): page = {**page, 'rows': []}
        add(found, page['path'][-1], page['path'][:-1] + [page['path'][-1]], 'page')
        for row in page['rows']:
            label = row['label'].replace('\u02bc', '’').strip()
            if row['kind'] not in ('switch', 'page', 'slider') or odd.match(label) or label == page['path'][-1]: continue
            if row['label'] in below: continue
            if skip_pages.search(' > '.join(page['path'] + [label])): continue
            add(found, label, page['path'] + [label], row['kind'])
    return list(found.values())
def add(found, goal, path, kind):
    path = [p.strip() for p in path]
    found.setdefault(' > '.join(path), {'goal': goal, 'path': path, 'kind': kind} | ({'say': SAY[goal]} if goal in SAY else {}))

def cards(letter):
    made = []
    for systems, goal, app, path, kind, how, say in CARDS:
        if letter not in systems: continue
        card = {'goal': goal} | ({'app': app} if app != 'Settings' else {}) | ({'path': path} if path else {}) | ({'kind': kind} if kind else {}) | ({'how': how} if how else {}) | {'say': say}
        if letter == 'T' and goal == 'Ringtone': card['path'] = ['Sounds', 'Ringtone']
        made.append(card)
    return made

def windows(file):
    text, made = Path(file).read_text(), []
    known = set(re.findall(r'`ms-settings:([a-z0-9-]+)`', text))
    for address, (goal, say) in WIN.items():
        if address not in known: print('Not listed by Microsoft, left out:', address); continue
        made.append({'goal': goal, 'kind': 'page', 'open': 'ms-settings:' + address, 'say': say})
    return made

def write(system, name, version, guides):
    seen, kept = set(), []
    for guide in guides:
        key = (guide.get('app', 'Settings'), *guide.get('path', []), guide['goal'])
        if key not in seen: seen.add(key); kept.append(guide)
    lines = ',\n'.join(json.dumps(g, ensure_ascii=False, sort_keys=True) for g in kept)
    out.mkdir(exist_ok=True)
    (out / f'guides-{name}.json').write_text(f'{{"system":"{system}","version":"{version}","guides":[\n{lines}\n]}}\n')
    print(name, len(kept))

write('iPhone', 'iphone', version, cards('P') + recorded(kinds['iphone']))
write('iPad', 'ipad', version, cards('T') + recorded(kinds['ipad']))
write('Mac', 'mac', '', cards('M'))
write('Windows', 'windows', '', cards('W') + windows(kinds['windows'][0]))
