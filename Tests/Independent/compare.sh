#!/usr/bin/env bash
# Use an isolated directory. The two programs can also be run again after compilation.
set -euo pipefail
base=22a795bbfd366596734fd9e3d9fb27d03b31b6dc
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
for ref in "$base" WORKTREE; do
    mkdir "$work/$ref"
    for f in Models Diagnostics DataBackup VaultStorage; do
        path=MiniBrowserCC/$f.swift
        dst="$work/$ref/$f.swift"
        if [[ $ref == WORKTREE ]]; then cp "$path" "$dst"; else git show "$ref:$path" > "$dst"; fi
    done
    extra=()
    if [[ $(uname) == Linux ]]; then
        sed -i '/^import SwiftUI/d;/^import CryptoKit/d' "$work/$ref/Models.swift"
        extra=(Tests/CorePerformance/Linux.swift -lcrypto)
    else
        extra=(MiniBrowserCC/CCCLBImage.swift)
    fi
    swiftc -O "$work/$ref/"*.swift "${extra[@]}" Tests/Independent/Probe.swift -o "$work/$ref/probe"
    swiftc "$work/$ref/"*.swift "${extra[@]}" Tests/Independent/Break.swift -o "$work/$ref/logic"
    echo "$ref"
    "$work/$ref/logic"
done
for ref in "$base" WORKTREE WORKTREE "$base" "$base" WORKTREE; do
    echo "$ref"
    "$work/$ref/probe"
done
