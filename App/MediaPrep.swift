import SwiftUI
import UIKit
import AVFoundation
import ImageIO
import UniformTypeIdentifiers
import CoreTransferable

/// Подготовка медиа к отправке, как в Telegram: фото ужимаются до 2560 точек по длинной стороне,
/// видео пережимаются в 720p, всё — не на главном потоке. Плюс декодирование картинок под размер экрана.
enum MediaPrep {
    /// Фото: JPEG до 2560 px и превью до 1280 px (его же показываем в ленте до и после отправки).
    static func photo(_ data: Data) async -> (jpeg: Data, preview: UIImage)? {
        await Task.detached(priority: .userInitiated) { () -> (Data, UIImage)? in
            guard let big = downsample(data, maxPixel: 2560),
                  let jpeg = big.jpegData(compressionQuality: 0.82) else { return nil }
            let small = downsample(data, maxPixel: 1280) ?? big
            return (jpeg, small)
        }.value
    }

    /// Уменьшить картинку при чтении (ImageIO не раскрывает полный кадр в памяти), с учётом поворота.
    nonisolated static func downsample(_ data: Data, maxPixel: CGFloat) -> UIImage? {
        let opts = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let src = CGImageSourceCreateWithData(data as CFData, opts) else { return nil }
        let thumb: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, thumb as CFDictionary) else { return nil }
        return UIImage(cgImage: cg)
    }

    /// Видео: пережать в 720p mp4. progress 0…1. nil — не вышло (тогда уйдёт как есть).
    static func video(_ url: URL, progress: @escaping @MainActor (Double) -> Void) async -> URL? {
        let asset = AVURLAsset(url: url)
        guard let export = AVAssetExportSession(asset: asset, presetName: AVAssetExportPreset1280x720) else { return nil }
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("send-\(String(UUID().uuidString.prefix(8))).mp4")
        export.outputURL = out
        export.outputFileType = .mp4
        export.shouldOptimizeForNetworkUse = true
        let watcher = Task { @MainActor in
            while !Task.isCancelled {
                progress(Double(export.progress))
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
        }
        await withTaskCancellationHandler {
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                export.exportAsynchronously { c.resume() }
            }
        } onCancel: {
            export.cancelExport()
        }
        watcher.cancel()
        guard export.status == .completed else {
            try? FileManager.default.removeItem(at: out)
            return nil
        }
        // сжатое оказалось больше исходника (уже маленькое видео) — шлём исходник
        let a = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
        let b = (try? FileManager.default.attributesOfItem(atPath: out.path)[.size] as? Int) ?? 0
        if a > 0, b >= a { try? FileManager.default.removeItem(at: out); return nil }
        return out
    }

    /// Кадр видео для заглушки.
    static func frame(_ url: URL, maxPixel: CGFloat = 1280) async -> UIImage? {
        let gen = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: maxPixel, height: maxPixel)
        guard let cg = try? await gen.image(at: CMTime(seconds: 0.05, preferredTimescale: 600)).image else { return nil }
        return UIImage(cgImage: cg)
    }
}

/// Видео из галереи файлом (а не целиком в память).
struct PickedMovie: Transferable {
    let url: URL
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(contentType: .movie) { m in SentTransferredFile(m.url) } importing: { received in
            let ext = received.file.pathExtension.isEmpty ? "mov" : received.file.pathExtension
            let copy = FileManager.default.temporaryDirectory.appendingPathComponent("pick-\(String(UUID().uuidString.prefix(8))).\(ext)")
            try FileManager.default.copyItem(at: received.file, to: copy)
            return PickedMovie(url: copy)
        }
    }
}

/// Прогресс отправки файла (URLSession сообщает, сколько байт ушло).
final class UploadProgress: NSObject, URLSessionTaskDelegate {
    let onProgress: @Sendable (Double) -> Void
    init(_ onProgress: @escaping @Sendable (Double) -> Void) { self.onProgress = onProgress }

    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64, totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        guard totalBytesExpectedToSend > 0 else { return }
        onProgress(min(1, Double(totalBytesSent) / Double(totalBytesExpectedToSend)))
    }
}

extension API {
    /// Загрузить файл с диска с прогрессом (тело запроса тоже собирается в файл — большое видео не держим в памяти).
    static func upload(file: URL, name: String, mime: String, progress: @escaping @Sendable (Double) -> Void) async throws -> Attachment {
        let boundary = "sguardo-\(UUID().uuidString)"
        let body = FileManager.default.temporaryDirectory.appendingPathComponent("up-\(String(UUID().uuidString.prefix(8))).bin")
        defer { try? FileManager.default.removeItem(at: body) }
        FileManager.default.createFile(atPath: body.path, contents: nil)
        let out = try FileHandle(forWritingTo: body)
        func add(_ s: String) { out.write(s.data(using: .utf8)!) }
        add("--\(boundary)\r\nContent-Disposition: form-data; name=\"name\"\r\n\r\n\(name)\r\n")
        add("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"\(name)\"\r\nContent-Type: \(mime)\r\n\r\n")
        let input = try FileHandle(forReadingFrom: file)
        while let chunk = try input.read(upToCount: 1 << 20), !chunk.isEmpty { out.write(chunk) }
        try input.close()
        add("\r\n--\(boundary)--\r\n")
        try out.close()

        var req = URLRequest(url: url("/api/files/upload/"))
        req.httpMethod = "POST"
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        req.timeoutInterval = 300
        let (d, resp) = try await session.upload(for: req, fromFile: body, delegate: UploadProgress(progress))
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if status >= 400 { throw APIError(status: status, message: errorText(d, status: status)) }
        progress(1)
        return try decode(UploadResponse.self, d).attachment
    }
}
