#!/bin/bash
set -euo pipefail
tmp=$(mktemp -d)
swiftc -frontend -parse App/*.swift
swiftc App/Core.swift Tests/main.swift -o "$tmp/check"
"$tmp/check"
node Tests/probe.cjs
python3 -B - <<'PY'
from Tools.summary import rows
events = [dict(run=1, ms=n*100, event=e) for n,e in enumerate(
    ['command.test','playResolved','webkitReturned','tap.pip','pip.active','owner.correct','cleanup'])]
assert list(rows(dict(events=events))) == [['1','-','400','yes','correct','600']]
print('Summary OK')
PY
