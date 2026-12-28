import Foundation

enum CCCLBPreset: Int, CaseIterable {
    case twelve = 12, sixteen = 16
}

enum CCCLBFrameStatus: String, Decodable, CaseIterable {
    case valid, black, duplicate, unconfirmed, missing
}

struct CCCLBReport: Decodable {
    struct Frame: Decodable {
        let time: Double
        let status: CCCLBFrameStatus
    }

    let duration: Double
    let frames: [Frame]
    let loadMs: Int
    let captureMs: Int
    let composeMs: Int
    let recoveries: Int

    func isUsable(for preset: CCCLBPreset) -> Bool {
        duration.isFinite && duration > 0 && frames.count == preset.rawValue &&
            frames.allSatisfy { $0.time.isFinite && (0...duration).contains($0.time) } &&
            frames.contains { $0.status == .valid } &&
            [loadMs, captureMs, composeMs].allSatisfy { (0...240_000).contains($0) } &&
            (0...preset.rawValue * 4).contains(recoveries)
    }
}

enum CCCLBStop: Error, Equatable {
    case user, dismissed, background, memory, timeout, terminated
    case staleSource, sourcePending, unsupported, busy, pip, canvasAccess, protectedMedia, unsupportedPlayer, notSeekable, mediaLoad, mediaDecode, noFrames, invalidResult, worker

    var message: String {
        switch self {
        case .user: return "Đã hủy lấy khung."
        case .dismissed: return "Đã đóng công cụ."
        case .background: return "Tác vụ đã dừng khi ứng dụng vào nền."
        case .memory: return "Tác vụ đã dừng để giải phóng bộ nhớ."
        case .timeout: return "Đã hết thời gian xử lý."
        case .terminated: return "WebKit đã dừng trình lấy khung."
        case .staleSource: return "Trang hoặc video nguồn đã thay đổi. Mở lại CCCLB từ trang hiện tại."
        case .sourcePending: return "Trang nguồn chưa sẵn sàng. Chờ trang tải rồi mở lại CCCLB."
        case .unsupported: return "Chưa tìm được nguồn MP4 hoặc HLS phù hợp để lấy khung."
        case .busy: return "CCCLB đang dọn một tác vụ khác. Hãy thử lại."
        case .pip: return "Đang có PiP. Quay lại trình duyệt để tự kết thúc PiP trước khi chạy CCCLB."
        case .canvasAccess: return "Đã tải video nhưng WebKit từ chối đọc ảnh từ canvas."
        case .protectedMedia: return "Video có bảo vệ nội dung."
        case .unsupportedPlayer: return "WebKit không nhận diện được định dạng video cho trình phát gốc."
        case .notSeekable: return "Video trực tiếp hoặc chưa có vùng có thể tua để lấy khung."
        case .mediaLoad: return "Trình lấy khung không tải được video. Link có thể hết hạn, máy chủ từ chối hoặc định dạng không đọc được."
        case .mediaDecode: return "WebKit không giải mã được video."
        case .noFrames: return "Không lấy được khung hình nào đã xác minh."
        case .invalidResult: return "Ảnh kết quả không hợp lệ hoặc vượt giới hạn."
        case .worker: return "Không thể chạy trình lấy khung."
        }
    }
}

struct CCCLBLifecycle {
    struct Ticket: Equatable {
        let workspace: UUID
        let job = UUID()
    }

    enum Phase: Equatable {
        case idle, acquiringSource, selecting, loading, capturing, finalizing, cleaning
        case previewReady, stopped(CCCLBStop)
    }

    private(set) var phase: Phase = .idle
    private(set) var ticket: Ticket?
    private(set) var worker: UUID?
    private var outcome: Phase?

    mutating func start(workspace: UUID) -> Ticket? {
        guard ticket == nil else { return nil }
        let next = Ticket(workspace: workspace)
        ticket = next
        phase = .acquiringSource
        return next
    }

    func accepts(_ ticket: Ticket, phase: Phase, worker: UUID? = nil) -> Bool {
        self.ticket == ticket && self.phase == phase && self.worker == worker
    }

    mutating func selectedSource(_ ticket: Ticket) -> Bool {
        guard accepts(ticket, phase: .acquiringSource) else { return false }
        phase = .selecting
        return true
    }

    mutating func load(_ ticket: Ticket, worker: UUID) -> Bool {
        guard accepts(ticket, phase: .selecting) else { return false }
        self.worker = worker
        phase = .loading
        return true
    }

    mutating func capture(_ ticket: Ticket, worker: UUID) -> Bool {
        guard accepts(ticket, phase: .loading, worker: worker) else { return false }
        phase = .capturing
        return true
    }

    mutating func finalize(_ ticket: Ticket, worker: UUID) -> Bool {
        guard accepts(ticket, phase: .capturing, worker: worker) else { return false }
        phase = .finalizing
        return true
    }

    mutating func finish(_ ticket: Ticket, reason: CCCLBStop?) -> Bool {
        guard self.ticket == ticket, phase != .cleaning,
              reason != nil || phase == .finalizing else { return false }
        outcome = reason.map(Phase.stopped) ?? .previewReady
        phase = .cleaning
        worker = nil
        return true
    }

    mutating func discardPendingPreview(reason: CCCLBStop) {
        guard phase == .cleaning, outcome == .previewReady else { return }
        outcome = .stopped(reason)
    }

    mutating func cleaned(_ ticket: Ticket) -> Bool {
        guard self.ticket == ticket, phase == .cleaning, let outcome else { return false }
        phase = outcome
        self.outcome = nil
        self.ticket = nil
        return true
    }
}
