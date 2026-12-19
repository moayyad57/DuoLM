import Foundation
import PDFKit
import UIKit
import UniformTypeIdentifiers
import Vision

enum DocumentReader {
    /// Extracts text from a PDF (with automatic Vision OCR fallback for scanned PDFs) or text/code file.
    static func text(of url: URL) throws -> String {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let ext = url.pathExtension.lowercased()
        let text: String
        if ext == "pdf" {
            guard let doc = PDFDocument(url: url) else {
                throw SimpleError(L("تعذّر فتح ملف PDF.", "Could not open PDF file."))
            }
            var extracted = doc.string ?? ""
            if extracted.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                // Scanned PDF fallback: OCR up to the first 5 pages on-device.
                let pageCount = min(doc.pageCount, 5)
                var pages: [String] = []
                for idx in 0..<pageCount {
                    if let page = doc.page(at: idx) {
                        let img = page.thumbnail(of: CGSize(width: 1400, height: 1800), for: .mediaBox)
                        if let cg = img.cgImage {
                            let pageText = recognizeText(in: cg)
                            if !pageText.isEmpty { pages.append(pageText) }
                        }
                    }
                }
                extracted = pages.joined(separator: "\n\n")
            }
            text = extracted
        } else {
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            guard size < 20 << 20 else {
                throw SimpleError(L("الملف كبير. الحد 20 MB.", "The file is too large. The limit is 20 MB."))
            }
            let data = try Data(contentsOf: url)
            if let utf8 = String(data: data, encoding: .utf8) {
                text = utf8
            } else {
                text = String(decoding: data, as: UTF8.self)
            }
        }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw SimpleError(L("ما لقيت نصًا مقروءًا في الملف.", "No readable text found in the file."))
        }
        return text
    }

    private static func recognizeText(in cgImage: CGImage) -> String {
        let req = VNRecognizeTextRequest()
        req.recognitionLevel = .accurate
        req.recognitionLanguages = ["ar-SA", "en-US"]
        req.usesLanguageCorrection = true
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        try? handler.perform([req])
        return (req.results ?? []).compactMap { $0.topCandidates(1).first?.string }
            .joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Presents `UIDocumentPickerViewController` directly on the topmost UIKit view controller.
/// Copies picked files off the main thread so large documents/models never stall the UI.
/// Note: `UIFileSharingEnabled` and `LSSupportsOpeningDocumentsInPlace` must stay `false` in
/// `Info.plist` because enabling them triggers a `FILocalAppContainerCollection` watchdog hang
/// (`0x8BADF00D`) inside `com.apple.DocumentManager.Service` on iOS 27.2.1 / iPhone Duo.
@MainActor
final class SystemDocumentPicker: NSObject, UIDocumentPickerDelegate {
    static let shared = SystemDocumentPicker()

    private var completion: (([URL]) -> Void)?

    func present(allowsMultiple: Bool = false, contentTypes: [UTType] = [.item], completion: @escaping ([URL]) -> Void) {
        // Defer one tick so SwiftUI Menus finish dismissing before presenting UIKit modals.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            guard let presenter = Self.topViewController(), !presenter.isBeingDismissed else {
                completion([])
                return
            }
            self.completion = completion
            let picker = UIDocumentPickerViewController(forOpeningContentTypes: contentTypes, asCopy: true)
            picker.allowsMultipleSelection = allowsMultiple
            picker.shouldShowFileExtensions = true
            picker.modalPresentationStyle = .formSheet
            picker.delegate = self
            presenter.present(picker, animated: true)
        }
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        let handler = completion
        completion = nil
        // Copy picked files into a stable temp directory off the main thread so large files never freeze UI.
        Task.detached(priority: .userInitiated) {
            var copied: [URL] = []
            let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("DuoLMPicked", isDirectory: true)
            try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
            for url in urls {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                let dst = tempDir.appendingPathComponent("\(UUID().uuidString.prefix(8))_\(url.lastPathComponent)")
                do {
                    if FileManager.default.fileExists(atPath: dst.path) {
                        try FileManager.default.removeItem(at: dst)
                    }
                    try FileManager.default.copyItem(at: url, to: dst)
                    copied.append(dst)
                } catch {
                    copied.append(url)
                }
            }
            await MainActor.run {
                handler?(copied)
            }
        }
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        let handler = completion
        completion = nil
        handler?([])
    }

    private static func topViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .filter { $0.activationState == .foregroundActive }
        let fallbackScenes = scenes.isEmpty
            ? UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            : scenes
        let window = fallbackScenes.flatMap(\.windows).first(where: \.isKeyWindow) ?? fallbackScenes.flatMap(\.windows).first
        var vc = window?.rootViewController
        while let presented = vc?.presentedViewController, !presented.isBeingDismissed {
            vc = presented
        }
        return vc
    }
}
