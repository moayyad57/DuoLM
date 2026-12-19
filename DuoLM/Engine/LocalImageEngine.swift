import CoreGraphics
import CoreML
import Foundation
import Observation
import StableDiffusion
import UIKit

/// 100% on-device, zero-external-server Text-to-Image & Image-to-Image engine
/// powered by Apple's `ml-stable-diffusion` (Core ML + Apple Neural Engine).
/// Uses `apple/coreml-stable-diffusion-2-1-base-palettized` (`split_einsum_v2/compiled`, ~1.14 GB).
@MainActor @Observable
final class LocalImageEngine {
    static let shared = LocalImageEngine()

    private(set) var isInstalled = false
    private(set) var isDownloading = false
    private(set) var downloadProgress: Double = 0
    private(set) var downloadStatus = ""
    private(set) var isGenerating = false
    private(set) var generationStep = 0
    private(set) var generationTotalSteps = 20
    var lastError: String?

    @ObservationIgnored private var pipeline: StableDiffusionPipeline?
    @ObservationIgnored private var downloadTask: Task<Void, Never>?

    private static let repo = "apple/coreml-stable-diffusion-2-1-base-palettized"
    private static let remotePrefix = "split_einsum_v2/compiled"

    static var modelDirectory: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return docs.appendingPathComponent("DuoLM/ImageModels/sd21", isDirectory: true)
    }

    private init() {
        checkInstalled()
    }

    func checkInstalled() {
        let fm = FileManager.default
        let dir = Self.modelDirectory
        let required = ["TextEncoder.mlmodelc", "Unet.mlmodelc", "VAEDecoder.mlmodelc", "VAEEncoder.mlmodelc", "merges.txt", "vocab.json"]
        isInstalled = required.allSatisfy { fm.fileExists(atPath: dir.appendingPathComponent($0).path) }
    }

    func downloadModel() {
        guard !isDownloading else { return }
        lastError = nil
        isDownloading = true
        downloadProgress = 0
        downloadStatus = L("جاري جلب قائمة ملفات المحرك…", "Fetching model file list…")

        downloadTask = Task { [weak self] in
            guard let self else { return }
            do {
                let files = try await Self.listRemoteFiles(repo: Self.repo, prefix: Self.remotePrefix)
                let totalBytes = max(1, files.reduce(0) { $0 + $1.size })
                let fm = FileManager.default
                let baseDir = Self.modelDirectory
                try fm.createDirectory(at: baseDir, withIntermediateDirectories: true)

                var receivedTotal: Int64 = 0
                for file in files {
                    try Task.checkCancellation()
                    let rel = file.path.replacingOccurrences(of: Self.remotePrefix + "/", with: "")
                    let dest = baseDir.appendingPathComponent(rel)
                    try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)

                    if let existingSize = (try? dest.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init),
                       file.size > 0, existingSize == file.size {
                        receivedTotal += existingSize
                        await MainActor.run {
                            self.downloadProgress = min(1.0, Double(receivedTotal) / Double(totalBytes))
                        }
                        continue
                    }

                    await MainActor.run {
                        self.downloadStatus = L("تحميل \(dest.lastPathComponent)…", "Downloading \(dest.lastPathComponent)…")
                    }

                    let rawURLString = "https://huggingface.co/\(Self.repo)/resolve/main/\(file.path)"
                    guard let encoded = rawURLString.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
                          let url = URL(string: encoded) else { continue }

                    let (tmpURL, resp) = try await URLSession.shared.download(from: url)
                    guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                        throw SimpleError("HTTP \((resp as? HTTPURLResponse)?.statusCode ?? 0) on \(dest.lastPathComponent)")
                    }
                    if fm.fileExists(atPath: dest.path) { try? fm.removeItem(at: dest) }
                    try fm.moveItem(at: tmpURL, to: dest)
                    receivedTotal += max(file.size, (try? dest.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0)
                    await MainActor.run {
                        self.downloadProgress = min(1.0, Double(receivedTotal) / Double(totalBytes))
                    }
                }

                await MainActor.run {
                    self.isDownloading = false
                    self.downloadProgress = 1.0
                    self.downloadStatus = L("المحرك المدمج جاهز (100% بدون نت) ✓", "Built-in engine ready (100% offline) ✓")
                    self.checkInstalled()
                }
            } catch is CancellationError {
                await MainActor.run {
                    self.isDownloading = false
                    self.downloadStatus = L("تم إلغاء التنزيل.", "Download cancelled.")
                }
            } catch {
                await MainActor.run {
                    self.isDownloading = false
                    self.lastError = error.localizedDescription
                    self.downloadStatus = ""
                }
            }
        }
    }

    func cancelDownload() {
        downloadTask?.cancel()
        downloadTask = nil
    }

    func deleteModel() {
        unload()
        try? FileManager.default.removeItem(at: Self.modelDirectory)
        checkInstalled()
        downloadProgress = 0
        downloadStatus = ""
    }

    func unload() {
        pipeline?.unloadResources()
        pipeline = nil
    }

    func generate(
        prompt: String,
        startingImage: UIImage? = nil,
        strength: Float = 0.65,
        steps: Int = 20
    ) async throws -> UIImage {
        checkInstalled()
        guard isInstalled else {
            throw SimpleError(L(
                "محرك الصور المدمج غير منزّل بعد. نزّله مرة واحدة من استوديو الصور والفيديو (~1.14 GB).",
                "Built-in image engine is not downloaded yet. Download it once from Image & Video Studio (~1.14 GB)."
            ))
        }
        isGenerating = true
        generationStep = 0
        generationTotalSteps = steps
        lastError = nil
        defer { isGenerating = false }

        let modelDir = Self.modelDirectory
        let existingPipeline = pipeline
        let resizedStart: CGImage? = startingImage.flatMap { Self.squareCGImage(from: $0, size: 512) }

        let (updatedPipeline, outCG) = try await Task.detached(priority: .userInitiated) { [weak self] in
            let pipe: StableDiffusionPipeline
            if let existingPipeline {
                pipe = existingPipeline
            } else {
                let mlConfig = MLModelConfiguration()
                mlConfig.computeUnits = .cpuAndNeuralEngine
                pipe = try StableDiffusionPipeline(
                    resourcesAt: modelDir,
                    controlNet: [],
                    configuration: mlConfig,
                    disableSafety: true,
                    reduceMemory: true
                )
                try pipe.loadResources()
            }

            var cfg = StableDiffusionPipeline.Configuration(prompt: prompt)
            cfg.negativePrompt = "blurry, low quality, deformed, distorted, watermark"
            cfg.stepCount = steps
            cfg.guidanceScale = 7.5
            cfg.seed = UInt32.random(in: 1..<UInt32.max)
            cfg.schedulerType = .dpmSolverMultistepScheduler
            cfg.disableSafety = true
            if let resizedStart {
                cfg.startingImage = resizedStart
                cfg.strength = max(0.15, min(0.95, strength))
            }

            let generated = try pipe.generateImages(configuration: cfg) { progress in
                let step = progress.step + 1
                Task { @MainActor [weak self] in
                    self?.generationStep = step
                }
                return true
            }
            guard let first = generated.compactMap({ $0 }).first else {
                throw SimpleError("No image generated.")
            }
            return (pipe, first)
        }.value

        pipeline = updatedPipeline
        return UIImage(cgImage: outCG)
    }

    private struct RemoteFile {
        let path: String
        let size: Int64
    }

    nonisolated private static func listRemoteFiles(repo: String, prefix: String) async throws -> [RemoteFile] {
        var result: [RemoteFile] = []
        var queue: [String] = [prefix]
        while !queue.isEmpty {
            let current = queue.removeFirst()
            guard let encoded = current.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
                  let url = URL(string: "https://huggingface.co/api/models/\(repo)/tree/main/\(encoded)") else { continue }
            let (data, _) = try await URLSession.shared.data(from: url)
            guard let entries = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { continue }
            for entry in entries {
                guard let type = entry["type"] as? String, let path = entry["path"] as? String else { continue }
                if type == "directory" {
                    queue.append(path)
                } else if type == "file" {
                    let size = (entry["size"] as? NSNumber)?.int64Value ?? 0
                    result.append(RemoteFile(path: path, size: size))
                }
            }
        }
        return result
    }

    nonisolated private static func squareCGImage(from image: UIImage, size: Int) -> CGImage? {
        let target = CGSize(width: size, height: size)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let rendered = UIGraphicsImageRenderer(size: target, format: format).image { _ in
            let aspect = image.size.width / max(1, image.size.height)
            var drawRect = CGRect(origin: .zero, size: target)
            if aspect > 1 {
                let w = target.height * aspect
                drawRect.origin.x = -(w - target.width) / 2
                drawRect.size.width = w
            } else {
                let h = target.width / aspect
                drawRect.origin.y = -(h - target.height) / 2
                drawRect.size.height = h
            }
            image.draw(in: drawRect)
        }
        return rendered.cgImage
    }
}
