// Source verification for the SwiftUI routes. Device presentation is tested separately.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const read = (name) => fs.readFileSync(`MiniBrowserCC/${name}.swift`, 'utf8');
const content = read('ContentView');
const home = read('HomeView');
const sheet = read('PersonalToolsSheet');

assert.match(home, /Button\(action: onOpenPersonalTools\)/);
assert.match(content, /onOpenPersonalTools: \{ openPersonalTools\(fromHome: true\) \}/);
assert.match(content, /longPressLabel: "Media",\s*onLongPress: \{ openPersonalTools\(fromHome: false\) \}/);
assert.match(home, /Label\("Media",\s*systemImage:/);
const open = content.split('private func openPersonalTools(')[1].split('private func currentPersonalToolsSource(')[0];
assert.match(open, /let source = fromHome \? nil : currentPersonalToolsSource\(\)/);
assert.match(open, /personalTools\.open\(source: source, stopSourceWatch: stopWatch\)/);

assert.match(content, /\.overlay\(alignment: \.top\) \{\s*PersonalToolsSheetHost\(presentation: personalTools,/);
assert.match(sheet, /\.sheet\(item: \$presentation\.workspace, onDismiss:/);
assert.match(sheet, /Button\("Xong"\) \{ dismiss\(\) \}/);
assert.doesNotMatch(read('TabsSheet'), /PersonalTools/);
console.log('Personal Tools source routes and native sheet dismissal passed');

assert.match(sheet, /VaultView\(store: store/);
const controller = read('CCCLBController');
const save = controller.split('func savePreview(')[1].split('func start(')[0];
assert.match(save, /visible, phase == \.previewReady/);
assert.match(save, /preview\.jobID == jobID/);
assert.match(save, /vaultIntent\.source == preview\.sourcePage/);
assert.doesNotMatch(save, /currentSource|activeTab|source\.confirm|worker/);
assert.match(controller, /self\.worker = nil[\s\S]*self\.preview =/);
console.log('Vault entry, explicit preview save identity and worker cleanup source routes passed');

// Presentation consumes the item it is given. A separate Boolean and a
// freshly read ID can no longer yield an empty sheet closure.
assert.match(content, /\.sheet\(item: Binding\(get: \{ toolbarSheet.item \}/);
assert.match(content, /TabsSheet\(store: store, webPool: webPool, feedbackID: item.id/);
assert.match(content, /SettingsSheet\(store: store, feedbackID: item.id/);
assert.match(content, /finishToolbarSheet\(\) \{[\s\S]*store\.finishTabClosesAndSave\(\)/);
assert.doesNotMatch(content, /showTabs|showSettings|tabsFeedbackID|settingsFeedbackID/);
const vaultImage = read('VaultView').split('struct VaultImage:')[1];
assert.match(vaultImage, /ZStack \{[\s\S]*\.task\(id: key\)/);
assert.match(vaultImage, /guard loaded\?\.0 != key else/);
assert.doesNotMatch(vaultImage, /\.onDisappear/);
assert.doesNotMatch(controller, /isPiPActive|\.stopped\(\.pip\)/);
console.log('Toolbar item, stable Vault image and independent capture contracts passed');

assert.match(open, /if source != nil \{ scanGetVideo\(detailed: true\)/);
assert.doesNotMatch(content, /showMediaSheet, onDismiss: \{ webController.endMediaDiscovery/);
const vault = read('VaultView');
assert.match(vault, /sheet\(item: \$importing\)/);
assert.doesNotMatch(vault, /showDraftImport/);
assert.match(read('VaultJobs'), /jobs.completedImport.*== presentation.*dismiss\(\)/);
assert.match(vault, /ask\(\.remove\(\[item.id\]\)/);
assert.match(vault, /ask\(\.remove\(\[grid.id\]\)/);
console.log('Pre-scan, import identity and scoped removal routes passed');

// GE-02 Media hub native tile layout and approved interruption banner.
assert.match(sheet, /struct InterruptionBannerView:/);
assert.match(sheet, /CCCLB bị gián đoạn/);
const banner = sheet.split('private struct InterruptionBannerView:')[1].split('var body:')[0];
assert.doesNotMatch(banner, /Ứng dụng đã chuyển vào nền/);
assert.match(banner, /private var detail: String \{\s*fallbackMessage\s*\}/);
assert.match(sheet, /Button\("Bỏ qua"/);
assert.match(sheet, /Button\("Xem tác vụ"/);
assert.match(sheet, /"Tải media"/);
assert.match(sheet, /"CCCLB"/);
assert.match(sheet, /"Ảnh riêng"/);
assert.match(sheet, /AlbumStore\.shared/);
console.log('GE-02 Media hub tiles and interruption banner source checks passed');

// GE-03 URL detail, merge preview and unified erase confirmation routes.
assert.match(vault, /struct ResourceEraseConfirmSheet:/);
assert.match(vault, /struct MergePreviewSheet:/);
assert.match(vault, /VaultQuickMetadataSheet\(/);
assert.match(vault, /showSourceInfo = false/);
assert.match(vault, /showManagePage = false/);
assert.match(vault, /\.fullScreenCover\(item: \$deleting\)/);
assert.match(vault, /\.fullScreenCover\(item: \$erasingRow\)/);
assert.match(vault, /\.fullScreenCover\(item: \$action\.deleting\)/);
assert.match(vault, /store\.mergePreview\(snapshot, into: target\)/);
assert.match(vault, /alreadyInDetail: true/);
console.log('GE-03 detail, merge preview and unified erase confirmation checks passed');
assert.match(vault, /headerSection\(host: info\.host\)/);
assert.match(vault, /private func headerSection\(host: String\)/);
assert.match(vault, /init\(action: ShelfShortcut, store: BrowserStore\)/);
assert.match(vault, /MergeProposal\(source: snapshot, target: target, plan: plan\)/);
assert.match(vault, /apply\(\.merge\(proposal\.target\), on: proposal\.source\)/);
assert.match(vault, /apply\(\.erase, on: targetRow\)/);
assert.doesNotMatch(vault, /Button\(action: onToggleSelect\)/);
console.log('GE-03 compile-safety and snapshot-pinning checks passed');
