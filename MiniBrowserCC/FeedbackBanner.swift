import SwiftUI
import UIKit

struct FeedbackBanner: View {
    let message: String
    var detail: String? = nil
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil
    var close: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .font(.subheadline.bold())
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(message).font(.subheadline.weight(.semibold)).lineLimit(2)
                if let detail {
                    Text(detail).font(.caption).foregroundColor(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            Button(action: close) {
                Image(systemName: "xmark")
                    .font(.caption.bold())
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Đóng thông báo")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .transition(.opacity.combined(with: .move(edge: .top)))
    }
}

struct UndoFeedback: View {
    let store: BrowserStore
    @ObservedObject var state: ContentFeedback
    var importantMessage: String? = nil
    var dismissImportant: (() -> Void)? = nil
    @State private var collapsed = false

    var body: some View {
        if state.undoDepth > 0 {
            if collapsed && !state.undoWasStale && importantMessage == nil {
                Button("Hoàn tác", action: undo)
                    .buttonStyle(.borderedProminent)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                FeedbackBanner(message: importantMessage ?? (state.undoWasStale
                    ? "Dữ liệu đã thay đổi. Thao tác cũ không còn hoàn tác được."
                    : state.lastAction),
                               detail: state.undoDepth > 1 ? "\(state.undoDepth) thao tác" : nil,
                               actionTitle: "Hoàn tác", action: undo) {
                    if importantMessage != nil {
                        dismissImportant?()
                    } else {
                        store.dismissStaleUndo()
                        collapsed = true
                    }
                }
            }
        } else if state.undoWasStale {
            FeedbackBanner(message: "Dữ liệu đã thay đổi. Thao tác này không còn hoàn tác được.") {
                store.dismissStaleUndo()
            }
        }
    }

    private func undo() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        withAnimation(.spring(response: 0.24, dampingFraction: 0.85)) {
            store.undoLastAction()
        }
    }
}

struct FeedbackSurface<Notice: View>: View {
    let store: BrowserStore
    @ObservedObject var state: ContentFeedback
    var importantMessage: String? = nil
    var dismissImportant: (() -> Void)? = nil
    @ViewBuilder var notice: () -> Notice

    var body: some View {
        ZStack {
            UndoFeedback(store: store, state: state, importantMessage: importantMessage,
                         dismissImportant: dismissImportant)
            if state.undoDepth == 0 && !state.undoWasStale {
                notice()
            }
        }
    }
}
