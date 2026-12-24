import SwiftUI
import UIKit

private let feedbackBackground = Color(red: 237 / 255, green: 237 / 255, blue: 239 / 255)
private let feedbackText = Color(red: 32 / 255, green: 32 / 255, blue: 36 / 255)
private let feedbackSecondary = Color(red: 87 / 255, green: 87 / 255, blue: 94 / 255)
private let feedbackAction = Color(red: 0, green: 82 / 255, blue: 170 / 255)

private let feedbackBorder = Color(red: 32 / 255, green: 32 / 255, blue: 36 / 255).opacity(0.24)
private let feedbackDivider = Color(red: 32 / 255, green: 32 / 255, blue: 36 / 255).opacity(0.14)

struct CopyFeedback: View {
    var body: some View {
        Label("Đã sao chép", systemImage: "checkmark")
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(feedbackText)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(feedbackBackground, in: RoundedRectangle(cornerRadius: 12))
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(feedbackBorder, lineWidth: 1)
            )
            .padding(.bottom, 4)
            .allowsHitTesting(false)
            .transition(.opacity)
    }
}

struct FeedbackBanner: View {
    let message: String
    var detail: String? = nil
    var icon: String = "info.circle"
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil
    var close: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            if let actionTitle, let action {
                Button(action: action) {
                    Text(actionTitle)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(feedbackAction)
                        .padding(.horizontal, 14)
                        .frame(minHeight: 50)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                Rectangle()
                    .fill(feedbackDivider)
                    .frame(width: 1, height: 28)
            }
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(feedbackSecondary)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(message)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(feedbackText)
                        .lineLimit(2)
                    if let detail {
                        Text(detail)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(feedbackSecondary)
                            .lineLimit(1)
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            Spacer(minLength: 0)
            Rectangle()
                .fill(feedbackDivider)
                .frame(width: 1, height: 28)
            Button(action: close) {
                Image(systemName: "xmark")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(feedbackSecondary)
                    .frame(width: 48, height: 50)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Đóng thông báo")
        }
        .background(feedbackBackground, in: RoundedRectangle(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(feedbackBorder, lineWidth: 1)
        )
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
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
    var showCopy = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            feedback
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: showCopy)
    }

    @ViewBuilder private var feedback: some View {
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
            } else if showCopy {
                CopyFeedback()
            }
        }
    }

    private func undo(_ id: UUID) {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        let animation: Animation? = !reduceMotion && store.animatesUndoRowInsertion(id)
            ? .spring(response: 0.24, dampingFraction: 0.85) : nil
        withAnimation(animation) {
            let applied = store.undoLastAction(id: id, on: surface)
            Diagnostics.shared.usage(.undoTap, surface: .banner, outcome: applied ? .done : .stale)
        }
    }
}

struct FeedbackSurface<Notice: View>: View {
    let store: BrowserStore
    @ObservedObject var state: ContentFeedback
    var importantMessage: String? = nil
    var dismissImportant: (() -> Void)? = nil
    var contextMessage: String? = nil
    var noticeID: UUID?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ViewBuilder var notice: () -> Notice

    var body: some View {
        ZStack {
            if state.surface == .browser {
                if state.actionID != nil || state.undoWasStale {
                    UndoFeedback(store: store, state: state, surface: .browser, importantMessage: importantMessage,
                                 dismissImportant: dismissImportant, contextMessage: contextMessage)
                } else {
                    notice()
                }
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: noticeID)
    }
}
