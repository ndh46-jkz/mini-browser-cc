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
assert.match(read('VaultJobs'), /onChange\(of: jobs\.completedImport\) \{ id in\n\s*guard id == presentation else \{ return \}\n\s*intake\.clear\(\)\n\s*detected = nil\n\s*manualRaw = ""\n\s*completedHere = true/);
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

// GE-04 CCCLB native UI and Cấu hình thực disclosure checks.
const ccclbView = read('CCCLBWorkspaceView');
assert.match(ccclbView, /@AppStorage\("ccclb\.actual\.expanded"\)/);
assert.match(ccclbView, /Picker\("Số khung"/);
assert.match(ccclbView, /Picker\("Bố cục"/);
assert.match(ccclbView, /Text\("Auto"\)\.tag\("auto"\)/);
assert.match(ccclbView, /Text\("Ngang"\)\.tag\("landscape"\)/);
assert.match(ccclbView, /Text\("Dọc"\)\.tag\("portrait"\)/);
assert.match(ccclbView, /controller\.layout == "embedded"/);
assert.match(ccclbView, /controller\.cropInset = enabled \? 0\.15 : 0\.0/);
assert.match(ccclbView, /Button\("Dừng lấy khung", role: \.destructive/);
assert.match(ccclbView, /showsPlayer \? "Thu nhỏ" : "Xong"/);
assert.match(ccclbView, /Button\("Bỏ ảnh tạm", role: \.destructive/);
assert.match(ccclbView, /"Lưu ảnh vào Kho"/);
assert.match(ccclbView, /"Cấu hình thực"/);
assert.match(ccclbView, /"Phương án thực tế"/);
assert.match(ccclbView, /"URL stream"/);
assert.match(ccclbView, /"URL web"/);
assert.match(ccclbView, /!controller\.firstImage && \(controller\.progress == 0 \|\| controller\.stage != "Đang chờ khung đầu…"\)/);
assert.doesNotMatch(ccclbView, /Xem kết quả minh họa|regularMaterial|clearTrace|testCase|LabArchive/);
console.log('GE-04 CCCLB native UI and actual config disclosure checks passed');
assert.match(ccclbView, /webURL: preview\.sourcePage\?\.rawValue/);
assert.doesNotMatch(ccclbView, /webURL: preview\.sourcePage\.rawValue/);
assert.match(ccclbView, /CCCLBResultOptionsSection\(/);
assert.match(ccclbView, /Button\("Làm lại toàn bộ", action: onRetrySame\)/);
assert.match(ccclbView, /if let row = rows\.first\(where: \{ \$0\.previous == true && \$0\.available \}\)/);
assert.match(ccclbView, /if availableRows\.count == 1/);
assert.match(ccclbView, /row\.available, controller\.unavailable\(row\) == nil/);
assert.match(ccclbView, /actualAction == "crop" \? "Ghép lại gần nhất" : "Ghép ảnh"/);
assert.match(ccclbView, /return "Chưa xác định"/);
assert.match(ccclbView, /let version = String\(raw\.dropFirst\("ccclb-hls-"\.count\)\)/);
assert.match(ccclbView, /samples\.first\?\.event\.hasPrefix\("avFallback "\) == true/);
assert.match(ccclbView, /guard let engineEvent = samples\.first\(where: \{ \$0\.event\.hasPrefix\("engine "\) \}\)\?\.event else \{/);

// GE-05 Downloader UI/source checks (single selection, tab isolation, completion visibility,
// evidence-based progress, and batch result accuracy).
const vaultJobs = read('VaultJobs');
const mediaIntake = read('MediaIntake');
const vaultView = read('VaultView');
// 1. Single selectedLink bound to detected; no accumulating confirmedLinks Set; honest HLS label.
assert.doesNotMatch(vaultJobs, /confirmedLinks/);
assert.match(vaultJobs, /selectedLink: Binding<String\?>/);
assert.match(vaultJobs, /let isSelected = \(selectedLink == link\)/);
assert.match(vaultJobs, /private var manualRaw = ""/);
assert.match(vaultJobs, /let activeVideoTarget: String\? = \(sourceTab == \.detected\)/);
assert.doesNotMatch(vaultJobs, /"HLS · VOD"/);
// 2. Completion stays visible (no auto dismiss on completedImport); no duplicate toolbar on MediaDestination.
assert.doesNotMatch(vaultJobs, /onChange\(of: jobs\.completedImport\) \{ if \$0 == presentation \{ dismiss\(\) \} \}/);
assert.match(vaultJobs, /completedHere = true/);
assert.match(vaultJobs, /Tải thêm mục khác/);
assert.match(vaultView, /\.sheet\(isPresented: \$showImportSheet, onDismiss: reload\)/);
assert.doesNotMatch(vaultView, /MediaDestination\(store: store, row: row, capture: false\)\n\s*\.toolbar/);
// 3. Evidence-based progress: no localized status heuristic, no fabricated step history, guarded ETA.
assert.doesNotMatch(vaultJobs, /isImageBatchStatus/);
assert.doesNotMatch(vaultJobs, /stepIndicatorRow/);
assert.match(vaultJobs, /"Đang nén media"/);
assert.match(vaultJobs, /guard seconds\.isFinite, seconds >= 0, seconds < Double\(Int\.max \/ 2\) else \{ return nil \}/);
assert.match(vaultJobs, /case \.downloading:\s*guard let sample = activity\.transfer, let total = sample\.total, total > 0 else \{ return nil \}/);
// 4. Batch result accuracy: single metadata only when isSingle; per-item breakdown for batches.
assert.match(vaultJobs, /let isSingle = receipt\.items\.count == 1/);
assert.match(vaultJobs, /else if isSingle, let reason = receipt\.items\.first\?\.compression/);
assert.match(vaultJobs, /"URL stream mục \\\(index \+ 1\)"/);
// Photos/Files intake keeps separate default mode for AlbumView.
assert.match(mediaIntake, /var downloaderLayout = false/);
console.log('GE-05 downloader single-selection, completion, evidence-progress and batch checks passed');
