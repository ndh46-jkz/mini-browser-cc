import SwiftUI
import UIKit

struct FeedbackBanner: View {
    let message: String
    var detail: String? = nil
    var icon: String = "info.circle"
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil
    var close: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            if let actionTitle, let action {
                Button(action: action) {
                    Text(actionTitle).font(.footnote.weight(.medium))
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(Color.accentColor)
            }
            Image(systemName: icon)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(message).font(.footnote).lineLimit(2)
                if let detail {
                    Text(detail).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            Button(action: close) {
                Image(systemName: "xmark")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Đóng thông báo")
        }
        .padding(.leading, 12)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10))
        .padding(.horizontal, 14)
        .padding(.vertical, 4)
        .transition(.opacity)
    }
}

struct UndoFeedback: View {
    let store: BrowserStore
    @ObservedObject var state: ContentFeedback
    let surface: FeedbackSurfaceID
    var importantMessage: String? = nil
    var dismissImportant: (() -> Void)? = nil
    var contextMessage: String? = nil

    var body: some View {
        if state.surface == surface {
            if let id = state.actionID {
                let valid = store.canOfferUndo(id, on: surface)
                let action: (() -> Void)? = valid ? { undo(id) } : nil
                FeedbackBanner(
                    message: importantMessage ?? (valid ? state.lastAction : "Thao tác đã thay đổi"),
                    detail: contextMessage ?? (state.undoDepth > 1 ? "\(state.undoDepth) thao tác" : nil),
                    icon: valid ? "arrow.uturn.backward" : "exclamationmark.circle",
                    actionTitle: valid ? "Hoàn tác" : nil, action: action
                ) {
                    if importantMessage != nil {
                        dismissImportant?()
                    } else {
                        store.dismissUndoFeedback(id, on: surface)
                    }
                }
                .id(id)
                .onAppear { store.presentUndoFeedback(id, on: surface) }
            } else if state.undoWasStale {
                FeedbackBanner(message: "Thao tác đã thay đổi", icon: "exclamationmark.circle") {
                    store.dismissUndoFeedback(nil, on: surface)
                }
            }
        }
    }

    private func undo(_ id: UUID) {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        withAnimation(.spring(response: 0.24, dampingFraction: 0.85)) {
            _ = store.undoLastAction(id: id, on: surface)
        }
    }
}

struct FeedbackSurface<Notice: View>: View {
    let store: BrowserStore
    @ObservedObject var state: ContentFeedback
    var importantMessage: String? = nil
    var dismissImportant: (() -> Void)? = nil
    var contextMessage: String? = nil
    @ViewBuilder var notice: () -> Notice

    var body: some View {
        if state.surface == .browser {
            if state.actionID != nil || state.undoWasStale {
                UndoFeedback(store: store, state: state, surface: .browser, importantMessage: importantMessage,
                             dismissImportant: dismissImportant, contextMessage: contextMessage)
            } else {
                notice()
            }
        }
    }
}
