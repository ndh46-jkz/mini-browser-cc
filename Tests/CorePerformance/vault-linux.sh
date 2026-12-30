#!/bin/bash
# From the repository root. Apple runtime and security scope tests require Xcode.
set -eu
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
sed '/^import SwiftUI/d;/^import CryptoKit/d' MiniBrowserCC/Models.swift > "$work/Models.swift"
core=("$work/Models.swift" MiniBrowserCC/{Diagnostics,VaultStorage,DataBackup}.swift Tests/CorePerformance/Linux.swift -lcrypto)
for suite in VaultRegression PersonalToolsRegression StateRegression; do
  sed '/^import CryptoKit/d' "Tests/$suite.swift" > "$work/$suite.swift"
  extra=()
  if [[ $suite = PersonalToolsRegression ]]; then extra+=(MiniBrowserCC/{PersonalToolsWorkspace,MediaDiscovery}.swift); fi
  swiftc "${core[@]}" "${extra[@]}" "$work/$suite.swift" -o "$work/$suite"
  MINICC_TEST_EXPORT="$work/package" "$work/$suite"
  if [[ $suite = VaultRegression ]]; then
    python3 -B Tools/extract_vault.py "$work/package" "$work/extracted"
    python3 -B - "$work" <<'PY'
from pathlib import Path
import sys
root = Path(sys.argv[1])
extracted = root / "extracted"
assert len(list(extracted.glob("*.jpg"))) == 1
assert [p.stat().st_size for p in extracted.glob("*.mp4")] == [5000001, 5000001]
with (root / "package").open("r+b") as f:
    f.seek(3000000)
    f.write(b"damaged")
PY
    if python3 -B Tools/extract_vault.py "$work/package" "$work/bad"; then exit 1; fi
    test ! -e "$work/bad"
    echo "Portable mixed backup and damaged-member rejection passed"
  fi
done
