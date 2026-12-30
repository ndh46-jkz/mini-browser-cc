#!/bin/bash
# Make an authentic LAB fixture on a scratch volume, then open a copy with 2.x.
set -eu
root=$(mktemp -d)
trap 'rm -rf "$root"' EXIT
base=a593a09de8004322523118cd1bc5ed1c800b2e29
for phase in LAB ASTRA; do
  extra=()
  for file in Models Diagnostics VaultStorage DataBackup; do
    if [[ $phase = ASTRA ]]; then cp MiniBrowserCC/$file.swift "$root/"
    else git show "$base:MiniBrowserCC/$file.swift" > "$root/$file.swift"; fi
  done
  if [[ $(uname) = Linux ]]; then
    sed -i '/^import SwiftUI/d;/^import CryptoKit/d' "$root/Models.swift"
    extra+=(Tests/CorePerformance/Linux.swift -lcrypto)
  else
    extra+=(MiniBrowserCC/CCCLBImage.swift)
  fi
  git show "$base:Tests/VaultRegression.swift" | sed 's/@main//;s/private static let jpeg/static let jpeg/' > "$root/Fixture.swift"
  swiftc -D "$phase" "$root/"*.swift Tests/CorePerformance/Upgrade.swift "${extra[@]}" -o "$root/run"
  if [[ $phase = LAB ]]; then
    mkdir "$root/lab"
    "$root/run" "$root/lab"
    cp -R "$root/lab" "$root/copy"
  else
    "$root/run" "$root/copy"
    diff -r "$root/lab/MiniCC-Vault" "$root/copy/MiniCC-Vault"
    cmp "$root/lab/minibrowser_state.json" "$root/copy/MiniCC-before-media-v6/minibrowser_state.json"
    echo "Exact LAB migration, grid bytes and preimage passed"
  fi
done
