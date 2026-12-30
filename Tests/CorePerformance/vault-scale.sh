#!/bin/bash
set -eu
root=$(mktemp -d)
trap 'rm -rf "$root"' EXIT
base=a593a09de8004322523118cd1bc5ed1c800b2e29
if [[ ${1:-} = foundation ]]; then base=c5775fb3a0c57a3c03b588981c589242dea8ee69; fi
for ref in "$base" WORKTREE; do
  extra=()
  for file in Models Diagnostics VaultStorage DataBackup; do
    if [[ $ref = WORKTREE ]]; then
      cp "MiniBrowserCC/$file.swift" "$root/"
    else
      git show "$ref:MiniBrowserCC/$file.swift" > "$root/$file.swift"
      extra=(-D LAB)
    fi
  done
  echo 'extension BrowserStore { @inline(never) func measureSnapshot() { precondition(snapshot().tabs.count == tabs.count) } }' >> "$root/Models.swift"
  if [[ ${1:-} = foundation ]]; then extra=(-D FOUNDATION_RUN); fi
  if [[ $(uname) = Linux ]]; then
    sed -i '/^import SwiftUI/d;/^import CryptoKit/d' "$root/Models.swift"
    extra+=(Tests/CorePerformance/Linux.swift -lcrypto)
  else
    extra+=(MiniBrowserCC/CCCLBImage.swift)
  fi
  echo "$ref"
  swiftc -O "$root/"*.swift Tests/CorePerformance/VaultScale.swift "${extra[@]}" -o "$root/$ref"
  if [[ ${1:-} != foundation ]]; then "$root/$ref"; fi
done
if [[ ${1:-} = foundation ]]; then
  for ref in "$base" WORKTREE WORKTREE "$base" "$base" WORKTREE; do
    echo "$ref"
    "$root/$ref"
  done
fi
