// Source verification for the SwiftUI routes. Device presentation is tested separately.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const read = (name) => fs.readFileSync(`MiniBrowserCC/${name}.swift`, 'utf8');
const content = read('ContentView');
const home = read('HomeView');
const sheet = read('PersonalToolsSheet');

assert.match(home, /Button\(action: onOpenPersonalTools\)/);
assert.match(content, /onOpenPersonalTools: \{ openPersonalTools\(fromHome: true\) \}/);
assert.match(content, /longPressLabel: "Công cụ cá nhân",\s*onLongPress: \{ openPersonalTools\(fromHome: false\) \}/);
const open = content.split('private func openPersonalTools(')[1].split('private func currentPersonalToolsSource(')[0];
assert.match(open, /let source = fromHome \? nil : currentPersonalToolsSource\(\)/);
assert.match(open, /personalTools\.open\(source: source, stopSourceWatch: stopWatch\)/);

assert.match(content, /\.background \{\s*PersonalToolsSheetHost\(presentation: personalTools,/);
assert.match(sheet, /\.sheet\(item: \$presentation\.workspace, onDismiss:/);
assert.match(sheet, /Button\("Xong"\) \{ dismiss\(\) \}/);
assert.doesNotMatch(read('TabsSheet'), /PersonalTools/);
console.log('Personal Tools source routes and native sheet dismissal passed');

assert.match(sheet, /VaultView\(store: store/);
const controller = read('CCCLBController');
const save = controller.split('func savePreview(')[1].split('func start(')[0];
assert.match(save, /workspaceIsCurrent\(\).*phase == \.previewReady/);
assert.match(save, /preview\.jobID == jobID/);
assert.match(save, /vaultIntent\.source == preview\.sourcePage/);
assert.doesNotMatch(save, /currentSource|activeTab|source\.confirm|worker/);
assert.match(controller, /self\.worker = nil[\s\S]*self\.preview =/);
console.log('Vault entry, explicit preview save identity and worker cleanup source routes passed');
