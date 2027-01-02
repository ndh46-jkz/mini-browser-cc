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
assert.match(vault, /\.fullScreenCover\(item: \$deleting, onDismiss:/);
assert.match(vault, /\.fullScreenCover\(item: \$erasingRow, onDismiss:/);
assert.match(vault, /\.fullScreenCover\(item: \$action\.deleting, onDismiss:/);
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

// GE-06 Video viewer & editor native checks (player continuity, public AVKit only,
// provenance separation, snapshot-pinned move/delete, scoped swipe-back, native toggles & CTA).
const mediaDetail = read('LocalMediaDetail');
const timelineEditor = read('VaultTimelineEditor');
// 1. Viewer: aspect fit, speeds 0.5x-2x preserved, fullscreen button unobstructed, public AVKit only.
assert.match(mediaDetail, /controller\.videoGravity = \.resizeAspect/);
assert.match(mediaDetail, /controller\.speeds = \[0\.5, 1, 1\.25, 1\.5, 2\]\.map/);
assert.match(mediaDetail, /\.overlay\(alignment: \.bottomTrailing\)/);
assert.match(mediaDetail, /\.padding\(\.bottom, 52\)/);
assert.doesNotMatch(mediaDetail, /_fullScreen|perform\(Selector|NSSelectorFromString|value\(forKey:/);
// 2. Single CTA, no persistent VaultJobStatus when idle, real compression card, provenance URL + copy.
assert.match(mediaDetail, /if jobs\.running \|\| jobs\.occupied \|\| showEditOutcome/);
assert.match(mediaDetail, /Label\("Cắt \/ ghép video", systemImage: "scissors"\)/);
assert.match(mediaDetail, /item\.parent == nil,[\s\S]*item\.compression == \.compressed/);
assert.match(mediaDetail, /label: "URL web lúc lưu",[\s\S]*value: item\.source\.rawValue/);
assert.match(mediaDetail, /label: "URL stream \/ media gốc",[\s\S]*value: locator\.rawValue/);
assert.match(mediaDetail, /copiedField == fieldID \? "Đã chép" : "Sao chép"/);
// 3. Native trailing menu with snapshot-pinned move/delete; no fullscreen/editor/provenance in menu.
const trailingMenu = mediaDetail.split('private var trailingMenu:')[1].split('private func loadPreview')[0];
assert.match(trailingMenu, /"Chia sẻ \/ Xuất video"/);
assert.match(trailingMenu, /"Chuyển sang trang khác trong Kho"/);
assert.match(trailingMenu, /"Sao chép URL stream"/);
assert.match(trailingMenu, /"Về trang nguồn"/);
assert.match(trailingMenu, /"Xóa video khỏi Kho"/);
assert.doesNotMatch(trailingMenu, /Toàn màn hình|Cắt \/ ghép|Thông tin & nguồn lưu/);
assert.match(mediaDetail, /struct MediaActionSnapshot: Identifiable/);
assert.match(mediaDetail, /change\(\.move\(\[snapshot\.mediaID\], target\), on: snapshot\.source\)/);
assert.match(mediaDetail, /change\(\.remove\(\[snapshot\.mediaID\]\), on: snapshot\.source\)/);
assert.match(mediaDetail, /liveSource\.ids == snapshot\.source\.ids/);
// 4. Editor workspace: scoped swipe-back disabler, native segmented/toggles, green/red, estimates, CTA.
assert.match(mediaDetail, /struct ScopedInteractivePopDisabler:/);
assert.match(mediaDetail, /\.background\(ScopedInteractivePopDisabler\(\)\)/);
assert.match(mediaDetail, /Text\("Cắt \/ ghép video"\)/);
assert.match(mediaDetail, /@State private var split = false/);
assert.match(mediaDetail, /@State private var keep = false/);
assert.match(mediaDetail, /@State private var compress = false/);
assert.match(timelineEditor, /let segColor: Color = remove \? \.red : \.green/);
assert.match(timelineEditor, /Picker\("Chế độ đoạn", selection: \$remove\)/);
assert.match(timelineEditor, /Text\("Giữ đoạn đã chọn"\)\.tag\(false\)/);
assert.match(timelineEditor, /Text\("Bỏ khoảng đã chọn"\)\.tag\(true\)/);
assert.match(timelineEditor, /Toggle\("Tách riêng từng đoạn giữ lại", isOn: \$split\)/);
assert.match(timelineEditor, /Toggle\("Giữ cả bản gốc", isOn: \$keep\)/);
assert.match(timelineEditor, /Toggle\("Nén lại khi xuất", isOn: \$compress\)/);
assert.match(timelineEditor, /keep \? "Lưu video mới" : "Lưu và thay bản gốc"/);
assert.match(timelineEditor, /Button\("Lưu và thay bản gốc", role: \.destructive\)/);
assert.match(timelineEditor, /"Tổng ước tính ~%\.2f MB"/);
assert.match(timelineEditor, /"Tệp %d: ~%\.2f MB · %@"/);
assert.doesNotMatch(timelineEditor, /AVAssetImageGenerator|thumbnailStrip/);
console.log('GE-06 video viewer, continuity, snapshot pinning and native editor checks passed');

// GE-06 review fixes: scoped edit outcome/error/reject feedback, interactive footer,
// resetToken for 1->1 segment reset, main-actor dismantle cleanup, and VBR warning always shown.
assert.match(mediaDetail, /@State private var activeEditPresentation: UUID\?/);
assert.match(mediaDetail, /jobs\.completedImport == editID && jobs\.result != nil/);
assert.match(mediaDetail, /if !jobs\.running \{[\s\S]*activeEditPresentation = nil/);
assert.match(mediaDetail, /presentation: presentationID\)/);
assert.match(mediaDetail, /if !editError\.isEmpty && !jobs\.running && !jobs\.occupied/);
assert.match(mediaDetail, /editorResetToken \+= 1/);
assert.match(mediaDetail, /static func dismantleUIViewController\(/);
const popGuard = mediaDetail.split('struct ScopedInteractivePopDisabler:')[1];
assert.doesNotMatch(popGuard, /deinit\s*\{/);
assert.match(timelineEditor, /let occupied: Bool/);
assert.match(timelineEditor, /let resetToken: Int/);
assert.match(timelineEditor, /if !didInitialize \{/);
assert.match(timelineEditor, /\.onChange\(of: resetToken\)/);
assert.match(timelineEditor, /\.disabled\(running \|\| occupied\)/);
assert.match(timelineEditor, /footer\(\)\s*\}/);
assert.doesNotMatch(timelineEditor, /\}\s*\.disabled\(running\)\s*\.onAppear/);
assert.match(timelineEditor, /dung lượng thực tế có thể khác với nguồn VBR\./);
console.log('GE-06 review fix checks (outcome/reject, interactive footer, resetToken, dismantle, VBR) passed');

// GE-07 Ảnh riêng native UI & review fix checks (first-paste direct probe, intake origin isolation,
// store.add refusal guard, selective busy disable, full picture/folder subtree snapshots,
// density .id(limit) on AlbumImage only, no unused ScrollViewReader, bounded thumbnail cache).
const albumView = read('AlbumView');
const imageLibrary = read('ImageLibrary');
const vaultViewGE07 = read('VaultView');
// 1. Native header, intake priority & GE-05 IntakePanel default mode reuse.
assert.match(albumView, /Button\(isSelecting \? "Xong" : "Chọn"\)/);
assert.match(albumView, /Label\("Dán ảnh", systemImage: "doc\.on\.clipboard"\)/);
assert.match(albumView, /Label\("Nhập ảnh", systemImage: "plus\.circle"\)/);
assert.match(albumView, /\.photosPicker\(\s*isPresented: \$showPhotosPicker/);
assert.match(albumView, /IntakePanel\(preview: intake, videos: false\)/);
assert.doesNotMatch(albumView, /downloaderLayout:\s*true/);
// 2. First paste direct URL probe (no conditional .onChange miss / no double probe), intake origin isolation.
assert.doesNotMatch(albumView, /\.onChange\(of: raw\)/);
assert.match(albumView, /private var linkTextBinding: Binding<String>/);
assert.match(albumView, /raw = trimmed\s*showLinkInput = true\s*intakeOrigin = \.link\s*intake\.probe\(trimmed, videos: false, access: MediaAccess\(\)\)/);
assert.match(albumView, /private func resetLinkState\(clearIfLink: Bool\)/);
assert.match(albumView, /if clearIfLink && intakeOrigin == \.link/);
assert.match(albumView, /private func prepareLocalBatch\(/);
// 3. store.add refusal guard & selective busy disable (not whole view disabled).
assert.match(albumView, /store\.add\(batch, skipped: failed\.count, to: parent, original: original\)\s*if store\.busy \{/);
assert.doesNotMatch(albumView, /\.disabled\(store\.busy\)\s*\.navigationTitle/);
// 4. Folder 2-col / picture default 3-col, @AppStorage density 2/3/4, .id(limit) ONLY on AlbumImage, no ScrollViewReader.
assert.match(albumView, /@AppStorage\("album\.columns"\) private var columns = 3/);
assert.match(albumView, /min\(4, max\(2, columns\)\)/);
assert.match(albumView, /AlbumImage\(file: file, limit: limit\)\s*\.id\(limit\)/);
assert.doesNotMatch(albumView, /ScrollViewReader/);
assert.match(imageLibrary, /cache\.totalCostLimit = 16 \* 1024 \* 1024/);
assert.match(imageLibrary, /cache\.countLimit = 192/);
// 5. Stable random (session seed, no re-sort in body) for both Ảnh riêng and Kho.
assert.match(albumView, /library\.query\(\s*parent: parent,\s*recursive: recursive,\s*uncompressed: uncompressed,\s*sort: sort,\s*seed: store\.seed/);
assert.match(albumView, /Label\("Xáo lại", systemImage: "shuffle"\)/);
assert.match(vaultViewGE07, /jobs\.librarySeed = UUID\(\)/);
// 6. Full picture & folder subtree snapshots pinned inside store.change; selection cleared only on success.
assert.match(albumView, /private struct AlbumDeleteRequest: Identifiable \{\s*let id = UUID\(\)\s*let pictures: \[ImageLibrary\.Picture\]/);
assert.match(albumView, /guard liveByID\[expected\.mediaID\] == expected else/);
assert.match(albumView, /if ok \{\s*selection\.subtract\(expectedIDs\)/);
assert.match(albumView, /private struct AlbumFolderSubtreeSnapshot: Equatable/);
assert.match(albumView, /guard live == request\.snapshot else/);
assert.match(albumView, /return succeeded && store\.message\.isEmpty/);
assert.match(albumView, /guard library\.folders\.contains\(target\)/);
assert.match(albumView, /owner == parent \? "Đặt bìa thư mục" : "Đặt bìa thư mục sở hữu"/);
// 7. Fullscreen viewer captures exact snapshot order, no nested Button in tiles, no blur, off-main copy.
assert.match(albumView, /AlbumViewerState\(pictures: pictures, startID: picture\.mediaID\)/);
assert.match(albumView, /AlbumPager\(pictures: state\.pictures, current: state\.startID, root: store\.root\)/);
assert.doesNotMatch(albumView, /regularMaterial|ultraThinMaterial|UIImage\(contentsOfFile: store\.file\(pic\.id\)\.path\)/);
assert.match(imageLibrary, /\(!uncompressed \|\| \$0\.compressed == false\)/);
console.log('GE-07 Ảnh riêng native UI, paste/busy, exact snapshot, density and cache checks passed');

// 2.6.1: no value destination below the hub's view push, one viewer binding.
assert.doesNotMatch(vault, /NavigationLink\(value: row.id\)|navigationDestination\(for: ResourceID/);
assert.match(vault, /Button \{ openDetail\(row.id\) \}/);
assert.match(vault, /navigationDestination\(isPresented: Binding\([\s\S]*viewer: \$route.viewer/);
assert.equal((vault.match(/\.sheet\(item: \$viewer\)/g) || []).length, 1);
for (const route of ['.media(item)', '.grid(grid)']) {
    assert(vault.includes('Button { viewer = ' + route + ' }'));
    assert(vault.includes('Button("Xem và xuất") { viewer = ' + route + ' }'));
}
assert.match(vault, /case \.media\(let item\):\s*LocalMediaDetail\(store: store, row: row, item: item, openSource: openSource\)/);
assert.match(vault, /case \.grid\(let grid\):\s*CCCLBGridDetail\(store: store, grid: grid, openSource: openSource\)/);
assert.match(vaultImage, /if maxDimension >= 4096 \{\s*picture.onTapGesture/);
assert.match(vault, /visibleRows.removeAll \{ !live.contains\(\$0.id\) \}/);
assert.match(vault, /if let id = route.detailID, !live.contains\(id\) \{ route.close\(\) \}/);
const restart = ccclbView.split('private func restart(same: Bool)')[1].split('private func stop()')[0];
assert.doesNotMatch(restart, /compareSource/);
assert.match(restart, /controller.cancel\(\.user\)[\s\S]*controller.start\(refresh: true\)/);
assert.match(sheet, /request == generation, waiting/);
assert.match(sheet, /if !force \{ routes.prepare\(row.url\) \}/);
assert.match(vaultJobs, /guard canScan\(\) else \{ rebind\?\(\); return \}/);
console.log('261 Vault URL, media, CCCLB route and manual scan source contracts passed');
