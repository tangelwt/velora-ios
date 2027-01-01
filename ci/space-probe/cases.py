"""Prepare a test matrix from bundled and published scripts. No credentials or user data."""
from pathlib import Path
import json, re, subprocess, sys, time

def read(url):
    data = subprocess.check_output(['curl', '--fail', '--silent', '--show-error', '--max-time', '12', '--retry','1',url])
    return json.loads(data)['data']

out = Path(sys.argv[1])
cases = []
def add(key, detail, mode='normal', start=None, offset=0):
    role = key.split('-')[0]
    prefix = {'sua':'sua_217', 'vivienne':'vivienne217', 'odette':'odette_last_minute'}[role]
    nodes = {n['id']:n for n in detail['nodes']}
    pointer = start or detail.get('entryNodeId') or detail['start']
    steps = []
    while nodes[pointer]['stage'] != 'ending':
        opts = nodes[pointer]['options']
        assert len(opts)==3 and len(steps)<5
        select = (offset+len(steps))%3 if mode=='normal' else 0
        steps.append(dict(ids=[prefix+'.'+pointer+'.'+o['id'] for o in opts],texts=[o['text']['en'] for o in opts],index=select))
        pointer=opts[select]['next']
    cases.append(dict(key=key,mode=mode,start=start or '',steps=steps,prefix=prefix))

root=Path('Packages/ChatXCore/Sources/ChatXCore/Resources')
for name in ['vivienne_217','sua_217','odette_last_minute']:
    data=json.loads((root/(name+'.json')).read_text())
    add(name.split('_')[0],data)
    if name=='vivienne_217':
        add('vivienne',data,'resume','close')
        add('vivienne',data,'silent','meaning')
base='https://www.velora.black/v1/space-episodes'
if len(sys.argv)>2:
    episodes=[json.loads(p.read_text())['data'] for p in sorted(Path(sys.argv[2]).glob('*-*.json'))]
else:
    episodes=[]
    try:
        for item in read(base)['items'][:18]:
            key=item['episodeId']
            assert re.fullmatch(r'(sua|vivienne|odette)-[a-z0-9-]+',key)
            detail=read(base+'/'+key+'?version='+str(int(item['version'])))
            assert detail['episodeId']==key
            episodes.append(detail)
            time.sleep(.15)
    except Exception as exc:
        print("Manifest unavailable; report partial coverage:",exc)
for i, detail in enumerate(episodes):
    key=detail['episodeId']
    (out/('probe-'+key+'.json')).write_text(json.dumps(detail))
    add(key,detail,offset=i)
    if key=='sua-row-seven':
        add(key,detail,'resume','left')
        add(key,detail,'late')
(out/'matrix.json').write_text(json.dumps(cases))
print('UI matrix:',len(cases),'runs;',len(episodes),'published stories')
