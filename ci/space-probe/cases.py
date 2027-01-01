"""Prepare a test matrix from bundled and published scripts. No credentials or user data."""
from pathlib import Path
import json, re, subprocess, sys, time

def read(url):
    data = subprocess.check_output(['curl', '--fail', '--silent', '--show-error', '--max-time', '12', '--retry','1',url])
    return json.loads(data)['data']

out = Path(sys.argv[1])
cases = []
def add(key, detail, mode='replay', start=None, offset=0):
    role = key.split('-')[0]
    prefix = {'sua':'sua_217', 'vivienne':'vivienne217', 'odette':'odette_last_minute'}[role]
    nodes = {n['id']:n for n in detail['nodes']}
    pointer = start or detail.get('entryNodeId') or detail['start']
    steps = []
    while nodes[pointer]['stage'] != 'ending':
        opts = nodes[pointer]['options']
        assert len(opts)==3 and len(steps)<5
        select = (offset+len(steps))%3 if mode in ('normal','replay') else 0
        steps.append(dict(ids=[prefix+'.'+pointer+'.'+o['id'] for o in opts],texts=[o['text']['en'] for o in opts],index=select))
        pointer=opts[select]['next']
    cases.append(dict(key=key,mode=mode,start=start or '',steps=steps,prefix=prefix))

root=Path('Packages/ChatXCore/Sources/ChatXCore/Resources')
data=json.loads((root/'vivienne_217.json').read_text())
add('vivienne',data,'opening')
add('vivienne',data,'closing','meaning')
add('vivienne',data,'second','close')
(out/'matrix.json').write_text(json.dumps(cases))
