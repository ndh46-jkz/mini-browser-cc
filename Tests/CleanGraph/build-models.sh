#!/usr/bin/env bash
# Run from repository root on Linux. Build in a new scratch directory only.
set -euo pipefail
root=${1:?new scratch directory}
mkdir "$root"
for phase in OLD LAB ASTRA TARGET; do
  files="Models Diagnostics VaultStorage DataBackup"
  case "$phase" in
    OLD) sha=52880ce476f9cbdc13f93ad5c892d56b26d7aba2; files="Models Diagnostics";;
    LAB) sha=a593a09de8004322523118cd1bc5ed1c800b2e29;;
    ASTRA) sha=c5775fb3a0c57a3c03b588981c589242dea8ee69;;
    TARGET) sha=22a795bbfd366596734fd9e3d9fb27d03b31b6dc;;
  esac
  dir="$root/$phase"
  mkdir "$dir"
  for f in $files; do
    git show "$sha:MiniBrowserCC/$f.swift" | sed '/^import SwiftUI/d;/^import CryptoKit/d' > "$dir/$f.swift"
  done
  if [[ $phase == LAB || $phase == ASTRA ]]; then
    git show "$sha:Tests/VaultRegression.swift" | sed 's/@main//;s/private static let jpeg/static let jpeg/;/^import CryptoKit/d' > "$dir/Fixture.swift"
  fi
  driver=Historical
  if [[ $phase == TARGET ]]; then driver=Restore; fi
  swiftc -D "$phase" "$dir/"*.swift Tests/CorePerformance/Linux.swift -lcrypto "Tests/CleanGraph/$driver.swift" -o "$dir/run"
  if [[ $phase != TARGET ]]; then "$dir/run" "$dir"; fi
done
