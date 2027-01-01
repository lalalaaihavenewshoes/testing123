import ReplayKit
import SwiftUI

/// The system broadcast button, limited to our extension.
struct BroadcastPicker: UIViewRepresentable {
    final class Picker: RPSystemBroadcastPickerView {
        override func layoutSubviews() {
            super.layoutSubviews()
            for case let button as UIButton in subviews {
                button.frame = bounds
                button.setImage(nil, for: .normal)
                button.setTitle("Start Translating", for: .normal)
                button.setTitleColor(.white, for: .normal)
                button.titleLabel?.font = .preferredFont(forTextStyle: .headline)
                button.backgroundColor = .systemBlue
                button.layer.cornerRadius = 10
            }
        }
    }

    /// Read from the installed bundle, because re-signing can change the identifier.
    private var extensionID: String? {
        guard let folder = Bundle.main.builtInPlugInsURL,
              let items = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        else { return nil }
        return items.first { $0.pathExtension == "appex" }
            .flatMap { Bundle(url: $0)?.bundleIdentifier }
    }

    func makeUIView(context: Context) -> Picker {
        let picker = Picker(frame: CGRect(x: 0, y: 0, width: 220, height: 48))
        picker.preferredExtension = extensionID
        picker.showsMicrophoneButton = false
        return picker
    }

    func updateUIView(_ picker: Picker, context: Context) {}
}
