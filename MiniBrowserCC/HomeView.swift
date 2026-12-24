import SwiftUI

struct HomeView: View {
    @ObservedObject var store: BrowserStore
    @Binding var focusSearch: Bool
    var onNavigate: (String) -> Void
    var onOpenBasecore: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showPersonalTools = false
    @State private var queryText = ""
    @State private var showImagePicker = false
    @State private var showAddBookmark = false
    @State private var editingBookmark: BookmarkItem?
    @State private var bmTitle = ""
    @State private var bmURL = ""

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 12), count: 4)

    private var hasAvailableBasecore: Bool {
        if store.basecoreBookmarkName != nil { return true }
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return FileManager.default.fileExists(atPath: docs.appendingPathComponent("Basecore/index.html").path)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                // Header
                HStack {
                    HStack(spacing: 10) {
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(LinearGradient(colors: [.blue, .cyan], startPoint: .topLeading, endPoint: .bottomTrailing))
                            .frame(width: 30, height: 30)
                            .overlay(
                                Text("M")
                                    .font(.system(size: 15, weight: .bold))
                                    .foregroundColor(.white)
                            )
                        Text("MiniCC")
                            .font(.system(size: 18, weight: .bold))
                    }
                    Spacer()
                    Menu {
                        ForEach(AdBlockMode.allCases) { mode in
                            Button {
                                store.adBlockMode = mode
                            } label: {
                                if store.adBlockMode == mode {
                                    Label("Chặn QC: \(mode.rawValue)", systemImage: "checkmark")
                                } else {
                                    Text("Chặn QC: \(mode.rawValue)")
                                }
                            }
                        }
                    } label: {
                        Text("● Chặn QC: \(store.adBlockMode.rawValue)")
                            .font(.caption.weight(.semibold))
                            .foregroundColor(store.adBlockMode == .off ? .secondary : .green)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(
                                (store.adBlockMode == .off ? Color.secondary.opacity(0.12) : Color.green.opacity(0.12))
                            )
                            .clipShape(Capsule())
                    }
                }

                // Modern Search Bar + Image Search Button
                VStack(alignment: .trailing, spacing: 8) {
                    HStack(spacing: 8) {
                        HStack(spacing: 8) {
                            Text(store.searchEngine.badgeLetter)
                                .font(.caption.bold())
                                .foregroundColor(.blue)
                                .frame(width: 24, height: 24)
                                .background(Color.blue.opacity(0.12))
                                .clipShape(Circle())

                            URLTextField(
                                placeholder: store.searchEngine.placeholder,
                                text: $queryText,
                                requestFocus: $focusSearch,
                                textAlignment: .left
                            ) {
                                submitSearch()
                            }
                            .frame(height: 28)
                        }
                        .padding(.horizontal, 12)
                        .frame(height: 50)
                        .background(Color(.secondarySystemGroupedBackground))
                        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .stroke(Color(.separator).opacity(0.4), lineWidth: 0.7)
                        )
                        .shadow(color: .black.opacity(0.05), radius: 8, y: 3)

                        Button {
                            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
                                showImagePicker.toggle()
                            }
                        } label: {
                            Image(systemName: "camera.viewfinder")
                                .font(.system(size: 20, weight: .medium))
                                .foregroundColor(showImagePicker ? .blue : .primary)
                                .frame(width: 50, height: 50)
                                .background(showImagePicker ? Color.blue.opacity(0.14) : Color(.secondarySystemGroupedBackground))
                                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                                        .stroke(showImagePicker ? Color.blue : Color(.separator).opacity(0.4), lineWidth: 0.8)
                                )
                                .shadow(color: .black.opacity(0.05), radius: 8, y: 3)
                        }
                    }

                    if showImagePicker {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("MỞ TRANG TÌM ẢNH")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundColor(.secondary)
                                .padding(.horizontal, 10)
                                .padding(.top, 4)

                            ForEach(ImageSearchEngine.allCases) { engine in
                                Button {
                                    showImagePicker = false
                                    onNavigate(engine.homeURL)
                                } label: {
                                    HStack(spacing: 10) {
                                        Text(engine.badge)
                                            .font(.subheadline.bold())
                                            .foregroundColor(engine == .yandexImages ? .red : .blue)
                                            .frame(width: 30, height: 30)
                                            .background((engine == .yandexImages ? Color.red : Color.blue).opacity(0.12))
                                            .clipShape(RoundedRectangle(cornerRadius: 8))

                                        VStack(alignment: .leading, spacing: 1) {
                                            Text(engine.rawValue)
                                                .font(.subheadline.weight(.semibold))
                                                .foregroundColor(.primary)
                                            Text(engine.subtitle)
                                                .font(.caption2)
                                                .foregroundColor(.secondary)
                                        }
                                        Spacer()
                                    }
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 8)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(6)
                        .frame(width: 245)
                        .background(Color(.secondarySystemGroupedBackground))
                        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .shadow(color: .black.opacity(0.14), radius: 14, y: 6)
                        .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .topTrailing)))
                    }
                }

                // Bookmarks Grid
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("Dấu trang nhanh")
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(.secondary)
                        Spacer()
                    }

                    LazyVGrid(columns: columns, spacing: 14) {
                        ForEach(store.bookmarks) { item in
                            Button {
                                onNavigate(item.urlString)
                            } label: {
                                VStack(spacing: 6) {
                                    Text(item.shortLabel)
                                        .font(.headline.bold())
                                        .foregroundColor(.primary)
                                        .frame(width: 54, height: 54)
                                        .background(Color(.secondarySystemGroupedBackground))
                                        .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 15, style: .continuous)
                                                .stroke(Color(.separator).opacity(0.35), lineWidth: 0.6)
                                        )
                                    Text(item.title)
                                        .font(.caption2)
                                        .foregroundColor(.primary)
                                        .lineLimit(1)
                                }
                            }
                            .buttonStyle(.plain)
                            .contextMenu {
                                Button("Sửa dấu trang") {
                                    editingBookmark = item
                                    bmTitle = item.title
                                    bmURL = item.urlString
                                    showAddBookmark = true
                                }
                                Button("Xóa", role: .destructive) {
                                    store.removeBookmark(item.id)
                                }
                            }
                        }

                        Button {
                            bmTitle = ""
                            bmURL = ""
                            editingBookmark = nil
                            showAddBookmark = true
                        } label: {
                            VStack(spacing: 6) {
                                Image(systemName: "plus")
                                    .font(.title3)
                                    .foregroundColor(.secondary)
                                    .frame(width: 54, height: 54)
                                    .background(Color(.secondarySystemGroupedBackground).opacity(0.5))
                                    .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 15, style: .continuous)
                                            .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [4]))
                                            .foregroundColor(Color(.separator))
                                    )
                                Text("Thêm")
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }

                Button {
                    showPersonalTools = true
                } label: {
                    Label("Công cụ cá nhân", systemImage: "wrench.and.screwdriver")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .padding(.horizontal, 12)
                        .background(Color(.secondarySystemGroupedBackground),
                                    in: RoundedRectangle(cornerRadius: 13))
                }
                .buttonStyle(.plain)

                // Read-only Basecore Card (chỉ hiện khi đã liên kết thư mục hoặc có bản backup cục bộ)
                if hasAvailableBasecore {
                Button {
                    onOpenBasecore()
                } label: {
                    HStack(spacing: 12) {
                        Text("V")
                            .font(.headline.bold())
                            .foregroundColor(.orange)
                            .frame(width: 38, height: 38)
                            .background(Color.orange.opacity(0.14))
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                        VStack(alignment: .leading, spacing: 2) {
                            Text("VideoGrid Basecore")
                                .font(.subheadline.weight(.semibold))
                                .foregroundColor(.primary)
                            Text("Dữ liệu cục bộ từ bản backup")
                                .font(.caption2)
                                .foregroundColor(.secondary)
                        }
                        Spacer()
                        Text("Chỉ đọc")
                            .font(.caption2.weight(.semibold))
                            .foregroundColor(.secondary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Color(.tertiarySystemFill))
                            .clipShape(Capsule())
                    }
                    .padding(12)
                    .background(Color(.secondarySystemGroupedBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
                .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 18)
            .padding(.bottom, 24)
        }
        .background(Color(.systemGroupedBackground))
        .onTapGesture {
            if showImagePicker {
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.15)) {
                    showImagePicker = false
                }
            }
        }
        .alert("Công cụ cá nhân", isPresented: $showPersonalTools) {
            Button("Xong", role: .cancel) {}
        } message: {
            Text("Chưa có công cụ mới trong phiên bản này.")
        }
        .alert(editingBookmark == nil ? "Thêm dấu trang" : "Sửa dấu trang", isPresented: $showAddBookmark) {
            TextField("Tên hiển thị", text: $bmTitle)
            TextField("URL (ví dụ: https://...)", text: $bmURL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled(true)
            Button("Lưu") {
                if let item = editingBookmark {
                    store.updateBookmark(item, title: bmTitle, urlString: bmURL)
                } else {
                    store.addBookmark(title: bmTitle, urlString: bmURL)
                }
                editingBookmark = nil
            }
            Button("Hủy", role: .cancel) {
                editingBookmark = nil
            }
        }
    }

    private func submitSearch() {
        let trimmed = queryText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let target = URLNormalizer.coerceInputToURL(trimmed, engine: store.searchEngine)
        queryText = ""
        onNavigate(target)
    }
}