"""Print only counters and fixed labels. Never reflect trace strings to stdout."""
import json
import sys
from collections import defaultdict

def rows(trace):
    groups = defaultdict(list)
    for e in trace['events']:
        if type(e.get('run')) is int and e['run'] > 0 and type(e.get('ms')) is int:
            groups[e['run']].append(e)
    for run, events in groups.items():
        def first(name):
            return next((e['ms'] for e in events if e['event'] == name), None)
        command = next((e['ms'] for e in events if e['event'].startswith('command.')), None)
        def since(name):
            t = first(name)
            return '-' if t is None or command is None else str(t - command)
        pip = first('pip.active')
        tapped = any(e['event'] in ['tap.play','tap.pip'] and (pip is None or e['ms'] <= pip)
                     for e in events)
        observation = 'wrong' if first('owner.wrong') is not None else (
            'correct' if first('owner.correct') is not None else '?')
        yield [str(run), since('advanced'), since('pip.active'), 'yes' if tapped else '-',
               observation, since('cleanup')]

if __name__ == '__main__':
    with open(sys.argv[1],encoding='utf-8') as f:
        data = json.load(f)
    if data.get('dropped'):
        print('Partial trace')
    print('run advanced_ms pip_ms manual owner cleanup_ms')
    for row in rows(data):
        print(*row)
