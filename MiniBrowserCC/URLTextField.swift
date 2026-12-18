import SwiftUI
import UIKit

/// Wrapper quanh UITextField để:
/// 1. Chạm vào thanh URL tự động bôi đen toàn bộ văn bản (ổn định trên iOS 18).
/// 2. Hỗ trợ focus tự động từ bên ngoài (ví dụ khi giữ nút Tabs mở tab mới).
struct URLTextField: UIViewRepresentable {
    var placeholder: String
    @Binding var text: String
    @Binding var requestFocus: Bool
    var textAlignment: NSTextAlignment = .left
    var onSubmit: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIView(context: Context) -> UITextField {
        let tf = UITextField()
        tf.placeholder = placeholder
        tf.text = text
        tf.textAlignment = textAlignment
        tf.font = UIFont.systemFont(ofSize: 14)
        tf.autocapitalizationType = .none
        tf.autocorrectionType = .no
        tf.keyboardType = .URL
        tf.returnKeyType = .go
        tf.clearButtonMode = .whileEditing
        tf.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        tf.delegate = context.coordinator
        tf.addTarget(context.coordinator, action: #selector(Coordinator.textChanged(_:)), for: .editingChanged)
        return tf
    }

    func updateUIView(_ uiView: UITextField, context: Context) {
        context.coordinator.parent = self
        if uiView.placeholder != placeholder {
            uiView.placeholder = placeholder
        }
        if !uiView.isFirstResponder && uiView.text != text {
            uiView.text = text
        }
        if requestFocus {
            DispatchQueue.main.async {
                self.requestFocus = false
                uiView.becomeFirstResponder()
                uiView.selectAll(nil)
            }
        }
    }

    final class Coordinator: NSObject, UITextFieldDelegate {
        var parent: URLTextField

        init(_ parent: URLTextField) {
            self.parent = parent
        }

        @objc func textChanged(_ sender: UITextField) {
            parent.text = sender.text ?? ""
        }

        func textFieldDidBeginEditing(_ textField: UITextField) {
            DispatchQueue.main.async {
                textField.selectAll(nil)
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
