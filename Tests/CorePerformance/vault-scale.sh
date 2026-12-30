#!/bin/bash
set -eu
root=$(mktemp -d)
trap 'rm -rf "$root"' EXIT
for ref in a593a09de8004322523118cd1bc5ed1c800b2e29 WORKTREE; do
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
  if [[ $(uname) = Linux ]]; then
    sed -i '/^import SwiftUI/d;/^import CryptoKit/d' "$root/Models.swift"
    extra+=(Tests/CorePerformance/Linux.swift -lcrypto)
  else
    extra+=(MiniBrowserCC/CCCLBImage.swift)
  fi
  echo "$ref"
  swiftc -O "$root/"*.swift Tests/CorePerformance/VaultScale.swift "${extra[@]}" -o "$root/scale"
  "$root/scale"
done
