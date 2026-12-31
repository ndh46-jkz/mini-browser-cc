"""Verify the actual archive, not just project settings. No network or signing."""
import hashlib
import json
import pathlib
import plistlib
import re
import struct
import sys
import zipfile

def verify(ipa, sha):
    if not re.fullmatch('[a-f0-9]{40}', sha):
        raise ValueError('source revision')
    with zipfile.ZipFile(ipa) as z:
        names = z.namelist()
        app = 'Payload/MiniBrowserCC.app/'
        if (len(names) != len(set(names)) or z.testzip() or
                any((n != 'Payload/' and not n.startswith(app)) or '..' in n.split('/')
                    or '_CodeSignature/' in n or n.endswith('embedded.mobileprovision') for n in names)):
            raise ValueError('unexpected contents')
        info = plistlib.loads(z.read(app + 'Info.plist'))
        required = dict(CFBundleIdentifier='local.minibrowser.cc.lab777', CFBundleVersion='7070700',
                        CFBundleShortVersionString='7.7.7', LabSourceSHA=sha, CFBundleExecutable='MiniBrowserCC',
                        CFBundleDisplayName='MiniCC 7.7.7', CFBundleSupportedPlatforms=['iPhoneOS'])
        for k, value in required.items():
            if info.get(k) != value:
                raise ValueError(k)
        exe = z.read(app + required['CFBundleExecutable'])
        if struct.unpack_from('<II', exe) != (0xfeedfacf, 0x0100000c):
            raise ValueError('expected arm64 Mach-O')
        resources = {}
        for name in ['CCCLBCapture.js', 'CCCLBDiscovery.js', 'QuickPiP.js', 'ccclb-hls-1.7.5.js',
                     'ccclb-hls-1.5.20.js', 'ccbr_ai_extract_text.js']:
            src, = pathlib.Path('MiniBrowserCC').rglob(name)
            if z.read(app + name) != src.read_bytes():
                raise ValueError(name)
            resources[name] = hashlib.sha256(src.read_bytes()).hexdigest()
        return dict(required, sha256=hashlib.sha256(ipa.read_bytes()).hexdigest(), resources=resources)

if __name__ == '__main__':
    print(json.dumps(verify(pathlib.Path(sys.argv[1]), sys.argv[2]), indent=2))
