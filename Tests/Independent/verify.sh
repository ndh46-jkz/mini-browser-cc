#!/bin/bash
set -euo pipefail
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
swiftc -frontend -parse -target arm64-apple-ios16.0 MiniBrowserCC/*.swift Tests/MediaRuntime/*.swift
echo 'PASS Swift parse arm64 iOS16 (no SDK typechecking)'
for test in Tests/*Regression.js; do node "$test"; done
bash Tests/HostedGateRegression.sh
for pair in CallbackEpoch:CallbackEpoch ExtensionOrigin:ExtensionTrust Diagnostics:Diagnostics CCCLBLab:LabTrace ImageLibrary:Album; do
    swiftc "MiniBrowserCC/${pair%:*}.swift" "Tests/${pair#*:}Regression.swift" -o "$work/test"
    "$work/test"
done
swiftc MiniBrowserCC/ImageLibrary.swift Tests/Independent/AlbumBatch.swift -o "$work/album"
"$work/album"
images=(-D TEST_LINUX)
extra=(-D TEST_DARWIN)
cp MiniBrowserCC/Models.swift "$work/"
if [[ $(uname) == Linux ]]; then
    sed -i '/^import SwiftUI/d;/^import CryptoKit/d' "$work/Models.swift"
    extra=(Tests/CorePerformance/Linux.swift -lcrypto)
else
    images=(MiniBrowserCC/CCCLBImage.swift)
    swiftc MiniBrowserCC/KeychainStore.swift Tests/KeychainRegression.swift -o "$work/keys"
    "$work/keys"
    swiftc MiniBrowserCC/{CCCLBLab,LabIdentity,LabHistory,Diagnostics}.swift Tests/LabHistoryRegression.swift -o "$work/history"
    "$work/history"
fi
swiftc MiniBrowserCC/CCCLBJob.swift "${images[@]}" Tests/CCCLBLifecycleRegression.swift -o "$work/lifecycle"
"$work/lifecycle"
swiftc "$work/Models.swift" MiniBrowserCC/{Diagnostics,VaultStorage,DataBackup}.swift "${images[@]}" "${extra[@]}" \
    Tests/Independent/RunRegression.swift -o "$work/run"
"$work/run"
