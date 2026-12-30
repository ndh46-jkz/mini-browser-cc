import SwiftUI
import UIKit

/// Wrapper quanh UITextField để:
/// 1. Chạm vào thanh URL tự động bôi đen toàn bộ văn bản (ổn định trên iOS 18).
/// 2. Dùng bàn phím `.webSearch` có sẵn phím dấu cách (spacebar) và dấu chấm.
/// 3. Hỗ trợ focus tự động từ bên ngoài (ví dụ khi giữ nút Tabs mở tab mới).
extension Notification.Name {
    static let miniCCDismissKeyboard = Notification.Name("local.minibrowser.cc.dismissKeyboard")
}

struct URLTextField: UIViewRepresentable {
    static func dismissKeyboard() {
        NotificationCenter.default.post(name: .miniCCDismissKeyboard, object: nil)
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }
    var placeholder: String
    @Binding var text: String
    @Binding var requestFocus: Bool
    var textAlignment: NSTextAlignment = .left
    var isSaved = false
    var onEditingChanged: ((Bool) -> Void)? = nil
    var onSubmit: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIView(context: Context) -> UITextField {
        let tf = FocusTextField()
        tf.onAttach = { [weak coordinator = context.coordinator] field in
            coordinator?.scheduleFocus(for: field)
        }
        tf.placeholder = placeholder
        tf.text = text
        tf.textAlignment = textAlignment
        tf.font = UIFont.systemFont(ofSize: 14)
        tf.autocapitalizationType = .none
        tf.autocorrectionType = .no
        tf.keyboardType = .webSearch
        tf.returnKeyType = .go
        tf.clearButtonMode = .whileEditing
        tf.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        tf.delegate = context.coordinator
        tf.addTarget(context.coordinator, action: #selector(Coordinator.textChanged(_:)), for: .editingChanged)
        context.coordinator.observeDismiss(for: tf)
        return tf
    }

    func updateUIView(_ uiView: UITextField, context: Context) {
        uiView.textColor = isSaved ? .systemBlue : .label
        context.coordinator.parent = self
        if uiView.placeholder != placeholder {
            uiView.placeholder = placeholder
        }
        if !uiView.isFirstResponder && uiView.text != text {
            uiView.text = text
        }
        if requestFocus { context.coordinator.scheduleFocus(for: uiView) }
    }

    static func dismantleUIView(_ uiView: UITextField, coordinator: Coordinator) {
        (uiView as? FocusTextField)?.onAttach = nil
        coordinator.cancelFocus()
    }

    private final class FocusTextField: UITextField {
        var onAttach: ((UITextField) -> Void)?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil { onAttach?(self) }
        }
    }

    final class Coordinator: NSObject, UITextFieldDelegate {
        var parent: URLTextField
        private weak var textField: UITextField?
        private var dismissObserver: NSObjectProtocol?
        private var pendingFocus: DispatchWorkItem?

        init(_ parent: URLTextField) {
            self.parent = parent
        }

        deinit {
            if let obs = dismissObserver {
                NotificationCenter.default.removeObserver(obs)
            }
        }

        func observeDismiss(for tf: UITextField) {
            self.textField = tf
            if let obs = dismissObserver {
                NotificationCenter.default.removeObserver(obs)
            }
            dismissObserver = NotificationCenter.default.addObserver(
                forName: .miniCCDismissKeyboard,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                guard let self = self, let tf = self.textField else { return }
                if self.parent.requestFocus {
                    self.cancelFocus()
                    self.parent.requestFocus = false
                }
                if tf.isFirstResponder {
                    tf.resignFirstResponder()
                }
                if tf.text != self.parent.text {
                    tf.text = self.parent.text
                }
            }
        }

        func scheduleFocus(for field: UITextField) {
            guard parent.requestFocus, pendingFocus == nil else { return }
            let work = DispatchWorkItem { [weak self, weak field] in
                guard let self else { return }
                self.pendingFocus = nil
                guard self.parent.requestFocus, let field, field.window != nil else { return }
                self.parent.requestFocus = false
                if field.isFirstResponder {
                    field.selectAll(nil)
                } else {
                    field.becomeFirstResponder()
                }
            }
            pendingFocus = work
            DispatchQueue.main.async(execute: work)
        }

        func cancelFocus() {
            pendingFocus?.cancel()
            pendingFocus = nil
        }

        @objc func textChanged(_ sender: UITextField) {
            parent.text = sender.text ?? ""
        }

        func textFieldDidBeginEditing(_ textField: UITextField) {
            parent.onEditingChanged?(true)
            DispatchQueue.main.async { [weak textField] in
                if textField?.isFirstResponder == true { textField?.selectAll(nil) }
            }
        }

        /// Khi ẩn bàn phím mà không bấm Đi, luôn trả thanh URL về đúng link hiện tại (không F5 trang).
        func textFieldDidEndEditing(_ textField: UITextField) {
            parent.onEditingChanged?(false)
            if textField.text != parent.text {
                textField.text = parent.text
            }
        }

        func textFieldShouldReturn(_ textField: UITextField) -> Bool {
            parent.text = textField.text ?? ""
            textField.resignFirstResponder()
            parent.onSubmit()
            return true
        }
    }
}

/// UIKit arbitrates tap and hold in the same hit area.
/// Tắt safeAreaRegions trên UIHostingController để nút KHÔNG bị nhô lên khi mở bàn phím.
struct TapAndLongPressButton<Appearance: Equatable, Content: View>: UIViewRepresentable {
    let appearance: Appearance
    let label: String
    var minimumDuration: TimeInterval = 0.38
    var onTap: () -> Void
    var longPressLabel: String? = nil
    var onLongPress: (() -> Void)?
    @ViewBuilder var content: () -> Content

    func makeCoordinator() -> Coordinator {
        Coordinator(appearance: appearance, onTap: onTap, onLongPress: onLongPress)
    }

    func makeUIView(context: Context) -> UIView {
        let container = AccessibleButtonView()
        container.isAccessibilityElement = true
        container.accessibilityTraits = .button
        container.accessibilityLabel = label
        container.activate = { [weak coordinator = context.coordinator] in coordinator?.onTap() }
        updateAccessibilityActions(on: container, coordinator: context.coordinator)
        container.backgroundColor = .clear
        container.clipsToBounds = false

        let host = UIHostingController(rootView: content())
        host.view.backgroundColor = .clear
        host.view.isUserInteractionEnabled = false
        host.view.accessibilityElementsHidden = true
        if #available(iOS 16.4, *) {
            host.safeAreaRegions = []
        }
        host.view.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.topAnchor.constraint(equalTo: container.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            host.view.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: container.trailingAnchor)
        ])
        context.coordinator.host = host

        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleTap(_:)))
        let longPress = UILongPressGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleLongPress(_:)))
        longPress.minimumPressDuration = minimumDuration
        tap.require(toFail: longPress)

        container.addGestureRecognizer(tap)
        container.addGestureRecognizer(longPress)
        return container
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.onTap = onTap
        context.coordinator.onLongPress = onLongPress
        if uiView.accessibilityLabel != label { uiView.accessibilityLabel = label }
        updateAccessibilityActions(on: uiView, coordinator: context.coordinator)
        if context.coordinator.appearance != appearance {
            context.coordinator.appearance = appearance
            context.coordinator.host?.rootView = content()
        }
    }

    private func updateAccessibilityActions(on view: UIView, coordinator: Coordinator) {
        guard onLongPress != nil, let longPressLabel else {
            if view.accessibilityCustomActions != nil { view.accessibilityCustomActions = nil }
            return
        }
        guard view.accessibilityCustomActions?.first?.name != longPressLabel else { return }
        view.accessibilityCustomActions = [UIAccessibilityCustomAction(name: longPressLabel) { [weak coordinator] _ in
            guard let action = coordinator?.onLongPress else { return false }
            action()
            return true
        }]
    }

    private final class AccessibleButtonView: UIView {
        var activate: (() -> Void)?

        override func accessibilityActivate() -> Bool {
            guard let activate else { return false }
            activate()
            return true
        }
    }

    final class Coordinator: NSObject {
        var appearance: Appearance
        var onTap: () -> Void
        var onLongPress: (() -> Void)?
        private var press = ToolbarLongPress()
        var host: UIHostingController<Content>?

        init(appearance: Appearance, onTap: @escaping () -> Void, onLongPress: (() -> Void)?) {
            self.appearance = appearance
            self.onTap = onTap
            self.onLongPress = onLongPress
        }

        private func isInside(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let view = recognizer.view else { return false }
            return view.bounds.contains(recognizer.location(in: view))
        }

        @objc func handleTap(_ recognizer: UITapGestureRecognizer) {
            guard recognizer.state == .ended, isInside(recognizer) else { return }
            onTap()
        }

        @objc func handleLongPress(_ recognizer: UILongPressGestureRecognizer) {
            switch recognizer.state {
            case .began:
                press.begin(isInside(recognizer) ? onLongPress : nil)
            case .changed:
                if !isInside(recognizer) { press.cancel() }
            case .ended:
                let action = press.finish(inside: isInside(recognizer))
                action?()
            default:
                press.cancel()
            }
        }
    }
}