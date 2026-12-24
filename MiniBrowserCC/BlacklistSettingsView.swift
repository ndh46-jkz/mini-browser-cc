// BlacklistSettingsView.swift — MiniCC v0.3.0 (extracted from ContentView.swift)
import SwiftUI

/// v0.2.16: Quản lý danh sách đen cục bộ (tên miền banner & mẫu đường dẫn media rác).
struct BlacklistSettingsView: View {
    @ObservedObject var store: BrowserStore
    @State private var newDomain = ""
    @State private var newPattern = ""
    @State private var notice = ""
    @State private var showDomains = false
    @State private var showPatterns = false

    var body: some View {
        List {
            Section {
                Text("Danh sách chỉ lưu cục bộ trên máy, dùng để ẩn banner theo link đích và lọc bỏ video banner khỏi Media (N).")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            Section {
                DisclosureGroup("Tên miền banner bị chặn (\(store.blockedAdDomains.count))", isExpanded: $showDomains) {
                    if showDomains {
                        HStack(spacing: 8) {
                            TextField("vd: banner-example.com", text: $newDomain)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled(true)
                                .submitLabel(.done)
                                .onSubmit { addDomain() }
                            Button("Thêm") { addDomain() }
                                .disabled(newDomain.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                        if store.blockedAdDomains.isEmpty {
                            Text("Chưa có tên miền nào.")
                                .font(.footnote)
                                .foregroundColor(.secondary)
                        } else {
                            ForEach(store.blockedAdDomains.reversed(), id: \.self) { domain in
                                Text(domain)
                                    .font(.system(size: 13, design: .monospaced))
                            }
                            .onDelete { offsets in
                                let newestFirst = Array(store.blockedAdDomains.reversed())
                                let targets = offsets.map { newestFirst[$0] }
                                targets.forEach { store.removeBlockedAdDomain($0) }
                            }
                        }
                    }
                }
            }

            Section {
                DisclosureGroup("Mẫu đường dẫn media rác (\(store.blockedMediaPatterns.count))", isExpanded: $showPatterns) {
                    if showPatterns {
                        HStack(spacing: 8) {
                            TextField("vd: /static/media/banner-", text: $newPattern)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled(true)
                                .submitLabel(.done)
                                .onSubmit { addPattern() }
                            Button("Thêm") { addPattern() }
                                .disabled(newPattern.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                        if store.blockedMediaPatterns.isEmpty {
                            Text("Chưa có mẫu đường dẫn nào.")
                                .font(.footnote)
                                .foregroundColor(.secondary)
                        } else {
                            ForEach(store.blockedMediaPatterns.reversed(), id: \.self) { pattern in
                                Text(pattern)
                                    .font(.system(size: 13, design: .monospaced))
                            }
                            .onDelete { offsets in
                                let newestFirst = Array(store.blockedMediaPatterns.reversed())
                                let targets = offsets.map { newestFirst[$0] }
                                targets.forEach { store.removeBlockedMediaPattern($0) }
                            }
                        }
                    }
                }
            }

            if !notice.isEmpty {
                Section {
                    Text(notice)
                        .font(.caption)
                        .foregroundColor(.green)
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Danh sách chặn riêng")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func addDomain() {
        if let added = store.addBlockedAdDomain(newDomain) {
            notice = "Đã thêm tên miền: \(added)"
            newDomain = ""
        } else {
            notice = "Tên miền không hợp lệ hoặc đã có."
        }
    }

    private func addPattern() {
        if store.addBlockedMediaPattern(newPattern) {
            notice = "Đã thêm mẫu đường dẫn."
            newPattern = ""
        } else {
            notice = "Mẫu trống hoặc đã có."
        }
    }
}