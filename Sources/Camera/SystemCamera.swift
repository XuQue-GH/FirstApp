import SwiftUI
import UIKit

/// 系统相机：照片、视频都由系统界面来拍，行为和自带相机完全一样
struct CapturedMedia {
    enum Kind {
        case photo(Data)
        case video(URL)
    }
    let kind: Kind
}

struct SystemCameraView: UIViewControllerRepresentable {
    let onCapture: (CapturedMedia) -> Void
    let onCancel: () -> Void

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.mediaTypes = ["public.image", "public.movie"]
        picker.videoQuality = .typeHigh
        picker.videoMaximumDuration = 300
        picker.allowsEditing = false
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) { }

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        private let parent: SystemCameraView

        init(_ parent: SystemCameraView) {
            self.parent = parent
        }

        func imagePickerController(_ picker: UIImagePickerController,
                                   didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            if let url = info[.mediaURL] as? URL {
                // 系统给的临时文件随时会没，先拷一份自己的
                let copy = FileManager.default.temporaryDirectory
                    .appendingPathComponent("sys-\(UUID().uuidString).mov")
                try? FileManager.default.removeItem(at: copy)
                if (try? FileManager.default.copyItem(at: url, to: copy)) != nil {
                    parent.onCapture(CapturedMedia(kind: .video(copy)))
                } else {
                    parent.onCancel()
                }
            } else if let image = info[.originalImage] as? UIImage,
                      let data = image.jpegData(compressionQuality: 0.95) {
                parent.onCapture(CapturedMedia(kind: .photo(data)))
            } else {
                parent.onCancel()
            }
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            parent.onCancel()
        }
    }
}
