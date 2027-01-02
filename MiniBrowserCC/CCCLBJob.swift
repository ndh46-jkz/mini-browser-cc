import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

enum FrameSampling: String, CaseIterable {
    case standard = "Mặc định", offset = "Lệch mốc", middle = "Ưu tiên phần giữa", tail = "Ưu tiên phần cuối"

    func fraction(_ index: Int, _ count: Int) -> Double {
        let step = Double(index) / Double(count - 1)
        switch self {
        case .standard: return (5 + 93 * step) / 100
        case .offset: return (5 + 93 * (Double(index) + 0.5) / Double(count)) / 100
        case .middle: return (25 + 50 * step) / 100
        case .tail: return (55 + 43 * step) / 100
        }
    }
}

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

    var interruption: String?
    var http: Int?
    var issue: String? {
        let causes = ["segment": "Lỗi tải đoạn video", "playlist": "Lỗi tải playlist", "media": "Lỗi phát video",
                      "rangeBudget": "Đã tới giới hạn dữ liệu lấy khung", "mediaLoad": "Không tải được video", "mediaDecode": "Lỗi giải mã", "timeout": "Hết thời gian",
                      "seekFailed": "Không tua được", "frameUnavailable": "Chưa nhận được khung mới",
                      "codec": "Codec không hỗ trợ", "notSeekable": "Không có vùng tua"]
        guard let interruption else { return nil }
        let text = causes[interruption] ?? "Gián đoạn khi lấy khung"
        if let http, (100...599).contains(http) { return text + " · HTTP " + String(http) }
        return text
    }

    let duration: Double
    let frames: [Frame]
    var loadMs: Int
    var captureMs: Int
    let composeMs: Int
    let recoveries: Int

    func preserves(_ previous: Self) -> Bool {
        guard duration == previous.duration, frames.count == previous.frames.count else { return false }
        return zip(frames, previous.frames).allSatisfy { new, old in
            old.status != .valid || (new.status == .valid && new.time == old.time)
        }
    }

    func isUsable(for preset: CCCLBPreset) -> Bool {
        duration.isFinite && duration > 0 && frames.count == preset.rawValue &&
            frames.allSatisfy { $0.time.isFinite && (0...duration).contains($0.time) } &&
            frames.contains { $0.status == .valid } &&
            [loadMs, captureMs, composeMs].allSatisfy { (0...480_000).contains($0) } &&
            (0...preset.rawValue * 4).contains(recoveries)
    }
}

enum CCCLBStop: Error, Equatable {
    case rangeBudget, accessDenied, expiredURL
    case user, dismissed, background, memory, timeout, terminated
    case staleSource, sourcePending, sourceUnanchored, sourceHTTPFailure, unsupported, busy, canvasAccess, protectedMedia, unsupportedPlayer, workerInit, mediaRequestTimeout, mediaMetadataTimeout, notSeekable, mediaLoad, mediaDecode, seekFailed, frameUnavailable, noFrames, noImprovement, invalidResult, worker

    var message: String {
        switch self {
        case .rangeBudget: return "Đã dừng để tránh tải cả video. Có thể dùng bản đã tải trong Kho."
        case .accessDenied: return "Máy chủ từ chối quyền truy cập. Kiểm tra phiên đăng nhập."
        case .expiredURL: return "Liên kết hết hạn. Hãy dò lại."
        case .user: return "Đã hủy lấy khung."
        case .dismissed: return "Đã đóng công cụ."
        case .background: return "Tác vụ đã dừng khi ứng dụng vào nền."
        case .memory: return "Tác vụ đã dừng để giải phóng bộ nhớ."
        case .timeout: return "Đã hết thời gian xử lý."
        case .terminated: return "WebKit đã dừng trình lấy khung."
        case .staleSource: return "Trang hoặc video nguồn đã thay đổi. Bấm Dò lại để chuyển nguồn."
        case .sourcePending: return "Trang nguồn chưa sẵn sàng. Chờ trang tải rồi bấm Dò lại."
        case .sourceUnanchored: return "Chưa xác định được trang nguồn. Chờ trang hiện rồi bấm Dò lại."
        case .sourceHTTPFailure: return "Trang nguồn trả lỗi HTTP. Kiểm tra trang rồi thử lại."
        case .unsupported: return "Chưa tìm được nguồn MP4 hoặc HLS phù hợp để lấy khung."
        case .busy: return "CCCLB đang dọn một tác vụ khác. Hãy thử lại."
        case .canvasAccess: return "Đã tải video nhưng WebKit từ chối đọc ảnh từ canvas."
        case .protectedMedia: return "Video có bảo vệ nội dung."
        case .unsupportedPlayer: return "WebKit không nhận diện được định dạng video cho trình phát gốc."
        case .workerInit: return "WebKit không khởi tạo được trình lấy khung."
        case .mediaRequestTimeout: return "Hết thời gian nhận phản hồi video."
        case .mediaMetadataTimeout: return "Đã nhận video nhưng chưa có dữ liệu khung hình để lấy ảnh."
        case .notSeekable: return "Video trực tiếp hoặc chưa có vùng có thể tua để lấy khung."
        case .mediaLoad: return "Trình lấy khung không tải được video. Link có thể hết hạn, máy chủ từ chối hoặc định dạng không đọc được."
        case .mediaDecode: return "WebKit không giải mã được video."
        case .seekFailed: return "Video đã tải nhưng không tua được tới vị trí cần lấy khung."
        case .frameUnavailable: return "Đã tua video nhưng trình phát chưa cho khung hình xác minh được."
        case .noImprovement: return "Không thêm được khung hợp lệ."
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

// Scriptable tries the stream's origin unconditionally. Only a media locator
// already same-origin with the verified source document can use that context.
enum CCCLBPlaybackContext {
    static func sameOriginBase(page: String, media: String, kind: String) -> URL? {
        guard ["MP4", "HLS"].contains(kind), let pageOrigin = httpsOrigin(page), let mediaOrigin = httpsOrigin(media),
              pageOrigin.absoluteString == mediaOrigin.absoluteString else { return nil }
        return pageOrigin
    }

    static func httpsOrigin(_ raw: String) -> URL? {
        guard var parts = URLComponents(string: raw), parts.scheme?.lowercased() == "https",
              let host = parts.host?.lowercased(), !host.isEmpty,
              parts.user == nil, parts.password == nil else { return nil }
        parts.scheme = "https"
        parts.host = host
        if parts.port == 443 { parts.port = nil }
        parts.path = "/"
        parts.query = nil
        parts.fragment = nil
        return parts.url
    }
}

enum MediaNavigationOutcome {
    // Cocoa exposes APIError::Plugin::PlugInWillHandleLoad (204) in
    // WebKitErrorDomain. This is unrelated to the HTTP 204 response status.
    static func isMediaHandoff(_ error: NSError) -> Bool {
        error.domain == "WebKitErrorDomain" && error.code == 204
    }

    static func responseIsMedia(_ response: HTTPURLResponse) -> Bool {
        (response.statusCode == 200 || response.statusCode == 206) &&
            ["video/mp4", "application/vnd.apple.mpegurl", "application/x-mpegurl",
             "audio/mpegurl", "audio/x-mpegurl"].contains(response.mimeType?.lowercased() ?? "")
    }
}

struct CCCLBRuntimeEvidence: Decodable {
    enum Stage: String, CaseIterable, Decodable {
        case request, metadata, seek, decode, canvas, compose
    }

    let stage: Stage
    let readyState: Int
    let networkState: Int
    let mediaError: Int
    let metadata: Bool
    let seekable: Bool
    let decoded: Bool
    let verifiedFrame: Bool
    let elapsed: [String: Int]

    var isValid: Bool {
        (0...4).contains(readyState) && (0...3).contains(networkState) && (0...4).contains(mediaError) &&
            elapsed.count <= Stage.allCases.count &&
            elapsed.allSatisfy { Stage(rawValue: $0.key) != nil && (0...480_000).contains($0.value) }
    }
}

enum CCCLBHLSEvidence {
    enum Milestone: String {
        case loopbackDocument, attached, manifestLoaded, manifestParsed, segmentLoaded, segmentBuffered, playbackRejected
    }

    enum Stage: String {
        case playlist, segment, codec, media
    }

    case capability(bundled: Bool, supported: Bool, mse: Bool, mms: Bool)
    case milestone(Milestone)
    case failure(Stage, status: Int?, fatal: Bool)
}
