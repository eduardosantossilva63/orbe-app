import SwiftUI
import UIKit
import PhotosUI
import MessageUI
import UniformTypeIdentifiers

// Pontes para seletores do iOS: foto/câmera, documento, e-mail pronto e
// compartilhamento. Tudo passa pela mão do Eduardo — a Orbe prepara, ele decide.

struct PhotoPicker: UIViewControllerRepresentable {
    var onPick: (Data?) -> Void

    func makeUIViewController(context: Context) -> PHPickerViewController {
        var config = PHPickerConfiguration()
        config.filter = .images
        config.selectionLimit = 1
        let picker = PHPickerViewController(configuration: config)
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ vc: PHPickerViewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(onPick: onPick) }

    final class Coordinator: NSObject, PHPickerViewControllerDelegate {
        let onPick: (Data?) -> Void
        init(onPick: @escaping (Data?) -> Void) { self.onPick = onPick }

        func picker(_ picker: PHPickerViewController,
                    didFinishPicking results: [PHPickerResult]) {
            guard let provider = results.first?.itemProvider,
                  provider.canLoadObject(ofClass: UIImage.self) else {
                onPick(nil)
                return
            }
            provider.loadObject(ofClass: UIImage.self) { [onPick] objeto, _ in
                let dados = (objeto as? UIImage).flatMap { Self.jpegReduzido($0) }
                DispatchQueue.main.async { onPick(dados) }
            }
        }

        static func jpegReduzido(_ imagem: UIImage, maxLado: CGFloat = 1024) -> Data? {
            let tamanho = imagem.size
            let maior = max(tamanho.width, tamanho.height)
            guard maior > maxLado else {
                return imagem.jpegData(compressionQuality: 0.8)
            }
            let escala = maxLado / maior
            let novo = CGSize(width: tamanho.width * escala,
                              height: tamanho.height * escala)
            let renderer = UIGraphicsImageRenderer(size: novo)
            let reduzida = renderer.image { _ in
                imagem.draw(in: CGRect(origin: .zero, size: novo))
            }
            return reduzida.jpegData(compressionQuality: 0.8)
        }
    }
}

struct CameraPicker: UIViewControllerRepresentable {
    var onPick: (Data?) -> Void

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ vc: UIImagePickerController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(onPick: onPick) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate,
                             UINavigationControllerDelegate {
        let onPick: (Data?) -> Void
        init(onPick: @escaping (Data?) -> Void) { self.onPick = onPick }

        func imagePickerController(_ picker: UIImagePickerController,
                                   didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            let imagem = info[.originalImage] as? UIImage
            onPick(imagem.flatMap { PhotoPicker.Coordinator.jpegReduzido($0) })
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            onPick(nil)
        }
    }
}

struct DocumentPicker: UIViewControllerRepresentable {
    var onPick: (URL?) -> Void

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let tipos: [UTType] = [.plainText, .commaSeparatedText, .json, .pdf,
                               UTType(filenameExtension: "md") ?? .plainText]
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: tipos)
        picker.delegate = context.coordinator
        picker.allowsMultipleSelection = false
        return picker
    }

    func updateUIViewController(_ vc: UIDocumentPickerViewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(onPick: onPick) }

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onPick: (URL?) -> Void
        init(onPick: @escaping (URL?) -> Void) { self.onPick = onPick }

        func documentPicker(_ controller: UIDocumentPickerViewController,
                            didPickDocumentsAt urls: [URL]) {
            onPick(urls.first)
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            onPick(nil)
        }
    }
}

struct MailComposer: UIViewControllerRepresentable {
    var draft: MailDraft
    var onDone: () -> Void

    func makeUIViewController(context: Context) -> MFMailComposeViewController {
        let vc = MFMailComposeViewController()
        if !draft.destinatario.isEmpty {
            vc.setToRecipients([draft.destinatario])
        }
        vc.setSubject(draft.assunto)
        vc.setMessageBody(draft.corpo, isHTML: false)
        vc.mailComposeDelegate = context.coordinator
        return vc
    }

    func updateUIViewController(_ vc: MFMailComposeViewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(onDone: onDone) }

    final class Coordinator: NSObject, MFMailComposeViewControllerDelegate {
        let onDone: () -> Void
        init(onDone: @escaping () -> Void) { self.onDone = onDone }

        func mailComposeController(_ controller: MFMailComposeViewController,
                                   didFinishWith result: MFMailComposeResult,
                                   error: Error?) {
            onDone()
        }
    }

    static var disponivel: Bool { MFMailComposeViewController.canSendMail() }
}

struct ShareSheet: UIViewControllerRepresentable {
    var items: [Any]
    var onDone: () -> Void

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let vc = UIActivityViewController(activityItems: items, applicationActivities: nil)
        vc.completionWithItemsHandler = { _, _, _, _ in onDone() }
        return vc
    }

    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}
