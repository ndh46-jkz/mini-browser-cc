"""From repo root: python3 Tests/CorePerformance/run.py aeb9d2c HEAD"""
import pathlib
import platform
import subprocess
import sys
import tempfile

here = pathlib.Path(__file__).resolve().parent
linux = platform.system() == 'Linux'
subprocess.run(['swiftc', '--version'], check=True)
catalog = '--catalog' in sys.argv[1:]
refs = [arg for arg in sys.argv[1:] if arg != '--catalog']
for ref in refs or ['WORKTREE']:
    def source(file):
        path = 'MiniBrowserCC/' + file + '.swift'
        if ref == 'WORKTREE':
            return pathlib.Path(path).read_text()
        return subprocess.check_output(['git', 'show', ref + ':' + path], text=True)

    with tempfile.TemporaryDirectory() as folder:
        root = pathlib.Path(folder)
        model = source('Models')
        # Identical probes on temporary source copies, no changes to disk policy.
        def probe(marker, statement):
            global model
            assert model.count(marker) == 1, marker
            model = model.replace(marker, statement + '\n        ' + marker)

        probe('var positions = TabPositions(count: updated.count)' if 'struct TabPositions' in model else
              'var positions: [UUID: Int] = [:]\n        var children:', 'Probe.full += 1')
        probe('var rows: [RowItem] = []', 'Probe.flatBuilds += 1')
        if 'diagnostics.count(.indexURLDelta)' in model:
            probe('diagnostics.count(.indexURLDelta)', 'Probe.urlDeltas += 1')
        probe('diagnostics.count(.listMiss)', 'Probe.snapshots += 1')
        probe('diagnostics.quantity(.saveBacklog,', 'Probe.backlog = max(Probe.backlog, dirtyRevision - acknowledgedRevision)')
        probe('beforeSnapshotEncoding?()', 'Probe.encodes += 1')
        probe('lastValidData = data\n            }\n            persistedRevision', 'Probe.writes += 1')
        if 'func prependTab(' in model:
            probe('diagnostics.count(.indexPrepend)', 'Probe.prepends += 1')
        if linux:
            model = model.replace('import SwiftUI', '').replace('import CryptoKit', '')
        (root/'Models.swift').write_text(model)
        (root/'Diagnostics.swift').write_text(source('Diagnostics'))
        cmd = ['swiftc', '-swift-version', '5', '-O', str(root/'Diagnostics.swift'),
               str(root/'Models.swift'), str(here/'Benchmark.swift'), '-o', str(root/'bench')]
        if 'enum VaultMutation' in model:
            for file in ['VaultStorage'] + ([] if linux else ['CCCLBImage']):
                (root/(file + '.swift')).write_text(source(file))
                cmd.append(str(root/(file + '.swift')))
        if 'struct DataGenerations' in model or 'let dataGenerations:' in model:
            (root/'DataBackup.swift').write_text(source('DataBackup'))
            cmd.append(str(root/'DataBackup.swift'))
        if linux:
            cmd.extend([str(here/'Linux.swift'), '-lcrypto'])
        if 'func editOrganizer(' not in model:
            cmd += ['-D', 'PRE_ORGANIZER']
        if 'func rows(filter:' in model:
            cmd += ['-D', 'CACHED_ROWS']
        if catalog:
            cmd += ['-D', 'CATALOG_BENCHMARK']
            if 'func saveResource(' in model:
                cmd += ['-D', 'SPARSE_CATALOG']
        print('source', ref, flush=True)
        subprocess.run(cmd, check=True)
        binary = [str(root/'bench')]
        if catalog:
            binary.append('--catalog')
        if linux and pathlib.Path('/usr/bin/time').exists():
            binary = ['/usr/bin/time', '-f', 'Peak RSS (process KiB): %M'] + binary
        subprocess.run(binary, check=True)
