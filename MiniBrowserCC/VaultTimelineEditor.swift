import SwiftUI
import AVFoundation
import UIKit

enum VaultFormat {
    static func clock(_ seconds: Double) -> String {
        guard seconds.isFinite && seconds >= 0 else { return "00:00" }
        let total = Int(seconds.rounded(.down))
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        }
        return String(format: "%02d:%02d", m, s)
    }

    static func hostAndTail(for raw: String) -> (host: String, tail: String, ext: String, isHLS: Bool, isHTTPS: Bool) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let comps = URLComponents(string: trimmed), let url = comps.url else {
            return (host: "Không rõ host", tail: String(trimmed.suffix(36)), ext: "", isHLS: false, isHTTPS: false)
        }
        let isHTTPS = comps.scheme?.lowercased() == "https"
        let host = comps.host ?? "Không rõ host"
        let pathExt = url.pathExtension.lowercased()
        let isHLS = pathExt == "m3u8" || trimmed.lowercased().contains(".m3u8")
        let last = url.lastPathComponent
        let tail: String
        if !last.isEmpty && last != "/" {
            tail = last.count > 42 ? "…" + String(last.suffix(41)) : last
        } else if !url.path.isEmpty && url.path != "/" {
            tail = url.path.count > 42 ? "…" + String(url.path.suffix(41)) : url.path
        } else {
            tail = host
        }
        return (host: host, tail: tail, ext: pathExt.uppercased(), isHLS: isHLS, isHTTPS: isHTTPS)
    }

    static func compactHost(_ raw: String) -> String {
        guard let comps = URLComponents(string: raw), let host = comps.host, !host.isEmpty else {
            return raw
        }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }
}

struct VaultTimelineEditor: View {
    let duration: Double
    let player: AVPlayer?
    @Binding var ranges: [ClipInterval]
    @Binding var remove: Bool
    @Binding var split: Bool
    @Binding var high: Bool
    @Binding var compress: Bool
    @Binding var keep: Bool
    let running: Bool
    let onPreviewRange: (Double, Double) -> Void
    let onPreviewSeam: (ClipInterval, ClipInterval) -> Void
    let onSeekLive: (Double) -> Void
    let onSeekExact: (Double) -> Void
    let onCommit: () -> Void

    enum HandleSide { case start, end }

    @State private var selectedID: UUID?
    @State private var activeHandle: HandleSide = .start
    @State private var playhead = 0.0
    @State private var scrubbingTime: Double?
    @State private var isDragging = false
    @State private var isZoomed = false
    @State private var manualZoom = false
    @State private var zoomCenter: Double = 0
    @State private var zoomTask: Task<Void, Never>?
    @State private var lastDragX: CGFloat = 0
    @State private var lastSeekClock: TimeInterval = 0
    @State private var confirmReplace = false

    private let minSegmentLength: Double = 1.0
    private let trackHeight: CGFloat = 52
    private let handleWidth: CGFloat = 20

    private var effectiveMinLength: Double {
        min(minSegmentLength, max(duration, 0.1))
    }

    private var activeIndex: Int? {
        if let selectedID, let idx = ranges.firstIndex(where: { $0.id == selectedID }) {
            return idx
        }
        return ranges.isEmpty ? nil : 0
    }

    private var sortedOrder: [Int] {
        ranges.indices.sorted { ranges[$0].start < ranges[$1].start }
    }

    private var visibleWindow: (lower: Double, upper: Double) {
        let zoomed = isZoomed || manualZoom
        guard zoomed, duration > 0 else { return (0, max(duration, 0.1)) }
        let span = min(duration, max(12.0, min(30.0, duration * 0.25)))
        let half = span / 2
        var lower = zoomCenter - half
        var upper = zoomCenter + half
        if lower < 0 {
            lower = 0
            upper = min(duration, span)
        } else if upper > duration {
            upper = duration
            lower = max(0, duration - span)
        }
        return (lower, upper)
    }

    private func bounds(forIndex index: Int) -> (minStart: Double, maxEnd: Double) {
        let order = sortedOrder
        guard let pos = order.firstIndex(of: index) else { return (0, duration) }
        let minStart = pos > 0 ? ranges[order[pos - 1]].end : 0
        let maxEnd = pos + 1 < order.count ? ranges[order[pos + 1]].start : duration
        return (minStart, maxEnd)
    }

    private func nextAvailableGap() -> ClipInterval? {
        let ordered = ranges.sorted { $0.start < $1.start }
        var cursor = 0.0
        for r in ordered {
            if r.start - cursor >= effectiveMinLength {
                return ClipInterval(start: cursor, end: min(r.start, cursor + max(effectiveMinLength, min(15.0, r.start - cursor))))
            }
            cursor = max(cursor, r.end)
        }
        if duration - cursor >= effectiveMinLength {
            return ClipInterval(start: cursor, end: duration)
        }
        return nil
    }

    var body: some View {
        let keptParts = try? ClipInterval.timeline(ranges, duration: duration, removing: remove)
        let keptDuration = keptParts?.reduce(0) { $0 + $1.end - $1.start } ?? 0

        VStack(alignment: .leading, spacing: 14) {
            modeHeader
            timelineCard
            if let idx = activeIndex, ranges.indices.contains(idx) {
                selectedSegmentControls(index: idx, keptParts: keptParts)
            }
            outputOptionsCard(keptParts: keptParts, keptDuration: keptDuration)
        }
        .disabled(running)
        .onAppear {
            if selectedID == nil { selectedID = ranges.first?.id }
            if let first = ranges.first { zoomCenter = first.start }
        }
        .onDisappear {
            zoomTask?.cancel()
            zoomTask = nil
        }
        .onChange(of: ranges.count) { _ in
            if let selectedID, ranges.contains(where: { $0.id == selectedID }) { return }
            selectedID = ranges.first?.id
        }
        .confirmationDialog(
            "Thay video sau khi xác minh toàn bộ kết quả? Không thể hoàn tác.",
            isPresented: $confirmReplace,
            titleVisibility: .visible
        ) {
            Button("Lưu và thay bản cũ", role: .destructive) { onCommit() }
            Button("Hủy", role: .cancel) {}
        }
    }

    private var modeHeader: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("Chế độ đoạn", selection: $remove) {
                Text("Giữ đoạn đã chọn").tag(false)
                Text("Bỏ khoảng đã chọn").tag(true)
            }
            .pickerStyle(.segmented)

            HStack(spacing: 8) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(Array(sortedOrder.enumerated()), id: \.element) { displayIdx, arrayIdx in
                            let seg = ranges[arrayIdx]
                            let isSelected = arrayIdx == activeIndex
                            Button {
                                selectedID = seg.id
                                zoomCenter = activeHandle == .start ? seg.start : seg.end
                                onSeekExact(seg.start)
                            } label: {
                                Text("Đoạn \(displayIdx + 1)")
                                    .font(.caption.weight(.semibold))
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 7)
                                    .background(isSelected ? Color.accentColor : Color(UIColor.tertiarySystemFill),
                                                in: Capsule())
                                    .foregroundStyle(isSelected ? Color.white : Color.primary)
                            }
                            .buttonStyle(.plain)
                        }

                        if nextAvailableGap() != nil {
                            Button {
                                if let gap = nextAvailableGap() {
                                    ranges.append(gap)
                                    selectedID = gap.id
                                    activeHandle = .start
                                    zoomCenter = gap.start
                                    onSeekExact(gap.start)
                                }
                            } label: {
                                Label("Thêm đoạn", systemImage: "plus")
                                    .font(.caption.weight(.semibold))
                                    .padding(.horizontal, 11)
                                    .padding(.vertical, 7)
                                    .background(Color(UIColor.tertiarySystemFill), in: Capsule())
                                    .foregroundStyle(Color.accentColor)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
    }

    private var timelineCard: some View {
        let win = visibleWindow
        let span = max(win.upper - win.lower, 0.1)

        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                if let scrubbingTime {
                    Label(VaultFormat.clock(scrubbingTime), systemImage: "scope")
                        .font(.caption.monospacedDigit().weight(.bold))
                        .foregroundStyle(Color.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(isZoomed || manualZoom ? Color.orange : Color.accentColor, in: Capsule())
                } else {
                    Text(VaultFormat.clock(win.lower))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                Spacer()

                if isZoomed {
                    Text("Đang phóng to · chỉnh chi tiết")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.orange)
                } else {
                    Button {
                        if let idx = activeIndex, ranges.indices.contains(idx) {
                            zoomCenter = activeHandle == .start ? ranges[idx].start : ranges[idx].end
                        } else {
                            zoomCenter = duration / 2
                        }
                        manualZoom.toggle()
                    } label: {
                        Label(manualZoom ? "Thu nhỏ" : "Phóng to",
                              systemImage: manualZoom ? "minus.magnifyingglass" : "plus.magnifyingglass")
                            .font(.caption2.weight(.semibold))
                    }
                    .buttonStyle(.borderless)
                }

                Spacer()

                Text(VaultFormat.clock(win.upper))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            GeometryReader { geo in
                let usableWidth = max(geo.size.width - handleWidth * 2, 1)

                let xForTime: (Double) -> CGFloat = { t in
                    let ratio = min(max((t - win.lower) / span, 0), 1)
                    return handleWidth + CGFloat(ratio) * usableWidth
                }

                let timeForX: (CGFloat) -> Double = { x in
                    let ratio = min(max((x - handleWidth) / usableWidth, 0), 1)
                    return win.lower + Double(ratio) * span
                }

                ZStack(alignment: .leading) {
                    // Base timeline background
                    RoundedRectangle(cornerRadius: 10)
                        .fill(remove ? Color.green.opacity(0.20) : Color(UIColor.tertiarySystemFill))
                        .frame(height: trackHeight)
                        .overlay(
                            RoundedRectangle(cornerRadius: 10)
                                .strokeBorder(isZoomed || manualZoom ? Color.orange.opacity(0.75) : Color.secondary.opacity(0.25),
                                              lineWidth: isZoomed || manualZoom ? 2 : 1)
                        )

                    // Subtle tick marks
                    tickMarks(width: usableWidth, lower: win.lower, span: span)

                    // Segments
                    ForEach(Array(ranges.indices), id: \.self) { idx in
                        let seg = ranges[idx]
                        if seg.end > win.lower && seg.start < win.upper {
                            let isSelected = idx == activeIndex
                            let leftX = xForTime(seg.start)
                            let rightX = xForTime(seg.end)
                            let segWidth = max(rightX - leftX, 4)

                            RoundedRectangle(cornerRadius: 6)
                                .fill(remove ? Color.red.opacity(isSelected ? 0.45 : 0.30) : Color.accentColor.opacity(isSelected ? 0.38 : 0.22))
                                .frame(width: segWidth, height: trackHeight - 6)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 6)
                                        .strokeBorder(isSelected ? (remove ? Color.red : Color.accentColor) : Color.clear,
                                                      lineWidth: isSelected ? 2.5 : 0)
                                )
                                .offset(x: leftX)
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    selectedID = seg.id
                                    zoomCenter = (seg.start + seg.end) / 2
                                }

                            if isSelected {
                                handleView(side: .start, x: leftX - handleWidth, color: remove ? .red : .accentColor)
                                    .gesture(dragGesture(for: idx, side: .start, timeForX: timeForX))
                                handleView(side: .end, x: rightX, color: remove ? .red : .accentColor)
                                    .gesture(dragGesture(for: idx, side: .end, timeForX: timeForX))
                            }
                        }
                    }

                    let actual = isDragging ? scrubbingTime ?? playhead : playhead
                    if actual >= win.lower && actual <= win.upper {
                        let px = xForTime(actual)
                        Rectangle()
                            .fill(Color.primary)
                            .frame(width: 2, height: trackHeight + 8)
                            .offset(x: px - 1)
                            .allowsHitTesting(false)
                    }
                }
                .frame(height: trackHeight)
            }
            .frame(height: trackHeight)
            .coordinateSpace(name: "clipTrack")
            .task {
                while !Task.isCancelled {
                    if !isDragging, let t = player?.currentTime().seconds, t.isFinite {
                        playhead = t
                        scrubbingTime = nil
                    }
                    do { try await Task.sleep(nanoseconds: 100_000_000) } catch { return }
                }
            }

            Text("Kéo nhanh trên thanh để định vị. Giữ dừng ~0,5 giây ở đầu kéo để phóng to chỉnh ~1 giây.")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    private func tickMarks(width: CGFloat, lower: Double, span: Double) -> some View {
        let count = 8
        return HStack(spacing: 0) {
            Spacer().frame(width: handleWidth)
            ForEach(0...count, id: \.self) { i in
                Rectangle()
                    .fill(Color.secondary.opacity(i % 2 == 0 ? 0.35 : 0.18))
                    .frame(width: 1, height: i % 2 == 0 ? 14 : 8)
                if i < count {
                    Spacer(minLength: 0)
                }
            }
            Spacer().frame(width: handleWidth)
        }
        .frame(width: width + handleWidth * 2, height: trackHeight)
        .allowsHitTesting(false)
    }

    private func handleView(side: HandleSide, x: CGFloat, color: Color) -> some View {
        RoundedRectangle(cornerRadius: 6)
            .fill(color)
            .frame(width: handleWidth, height: trackHeight + 4)
            .overlay(
                Capsule()
                    .fill(Color.white)
                    .frame(width: 3, height: 22)
            )
            .offset(x: x)
            .accessibilityLabel(side == .start ? "Mốc bắt đầu" : "Mốc kết thúc")
    }

    private func dragGesture(for index: Int, side: HandleSide, timeForX: @escaping (CGFloat) -> Double) -> some Gesture {
        DragGesture(minimumDistance: 2, coordinateSpace: .named("clipTrack"))
            .onChanged { value in
                guard ranges.indices.contains(index) else { return }
                let locX = value.location.x
                if !isDragging {
                    isDragging = true
                    activeHandle = side
                    selectedID = ranges[index].id
                    lastDragX = locX
                    scheduleHoldZoom(for: index, side: side)
                } else if abs(locX - lastDragX) > 4 {
                    lastDragX = locX
                    if !isZoomed {
                        scheduleHoldZoom(for: index, side: side)
                    }
                }

                let rawTime = timeForX(locX)
                let clamped = clampedValue(rawTime, index: index, side: side, snap: !isZoomed && !manualZoom)
                if side == .start {
                    ranges[index].start = clamped
                } else {
                    ranges[index].end = clamped
                }
                scrubbingTime = clamped
                coalescedSeek(clamped)
            }
            .onEnded { _ in
                zoomTask?.cancel()
                zoomTask = nil
                isDragging = false
                if isZoomed {
                    isZoomed = false
                }
                if ranges.indices.contains(index) {
                    let finalTime = side == .start ? ranges[index].start : ranges[index].end
                    onSeekExact(finalTime)
                    scrubbingTime = finalTime
                }
            }
    }

    private func scheduleHoldZoom(for index: Int, side: HandleSide) {
        zoomTask?.cancel()
        zoomTask = Task {
            try? await Task.sleep(nanoseconds: 450_000_000)
            guard !Task.isCancelled, isDragging, ranges.indices.contains(index) else { return }
            await MainActor.run {
                guard isDragging, !isZoomed, ranges.indices.contains(index) else { return }
                zoomCenter = side == .start ? ranges[index].start : ranges[index].end
                isZoomed = true
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
            }
        }
    }

    private func clampedValue(_ raw: Double, index: Int, side: HandleSide, snap: Bool) -> Double {
        guard ranges.indices.contains(index) else { return 0 }
        let limit = bounds(forIndex: index)
        var target = snap ? raw.rounded() : (raw * 2).rounded() / 2
        if side == .start {
            let maxStart = max(limit.minStart, ranges[index].end - effectiveMinLength)
            target = min(max(target, limit.minStart), maxStart)
        } else {
            let minEnd = min(limit.maxEnd, ranges[index].start + effectiveMinLength)
            target = min(max(target, minEnd), limit.maxEnd)
        }
        return min(max(target, 0), duration)
    }

    private func coalescedSeek(_ seconds: Double) {
        let now = Date.timeIntervalSinceReferenceDate
        guard now - lastSeekClock >= 0.085 else { return }
        lastSeekClock = now
        onSeekLive(seconds)
    }

    private func nudge(index: Int, side: HandleSide, delta: Double) {
        guard ranges.indices.contains(index) else { return }
        activeHandle = side
        let current = side == .start ? ranges[index].start : ranges[index].end
        let next = clampedValue(current + delta, index: index, side: side, snap: false)
        if side == .start {
            ranges[index].start = next
        } else {
            ranges[index].end = next
        }
        zoomCenter = next
        scrubbingTime = next
        onSeekExact(next)
    }

    private func markPlayhead(_ index: Int, side: HandleSide) {
        guard ranges.indices.contains(index), let time = player?.currentTime().seconds, time.isFinite else { return }
        let value = clampedValue(time, index: index, side: side, snap: false)
        activeHandle = side
        if side == .start { ranges[index].start = value } else { ranges[index].end = value }
        zoomCenter = value
        scrubbingTime = value
        onSeekExact(value)
    }

    private func selectedSegmentControls(index: Int, keptParts: [ClipInterval]?) -> some View {
        let seg = ranges[index]
        return VStack(spacing: 10) {
            HStack(spacing: 10) {
                Button("Đầu tại đây") { markPlayhead(index, side: .start) }.frame(maxWidth: .infinity, minHeight: 44)
                Button("Cuối tại đây") { markPlayhead(index, side: .end) }.frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.bordered)
            HStack(spacing: 10) {
                nudgeBox(title: "Đầu", value: seg.start, index: index, side: .start)
                nudgeBox(title: "Cuối", value: seg.end, index: index, side: .end)
            }

            HStack(spacing: 8) {
                Button {
                    onPreviewRange(seg.start, seg.end)
                } label: {
                    Label("Xem đoạn", systemImage: "play.fill")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                }
                .buttonStyle(.bordered)

                if let parts = keptParts, let seam = ClipInterval.seam(near: seg, kept: parts, removing: remove) {
                    Button {
                        onPreviewSeam(seam.0, seam.1)
                    } label: {
                        Label("Xem nối", systemImage: "point.topleft.down.to.point.bottomright.curvepath")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 9)
                    }
                    .buttonStyle(.bordered)
                }

                if ranges.count > 1 {
                    Button(role: .destructive) {
                        let id = seg.id
                        ranges.removeAll { $0.id == id }
                        selectedID = ranges.first?.id
                    } label: {
                        Image(systemName: "trash")
                            .frame(width: 40, height: 36)
                    }
                    .buttonStyle(.bordered)
                    .accessibilityLabel("Xóa đoạn")
                }
            }
        }
    }

    private func nudgeBox(title: String, value: Double, index: Int, side: HandleSide) -> some View {
        let isFocused = activeHandle == side
        return VStack(spacing: 4) {
            HStack {
                Text(title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(VaultFormat.clock(value))
                    .font(.subheadline.monospacedDigit().weight(.semibold))
            }
            HStack(spacing: 6) {
                Button {
                    nudge(index: index, side: side, delta: -1.0)
                } label: {
                    Text("-1s")
                        .font(.caption.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.bordered)

                Button {
                    nudge(index: index, side: side, delta: 1.0)
                } label: {
                    Text("+1s")
                        .font(.caption.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.bordered)
            }
        }
        .padding(8)
        .background(Color(UIColor.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(isFocused ? Color.accentColor.opacity(0.6) : Color.secondary.opacity(0.2), lineWidth: 1)
        )
        .onTapGesture {
            activeHandle = side
            zoomCenter = value
            onSeekExact(value)
        }
    }

    private func outputOptionsCard(keptParts: [ClipInterval]?, keptDuration: Double) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if let keptParts {
                HStack(spacing: 8) {
                    Image(systemName: split ? "scissors" : "film.stack")
                        .foregroundStyle(Color.accentColor)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(split
                             ? "Tách thành \(keptParts.count) tệp riêng · \(VaultFormat.clock(keptDuration))"
                             : "Ghép \(keptParts.count) đoạn thành 1 video · \(VaultFormat.clock(keptDuration))")
                            .font(.subheadline.weight(.semibold))
                        Text(remove ? "Bỏ các khoảng đỏ, giữ phần còn lại." : "Chỉ giữ các đoạn đã chọn.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .padding(10)
                .background(Color.accentColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))
            } else {
                Label("Các khoảng không được chồng nhau và phải còn ít nhất 1 giây nội dung.", systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            Toggle("Tách riêng từng đoạn giữ lại", isOn: $split)
                .font(.subheadline)
            Toggle("Giữ cả bản gốc", isOn: $keep)
                .font(.subheadline)
            Toggle("Nén lại khi xuất", isOn: $compress)
                .font(.subheadline)
            if compress {
                Toggle("Ưu tiên chất lượng khi nén", isOn: $high)
                    .font(.subheadline)
            } else {
                Text("Chỉ xuất khi có thể cắt mà không nén lại. Nếu không thể xuất, video gốc vẫn được giữ.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            if keptParts != nil {
                Button {
                    if keep { onCommit() } else { confirmReplace = true }
                } label: {
                    Text(keep ? "Xuất bản mới vào Kho" : "Xuất và thay bản gốc…")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                }
                .buttonStyle(.borderedProminent)
            }
        }
    }
}
