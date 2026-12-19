import AVFoundation
import PhotosUI
import SwiftUI
import UIKit
import Vision

enum StudioTaskMode: String, CaseIterable, Identifiable {
    case imageToText
    case textToImage
    case imageToImage
    case toVideo

    var id: Self { self }
    var title: String {
        switch self {
        case .imageToText: L("صورة ← نص", "Image→Text")
        case .textToImage: L("نص ← صورة", "Text→Image")
        case .imageToImage: L("تعديل صورة", "Image→Image")
        case .toVideo: L("فيديو", "Video")
        }
    }
}

/// Unified Multimodal Studio for Image-Text-to-Text, Text-to-Image, Image-to-Image,
/// and Text/Image-to-Video.
///
/// - On-Device (100% offline): Vision OCR + Image Classification labels, plus smooth Ken Burns MP4 creation from any photo.
/// - Remote / Local GPU Server (Mac/PC/LAN/Cloud): Standard OpenAI-compatible `/images/generations`, `/images/edits`,
///   `/chat/completions` (vision), and customizable video endpoint.
struct MultimodalStudioView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss

    @State private var mode: StudioTaskMode = .imageToText
    @State private var prompt = ""
    @State private var pickedItem: PhotosPickerItem?
    @State private var sourceImage: UIImage?

    @State private var serverURL = UserDefaults.standard.string(forKey: "mm_serverURL") ?? ""
    @State private var modelName = UserDefaults.standard.string(forKey: "mm_modelName") ?? ""
    @State private var videoEndpoint = UserDefaults.standard.string(forKey: "mm_videoEndpoint") ?? ""
    @State private var apiKey = Keychain.read("mm_apiKey") ?? ""
    @State private var showServerConfig = false

    @State private var isBusy = false
    @State private var statusText = ""
    @State private var resultText = ""
    @State private var resultImage: UIImage?
    @State private var resultVideoURL: URL?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Picker("", selection: $mode) {
                        ForEach(StudioTaskMode.allCases) { item in
                            Text(item.title).tag(item)
                        }
                    }
                    .pickerStyle(.segmented)

                    builtInEngineCard

                    sourceAndPromptCard

                    actionButton

                    if !statusText.isEmpty {
                        Text(statusText)
                            .font(.caption)
                            .foregroundStyle(statusText.contains("خطأ") || statusText.contains("Error") ? Color.duoRed : Color.duoGreen)
                            .padding(.horizontal, 4)
                    }

                    resultCard

                    serverConfigCard
                }
                .padding(16)
            }
            .background(Color.ground.ignoresSafeArea())
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(L("استوديو الوسائط المتعددة", "Multimodal Studio"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L("تم", "Done")) { dismiss() }
                }
            }
            .onChange(of: pickedItem) { _, item in
                guard let item else { return }
                Task {
                    if let data = try? await item.loadTransferable(type: Data.self),
                       let img = UIImage(data: data) {
                        sourceImage = img
                    }
                }
            }
        }
    }

    private var builtInEngineCard: some View {
        let eng = LocalImageEngine.shared
        return Panel {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("المحرك المدمج (Core ML — بدون نت)", "Built-in Engine (Core ML — Offline)"))
                        .font(.headline)
                    Text(L("Apple Stable Diffusion 2.1 Palettized (~1.14 GB) • Text→Image & Image→Image",
                           "Apple Stable Diffusion 2.1 Palettized (~1.14 GB) • Text→Image & Image→Image"))
                        .font(.caption2).foregroundStyle(Color.quiet)
                }
                Spacer()
                Text(eng.isInstalled ? L("جاهز ✓", "Ready ✓") : L("غير محمّل", "Not installed"))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(eng.isInstalled ? Color.duoGreen : Color.quiet)
            }
            if eng.isDownloading {
                ProgressView(value: eng.downloadProgress).tint(Color.duoGreen)
                HStack {
                    Text(eng.downloadStatus).font(.caption).foregroundStyle(Color.quiet)
                    Spacer()
                    Text("\(Int(eng.downloadProgress * 100))%").font(.caption.monospacedDigit())
                    Button(L("إلغاء", "Cancel")) { eng.cancelDownload() }.font(.caption).foregroundStyle(Color.duoRed)
                }
            } else if eng.isGenerating {
                ProgressView(value: Double(eng.generationStep), total: Double(max(1, eng.generationTotalSteps))).tint(Color.duoRed)
                Text(L("توليد الصورة محلياً: خطوة \(eng.generationStep) / \(eng.generationTotalSteps)",
                       "Generating locally: step \(eng.generationStep) / \(eng.generationTotalSteps)"))
                    .font(.caption).foregroundStyle(Color.quiet)
            } else if eng.isInstalled {
                HStack {
                    Button(L("حذف المحرك لتوفير المساحة", "Delete Engine")) { eng.deleteModel() }
                        .font(.caption).foregroundStyle(Color.duoRed)
                }
            } else {
                Button {
                    eng.downloadModel()
                } label: {
                    Label(L("تنزيل المحرك المدمج (~1.14 GB)", "Download Built-in Engine (~1.14 GB)"), systemImage: "arrow.down.circle.fill")
                }
                .buttonStyle(StrongButton(tint: .duoGreen, text: .ground))
            }
            if let err = eng.lastError {
                Text(err).font(.caption).foregroundStyle(Color.duoRed)
            }
        }
    }

    private var sourceAndPromptCard: some View {
        Panel {
            if mode != .textToImage {
                HStack(spacing: 12) {
                    if let sourceImage {
                        Image(uiImage: sourceImage)
                            .resizable().scaledToFill()
                            .frame(width: 72, height: 72)
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.hairline))
                    } else {
                        RoundedRectangle(cornerRadius: 12)
                            .fill(Color.raised)
                            .frame(width: 72, height: 72)
                            .overlay(Image(systemName: "photo").foregroundStyle(Color.quiet))
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        PhotosPicker(selection: $pickedItem, matching: .images) {
                            Label(sourceImage == nil ? L("اختر صورة", "Pick Image") : L("تغيير الصورة", "Change Image"), systemImage: "photo.on.rectangle.angled")
                        }
                        .buttonStyle(QuietButton())
                        if sourceImage != nil {
                            Button(L("إزالة", "Remove")) { sourceImage = nil }
                                .font(.caption).foregroundStyle(Color.duoRed)
                        }
                    }
                }
            }

            Text(mode == .imageToText
                 ? L("سؤال اختياري عن الصورة", "Optional question about the image")
                 : L("وصف النتيجة المطلوبة (Prompt)", "Describe what you want (Prompt)"))
                .font(.caption).foregroundStyle(Color.quiet)
            TextEditor(text: $prompt)
                .frame(minHeight: 80)
                .padding(8)
                .scrollContentBackground(.hidden)
                .background(Color.raised, in: RoundedRectangle(cornerRadius: 12))
                .font(.callout)
        }
    }

    private var actionButton: some View {
        Button {
            Task { await runTask() }
        } label: {
            if isBusy {
                HStack(spacing: 8) {
                    ProgressView().tint(Color.ground)
                    Text(L("جاري التنفيذ…", "Working…"))
                }
            } else {
                Text(runButtonLabel)
            }
        }
        .buttonStyle(StrongButton())
        .disabled(isBusy || !canRun)
    }

    private var canRun: Bool {
        switch mode {
        case .imageToText, .imageToImage: sourceImage != nil
        case .textToImage: !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .toVideo: sourceImage != nil || !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    private var runButtonLabel: String {
        switch mode {
        case .imageToText: L("تحليل الصورة (OCR + تصنيف / Vision)", "Analyze Image (Vision / OCR)")
        case .textToImage: L("توليد الصورة", "Generate Image")
        case .imageToImage: L("تعديل الصورة", "Edit Image")
        case .toVideo: sourceImage != nil && videoEndpoint.isEmpty
            ? L("تحويل الصورة لفيديو متحرك (محلياً)", "Animate Photo to MP4 (On-Device)")
            : L("توليد فيديو عبر الخادم", "Generate Video via Server")
        }
    }

    @ViewBuilder
    private var resultCard: some View {
        if !resultText.isEmpty {
            Panel {
                HStack {
                    Text(L("النتيجة", "Result")).font(.headline)
                    Spacer()
                    Button(L("إرسال للمحادثة", "Send to Chat")) {
                        app.attachText(name: L("تحليل استوديو", "Studio Analysis"), text: resultText, image: sourceImage)
                        dismiss()
                    }
                    .font(.caption.weight(.semibold)).foregroundStyle(Color.duoGreen)
                }
                Text(resultText).font(.callout).textSelection(.enabled)
            }
        }
        if let resultImage {
            Panel {
                Text(L("الصورة الناتجة", "Generated Image")).font(.headline)
                Image(uiImage: resultImage)
                    .resizable().scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: 14))
                HStack {
                    Button(L("حفظ بالألبوم", "Save to Photos")) {
                        UIImageWriteToSavedPhotosAlbum(resultImage, nil, nil, nil)
                        statusText = L("تم حفظ الصورة في الاستديو!", "Saved to Photos!")
                    }
                    .buttonStyle(QuietButton())
                    Button(L("إرفاق للمحادثة", "Attach to Chat")) {
                        app.attachText(name: L("صورة مولّدة", "Generated Image"), text: prompt, image: resultImage)
                        dismiss()
                    }
                    .buttonStyle(QuietButton())
                }
            }
        }
        if let resultVideoURL {
            Panel {
                Text(L("الفيديو جاهز", "Video Ready")).font(.headline)
                Text(resultVideoURL.lastPathComponent).font(.caption.monospaced()).foregroundStyle(Color.quiet)
                ShareLink(item: resultVideoURL) {
                    Label(L("مشاركة / حفظ الفيديو", "Share / Save Video"), systemImage: "square.and.arrow.up")
                }
                .buttonStyle(StrongButton(tint: .duoGreen, text: .ground))
            }
        }
    }

    private var serverConfigCard: some View {
        Panel {
            Button {
                withAnimation(.snappy) { showServerConfig.toggle() }
            } label: {
                HStack {
                    Label(L("ربط خادم GPU للصور والفيديو (اختياري)", "GPU Server for Image & Video (Optional)"), systemImage: "server.rack")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    Image(systemName: showServerConfig ? "chevron.up" : "chevron.down")
                        .font(.caption).foregroundStyle(Color.quiet)
                }
                .foregroundStyle(Color.ink)
            }
            .buttonStyle(.plain)

            if showServerConfig {
                Text(L(
                    "نماذج توليد/تعديل الصور والفيديو الكبيرة (`FLUX`, `SDXL`, `Qwen-Image`, `Wan/LTX`) تحتاج GPU بذاكرة 8–24GB ولا تناسب حرارة ورام الآيفون مباشرةً. اربط هنا خادمك المحلي على نفس الواي فاي (مثل Draw Things / LM Studio / ComfyUI bridge) أو أي API متوافق مع OpenAI.",
                    "Diffusion/video models (`FLUX`, `SDXL`, `Wan/LTX`) require 8–24 GB VRAM. Point this to your LAN GPU server (Draw Things / LM Studio / ComfyUI bridge) or any OpenAI-compatible API."
                ))
                .font(.caption).foregroundStyle(Color.quiet)

                TextField("Base URL (e.g. http://192.168.1.10:1234/v1)", text: $serverURL)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .environment(\.layoutDirection, .leftToRight)
                    .padding(10).background(Color.raised, in: RoundedRectangle(cornerRadius: 10))
                    .onChange(of: serverURL) { _, v in UserDefaults.standard.set(v.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "mm_serverURL") }

                TextField("Model name (optional)", text: $modelName)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .environment(\.layoutDirection, .leftToRight)
                    .padding(10).background(Color.raised, in: RoundedRectangle(cornerRadius: 10))
                    .onChange(of: modelName) { _, v in UserDefaults.standard.set(v.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "mm_modelName") }

                TextField("Video Endpoint URL (optional)", text: $videoEndpoint)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .environment(\.layoutDirection, .leftToRight)
                    .padding(10).background(Color.raised, in: RoundedRectangle(cornerRadius: 10))
                    .onChange(of: videoEndpoint) { _, v in UserDefaults.standard.set(v.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "mm_videoEndpoint") }

                SecureField("API Key (Keychain, optional)", text: $apiKey)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .environment(\.layoutDirection, .leftToRight)
                    .padding(10).background(Color.raised, in: RoundedRectangle(cornerRadius: 10))
                    .onChange(of: apiKey) { _, v in Keychain.write("mm_apiKey", v.trimmingCharacters(in: .whitespacesAndNewlines)) }
            }
        }
    }

    // MARK: - Task Execution

    @MainActor
    private func runTask() async {
        isBusy = true
        statusText = ""
        resultText = ""
        resultImage = nil
        resultVideoURL = nil
        defer { isBusy = false }

        switch mode {
        case .imageToText:
            guard let img = sourceImage else { return }
            if !serverURL.isEmpty {
                do {
                    resultText = try await remoteVisionChat(image: img, question: prompt)
                    statusText = L("تم التحليل عبر خادم Vision بنجاح!", "Analyzed via Vision server!")
                    return
                } catch {
                    statusText = "Error: \(error.localizedDescription)"
                }
            }
            resultText = Self.onDeviceVisionAnalysis(image: img)
            statusText = L("تم التحليل محلياً 100% بدون إنترنت (OCR + تصنيف Vision).", "Analyzed 100% offline (Vision OCR + labels).")

        case .textToImage:
            if LocalImageEngine.shared.isInstalled {
                do {
                    resultImage = try await LocalImageEngine.shared.generate(prompt: prompt)
                    statusText = L("تم توليد الصورة محلياً 100% بدون نت!", "Image generated 100% offline!")
                    return
                } catch {
                    statusText = "Error: \(error.localizedDescription)"
                    return
                }
            }
            guard !serverURL.isEmpty else {
                statusText = L("نزّل المحرك المدمج بالأعلى (~1.14 GB) لتوليد الصور بدون نت.", "Download the built-in engine above (~1.14 GB) to generate offline.")
                return
            }
            do {
                resultImage = try await remoteGenerateImage(prompt: prompt)
                statusText = L("تم توليد الصورة بنجاح!", "Image generated!")
            } catch {
                statusText = "Error: \(error.localizedDescription)"
            }

        case .imageToImage:
            guard let img = sourceImage else { return }
            if LocalImageEngine.shared.isInstalled {
                do {
                    resultImage = try await LocalImageEngine.shared.generate(prompt: prompt, startingImage: img, strength: 0.65)
                    statusText = L("تم تعديل الصورة محلياً 100% بدون نت!", "Image edited 100% offline!")
                    return
                } catch {
                    statusText = "Error: \(error.localizedDescription)"
                    return
                }
            }
            guard !serverURL.isEmpty else {
                statusText = L("نزّل المحرك المدمج بالأعلى (~1.14 GB) لتعديل الصور بدون نت.", "Download the built-in engine above (~1.14 GB) to edit offline.")
                return
            }
            do {
                resultImage = try await remoteEditImage(image: img, prompt: prompt)
                statusText = L("تم تعديل الصورة بنجاح!", "Image edited!")
            } catch {
                statusText = "Error: \(error.localizedDescription)"
            }

        case .toVideo:
            if !videoEndpoint.isEmpty {
                do {
                    resultVideoURL = try await remoteGenerateVideo(image: sourceImage, prompt: prompt)
                    statusText = L("تم إنشاء الفيديو عبر الخادم!", "Video generated via server!")
                    return
                } catch {
                    statusText = "Error: \(error.localizedDescription)"
                }
            }
            if let img = sourceImage {
                do {
                    resultVideoURL = try await Self.renderLocalKenBurnsVideo(image: img)
                    statusText = L("تم إنشاء فيديو MP4 متحرك محلياً 100% بدون إنترنت!", "Created animated MP4 100% offline!")
                } catch {
                    statusText = "Error: \(error.localizedDescription)"
                }
            } else {
                statusText = L("خطأ: اختر صورة لصنع فيديو محلي، أو أضف Video Endpoint بالأسفل.", "Error: pick a photo for offline video, or set a Video Endpoint below.")
                showServerConfig = true
            }
        }
    }

    // MARK: - On-Device Offline Helpers

    private static func onDeviceVisionAnalysis(image: UIImage) -> String {
        guard let cg = image.cgImage else { return "" }
        var lines: [String] = []
        let classify = VNClassifyImageRequest()
        let ocr = VNRecognizeTextRequest()
        ocr.recognitionLevel = .accurate
        ocr.recognitionLanguages = ["ar-SA", "en-US"]
        let handler = VNImageRequestHandler(cgImage: cg, options: [:])
        try? handler.perform([classify, ocr])

        let topLabels = (classify.results ?? [])
            .filter { $0.confidence >= 0.25 }
            .prefix(8)
            .map { "\($0.identifier) (\(Int($0.confidence * 100))%)" }
        if !topLabels.isEmpty {
            lines.append(L("العناصر المكتشفة:", "Detected labels:") + "\n" + topLabels.joined(separator: ", "))
        }
        let text = (ocr.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
        if !text.isEmpty {
            lines.append(L("النص داخل الصورة (OCR):", "Text in image (OCR):") + "\n" + text)
        }
        return lines.isEmpty ? L("لم يُكتشف نص أو عناصر واضحة.", "No clear text or labels detected.") : lines.joined(separator: "\n\n")
    }

    /// Creates a crisp 4-second 1080×1080 smooth zoom-in MP4 clip from any photo 100% offline.
    private static func renderLocalKenBurnsVideo(image: UIImage) async throws -> URL {
        let outURL = FileManager.default.temporaryDirectory.appendingPathComponent("DuoLM_Clip_\(Int(Date().timeIntervalSince1970)).mp4")
        try? FileManager.default.removeItem(at: outURL)
        let size = CGSize(width: 1080, height: 1080)
        let fps: Int32 = 30
        let totalFrames = 120

        let writer = try AVAssetWriter(outputURL: outURL, fileType: .mp4)
        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: Int(size.width),
            AVVideoHeightKey: Int(size.height)
        ]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        let attrs: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32ARGB,
            kCVPixelBufferWidthKey as String: Int(size.width),
            kCVPixelBufferHeightKey as String: Int(size.height)
        ]
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: attrs)
        writer.add(input)
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)

        guard let cg = image.cgImage, let pool = adaptor.pixelBufferPool else {
            throw SimpleError("Could not initialize video renderer.")
        }
        let cs = CGColorSpaceCreateDeviceRGB()
        for f in 0..<totalFrames {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
            var pb: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pb)
            guard let pixelBuffer = pb else { continue }
            CVPixelBufferLockBaseAddress(pixelBuffer, [])
            if let ctx = CGContext(data: CVPixelBufferGetBaseAddress(pixelBuffer), width: Int(size.width), height: Int(size.height),
                                   bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(pixelBuffer),
                                   space: cs, bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue) {
                ctx.setFillColor(UIColor.black.cgColor)
                ctx.fill(CGRect(origin: .zero, size: size))
                let progress = CGFloat(f) / CGFloat(totalFrames - 1)
                let zoom = 1.0 + 0.14 * progress
                let drawSize = CGSize(width: size.width * zoom, height: size.height * zoom)
                let origin = CGPoint(x: (size.width - drawSize.width) / 2, y: (size.height - drawSize.height) / 2)
                ctx.draw(cg, in: CGRect(origin: origin, size: drawSize))
            }
            CVPixelBufferUnlockBaseAddress(pixelBuffer, [])
            adaptor.append(pixelBuffer, withPresentationTime: CMTime(value: Int64(f), timescale: fps))
        }
        input.markAsFinished()
        await writer.finishWriting()
        if writer.status != .completed {
            throw writer.error ?? SimpleError("Video export failed.")
        }
        return outURL
    }

    // MARK: - OpenAI-Compatible Remote / LAN GPU Helpers

    private func baseURLClean() -> String {
        var b = serverURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while b.hasSuffix("/") { b.removeLast() }
        return b
    }

    private func remoteVisionChat(image: UIImage, question: String) async throws -> String {
        guard let url = URL(string: "\(baseURLClean())/chat/completions"),
              let jpeg = image.jpegData(compressionQuality: 0.78) else { throw SimpleError("Invalid URL/image.") }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !apiKey.isEmpty { req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization") }
        let b64 = jpeg.base64EncodedString()
        let q = question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Describe this image in detail." : question
        let body: [String: Any] = [
            "model": modelName.isEmpty ? "gpt-4o-mini" : modelName,
            "messages": [[
                "role": "user",
                "content": [
                    ["type": "text", "text": q],
                    ["type": "image_url", "image_url": ["url": "data:image/jpeg;base64,\(b64)"]]
                ]
            ]]
        ]
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, _) = try await URLSession.shared.data(for: req)
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let choices = json?["choices"] as? [[String: Any]]
        let msg = choices?.first?["message"] as? [String: Any]
        return msg?["content"] as? String ?? String(decoding: data, as: UTF8.self)
    }

    private func remoteGenerateImage(prompt: String) async throws -> UIImage {
        guard let url = URL(string: "\(baseURLClean())/images/generations") else { throw SimpleError("Invalid URL.") }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !apiKey.isEmpty { req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization") }
        var body: [String: Any] = ["prompt": prompt, "n": 1, "size": "1024x1024", "response_format": "b64_json"]
        if !modelName.isEmpty { body["model"] = modelName }
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, _) = try await URLSession.shared.data(for: req)
        return try decodeImageResponse(data)
    }

    private func remoteEditImage(image: UIImage, prompt: String) async throws -> UIImage {
        guard let url = URL(string: "\(baseURLClean())/images/edits"),
              let png = image.pngData() else { throw SimpleError("Invalid URL/image.") }
        let boundary = "DuoLM-\(UUID().uuidString)"
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        if !apiKey.isEmpty { req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization") }
        var body = Data()
        func addField(_ name: String, _ value: String) {
            body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8))
        }
        addField("prompt", prompt)
        addField("response_format", "b64_json")
        if !modelName.isEmpty { addField("model", modelName) }
        body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"image\"; filename=\"source.png\"\r\nContent-Type: image/png\r\n\r\n".utf8))
        body.append(png)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        req.httpBody = body
        let (data, _) = try await URLSession.shared.data(for: req)
        return try decodeImageResponse(data)
    }

    private func remoteGenerateVideo(image: UIImage?, prompt: String) async throws -> URL {
        guard let url = URL(string: videoEndpoint.trimmingCharacters(in: .whitespacesAndNewlines)) else { throw SimpleError("Invalid video endpoint.") }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !apiKey.isEmpty { req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization") }
        var payload: [String: Any] = ["prompt": prompt]
        if let image, let b64 = image.jpegData(compressionQuality: 0.8)?.base64EncodedString() {
            payload["image"] = b64
        }
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)
        let (data, resp) = try await URLSession.shared.data(for: req)
        if let http = resp as? HTTPURLResponse, http.mimeType?.contains("video") == true {
            let out = FileManager.default.temporaryDirectory.appendingPathComponent("DuoLM_Gen_\(Int(Date().timeIntervalSince1970)).mp4")
            try data.write(to: out)
            return out
        }
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let str = json["video_url"] as? String ?? json["url"] as? String,
           let vidURL = URL(string: str) {
            let (vidData, _) = try await URLSession.shared.data(from: vidURL)
            let out = FileManager.default.temporaryDirectory.appendingPathComponent("DuoLM_Gen_\(Int(Date().timeIntervalSince1970)).mp4")
            try vidData.write(to: out)
            return out
        }
        throw SimpleError("Unexpected video response from server.")
    }

    private func decodeImageResponse(_ data: Data) throws -> UIImage {
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        if let arr = json?["data"] as? [[String: Any]], let first = arr.first {
            if let b64 = first["b64_json"] as? String, let imgData = Data(base64Encoded: b64), let img = UIImage(data: imgData) {
                return img
            }
        }
        if let direct = UIImage(data: data) { return direct }
        throw SimpleError(String(decoding: data.prefix(200), as: UTF8.self))
    }
}
