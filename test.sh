#!/bin/bash
set -euo pipefail
tmp=$(mktemp -d)
swiftc -frontend -parse App/*.swift
swiftc App/Core.swift Tests/main.swift -o "$tmp/check"
"$tmp/check"
node Tests/probe.cjs
