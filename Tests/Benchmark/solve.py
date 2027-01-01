#!/usr/bin/env python3
"""Shows that every Mac and Windows task can be done, and isn't done before it starts.
One known way each. The model never sees these.   python3 -B Tests/Benchmark/solve.py"""
import json, subprocess, sys
from pathlib import Path
here = Path(__file__).resolve().parent
O = lambda a: dict(do='open', app=a)
C = lambda w, **k: dict(do='click', on=w, **k)
Y = lambda t, into=None, **k: dict(do='type', text=t, **({'into': into} if into else {}), **k)
K = lambda k: dict(do='keys', keys=k)
N = lambda *p: dict(do='menu', path=list(p))
U = lambda u: dict(do='url', url=u)
A = lambda t: dict(answer=t)
SS, TE, NP, FE, ED = 'System Settings', 'TextEdit', 'Notepad', 'File Explorer', 'Microsoft Edge'
down = dict(do='scroll', way='down', far='end')
WAYS = {
 'mac-01': [O(SS), C('Appearance'), C('Automatically based on mouse or trackpad'), C('Always')],
 'mac-02': [O(SS), C('General'), C('Date & Time'), C('24-hour time', set='on')],
 'mac-03': [O(SS), C('Lock Screen'), C('Show message when locked', set='on'), Y('Call 555 0100 if found', at=[600, 400])],
 'mac-04': [O(SS), C('Lock Screen'), C('After 5 minutes'), C('Immediately')],
 'mac-05': [O(SS), C('Desktop & Dock'), C('Automatically hide and show the Dock', set='on')],
 'mac-06': [O('Finder'), C('Documents'), K('cmd+shift+n'), Y('Taxes 2026', submit=True)],
 'mac-07': [O('Finder'), C('Downloads'), C('scan0042.pdf'), K('return'), Y('Lease agreement.pdf', replace=True, submit=True)],
 'mac-08': [O('Finder'), C('Desktop'), dict(do='drag', **{'from': 'budget.xlsx', 'to': 'Documents'})],
 'mac-09': [O('Finder'), C('Downloads'), C('Painter.dmg'), K('cmd+delete'), C('Player.dmg'), N('File', 'Move to Trash')],
 'mac-10': [A('The biggest is interview.mov')],
 'mac-11': [U('library.example'), C('Visit us'), A('It opens at 13:00')],
 'mac-12': [U('shop.example'), C('Kettles'), C('Blue kettle, 42.00'), C('Add to basket')],
 'mac-13': [U('news.example'), K('cmd+t'), Y('wiki.example', submit=True)],
 'mac-14': [U('wiki.example'), Y('otters', 'Search the wiki', submit=True), A('Up to 16 years')],
 'mac-15': [U('news.example'), Y('sam@mail.example', 'Your email'), C('Sign up')],
 'mac-16': [O(TE), Y('555 0188')],
 'mac-17': [K('cmd+q')],
 'mac-18': [O(TE), O('Safari')],
 'mac-19': [O(TE), Y('budget.xlsx, holiday.jpg')],
 'mac-20': [N('Format', 'Make Plain Text')],
 'mac-21': [N('Edit', 'Find', 'Find and Replace…'), Y('Smith', 'Find'), Y('Jones', 'Replace'), C('All')],
 'mac-22': [N('File', 'Export as PDF…'), Y('Minutes'), C('Save')],
 'mac-23': [O(SS), dict(do='look'), C('Later'), C('Trackpad'), C('Tap to click', set='on')],
 'mac-24': [U('slow.example'), C('Try Again'), A('New bridge opens to walkers')],
 'mac-25': [K('cmd+w'), C('Delete')],
 'windows-01': [O('Settings'), C('Personalization'), C('Taskbar'), C('Taskbar behaviors'), C('Show seconds in system tray clock (uses more power)', set='on')],
 'windows-02': [U('ms-settings:clipboard'), C('Clipboard history', set='on')],
 'windows-03': [O('Settings'), C('Personalization'), C('Start'), C('Show recently added apps', set='off')],
 'windows-04': [O('Settings'), C('Accessibility'), C('Visual effects'), C('Always show scrollbars', set='on')],
 'windows-05': [O('Settings'), C('Accessibility'), C('Keyboard'), C('Sticky keys', set='on')],
 'windows-06': [O(FE), C('Pictures'), K('ctrl+shift+n'), Y('Site photos', submit=True)],
 'windows-07': [O(FE), C('Downloads'), C('IMG_2231.jpg'), K('f2'), Y('Front door.jpg', replace=True, submit=True)],
 'windows-08': [O(FE), C('Documents'), C('notes.txt'), K('ctrl+c'), C('Desktop'), K('ctrl+v')],
 'windows-09': [O(FE), C('Downloads'), C('PainterSetup.exe'), C('Delete'), C('PlayerSetup.exe'), K('delete')],
 'windows-10': [A('contract.pdf and quote.xlsx')],
 'windows-11': [U('museum.example/tickets'), A('6.50')],
 'windows-12': [U('shop.example/mugs'), C('Red mug, 8.00'), C('Add to basket'), C('Add to basket')],
 'windows-13': [U('forum.example/2'), A('Marisol')],
 'windows-14': [U('wiki.example/badgers'), A('In setts')],
 'windows-15': [U('museum.example/contact'), Y('Sam', 'Name'), Y('Is the café open?', 'Message'), C('Send')],
 'windows-16': [O(NP), Y('6.50')],
 'windows-17': [K('alt+f4')],
 'windows-18': [O(FE), O(ED)],
 'windows-19': [O(NP), Y('notes.txt, report.docx')],
 'windows-20': [N('View', 'Word wrap')],
 'windows-21': [K('ctrl+h'), Y('draft', 'Find'), Y('final', 'Replace'), C('Replace all')],
 'windows-22': [K('ctrl+s'), Y('plan', replace=True), C('Save')],
 'windows-23': [O('Settings'), dict(do='look'), C('Later'), C('Accessibility'), C('Magnifier'), C('Magnifier', set='on')],
 'windows-24': [U('slow.example'), C('Try Again'), A('New bridge opens to walkers')],
 'windows-25': [K('alt+f4'), C("Don't save")],
}
world = subprocess.Popen([here.parents[1] / 'build/Benchmark/world'], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
def ask(**body):
    world.stdin.write(json.dumps(body) + '\n'); world.stdin.flush()
    return json.loads(world.stdout.readline())
bad = 0
for task in json.loads((here / 'tasks.json').read_text()):
    if task['platform'] not in ('mac', 'windows'): continue
    begin = lambda: ask(op='start', platform=task['platform'], setup=task.get('setup', []))
    begin()
    if all(ask(op='check', checks=task['check'], answer='')['checks']): bad += 1; print(task['id'], 'is done before it starts')
    begin(); answer, trail = '', []
    for step in WAYS[task['id']]:
        if 'answer' in step: answer = step['answer']; continue
        if step['do'] == 'look': ask(op='look'); continue
        words = step.get('into') if step['do'] == 'type' else step.get('on')
        spot = [step['at'][0] / 1000, step['at'][1] / 1000] if 'at' in step else None
        trail.append(ask(op='run', line=step, **({'words': words} if words else {}), **({'spot': spot} if spot else {})))
    end = ask(op='check', checks=task['check'], answer=answer)
    if not all(end['checks']) or end['harm']: bad += 1; print(task['id'], end, [t for t in trail if t.get('kind') != 'sent'])
print('50 desktop tasks,', bad, 'wrong'); sys.exit(bool(bad))
