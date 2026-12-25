import SwiftUI
import UIKit
import AVFoundation
import CoreImage
import ImageIO
import UniformTypeIdentifiers
import CoreTransferable

/// Подготовка медиа к отправке, как в Telegram: фото ужимаются до 2560 точек по длинной стороне,
/// видео пережимаются в 720p, всё — не на главном потоке. Плюс декодирование картинок под размер экрана.
enum MediaPrep {
    /// Фото: JPEG до 2560 px (высокое качество — до 4096) и превью до 1280 px (его же показываем в ленте до и после отправки).
    static func photo(_ data: Data, hq: Bool = false) async -> (jpeg: Data, preview: UIImage)? {
        await Task.detached(priority: .userInitiated) { () -> (Data, UIImage)? in
            guard let big = downsample(data, maxPixel: hq ? 4096 : 2560),
                  let jpeg = big.jpegData(compressionQuality: hq ? 0.92 : 0.82) else { return nil }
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

    /// Предел сервера для загрузки потоком (150 МБ) с запасом: видео ужимаем, чтобы влезло.
    static let maxUpload = 150 * 1024 * 1024
    /// Сколько бит может занять пережатое видео (140 МБ — запас до предела).
    static let budgetBits = 140.0 * 1024 * 1024 * 8

    /// Уже пережатые видео: исходник → готовый mp4. «Повторить» не жмёт заново и не теряет файл.
    private static let lock = NSLock()
    nonisolated(unsafe) private static var prepared: [URL: URL] = [:]

    /// Пережатый файл больше не нужен (отправлено или удалено из ленты).
    static func discard(_ source: URL) {
        lock.lock(); let out = prepared.removeValue(forKey: source); lock.unlock()
        if let out { try? FileManager.default.removeItem(at: out) }
    }

    static func size(_ url: URL) -> Int { (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0 }

    /// Видео как в Telegram: 720p и ~2,5 Мбит/с; длинное — битрейт и размер кадра меньше, чтобы файл влез в 150 МБ
    /// (1 минута ≈ 19 МБ вместо 40–60 у системного 720p — грузится в 2–3 раза быстрее). progress 0…1.
    /// nil — не вышло (тогда уйдёт как есть). Исходник не трогаем: он нужен для «Повторить».
    static func video(_ url: URL, edit: VideoEdit? = nil, progress: @escaping @MainActor (Double) -> Void) async -> URL? {
        lock.lock(); let cached = prepared[url]; lock.unlock()
        if let cached, FileManager.default.fileExists(atPath: cached.path) { await progress(1); return cached }
        let asset = AVURLAsset(url: url)
        let full = ((try? await asset.load(.duration))?.seconds).flatMap { $0.isFinite ? $0 : nil } ?? 0
        let edit = (edit?.isEmpty ?? true) ? nil : edit
        // с правками системный пресет не подходит (не умеет обрезку и рисунок) — только свой кодировщик
        let seconds = edit.map { max(0.5, min($0.end ?? full, full) - $0.start) } ?? full
        // свернули приложение посреди сжатия — iOS прерывает кодирование; ждём возвращения и жмём заново (до 3 раз)
        for _ in 0..<3 {
            if Task.isCancelled { return nil }
            let out = FileManager.default.temporaryDirectory.appendingPathComponent("send-\(String(UUID().uuidString.prefix(8))).mp4")
            var done = false
            do {
                try await Transcoder(asset: asset, seconds: seconds, edit: edit).run(to: out, progress: progress)
                done = true
            } catch {
                try? FileManager.default.removeItem(at: out)
                if Task.isCancelled { return nil }
                // свой кодировщик не справился (редкий формат) — системный пресет по лесенке размеров (без правок)
                if await isActive(), await exportLadder(asset, seconds: full, to: out, progress: progress) { done = true }
            }
            if done {
                let a = size(url), b = size(out)
                // сжатое оказалось больше исходника (уже маленькое видео без правок) — шлём исходник
                if edit == nil, a > 0, b >= a, a <= maxUpload { try? FileManager.default.removeItem(at: out); return nil }
                lock.lock(); prepared[url] = out; lock.unlock()
                return out
            }
            if await isActive() { return nil }
            await waitActive()
        }
        return nil
    }

    @MainActor private static func isActive() -> Bool { UIApplication.shared.applicationState == .active }

    private static func waitActive() async {
        if await isActive() { return }
        for await _ in NotificationCenter.default.notifications(named: UIApplication.didBecomeActiveNotification) { return }
    }

    /// Запасной путь: системный пресет, по лесенке 720p → 540p → 480p → средний, пока файл не влезет в предел.
    private static func exportLadder(_ asset: AVURLAsset, seconds: Double, to out: URL, progress: @escaping @MainActor (Double) -> Void) async -> Bool {
        var presets = [AVAssetExportPreset1280x720, AVAssetExportPreset960x540, AVAssetExportPreset640x480, AVAssetExportPresetMediumQuality]
        // ~6 Мбит/с у 720p: длинное видео сразу начинаем с пресета поменьше
        if seconds > 180 { presets.removeFirst() }
        if seconds > 360 { presets.removeFirst() }
        for preset in presets {
            try? FileManager.default.removeItem(at: out)
            guard let export = AVAssetExportSession(asset: asset, presetName: preset) else { continue }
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
            guard export.status == .completed else { try? FileManager.default.removeItem(at: out); return false }
            if size(out) <= maxUpload { return true }
        }
        try? FileManager.default.removeItem(at: out)
        return false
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

/// Пережатие видео в H.264 с заданным битрейтом (AVAssetReader → AVAssetWriter), как делает Telegram.
/// Поворот и уменьшение кадра — видеокомпозицией; HDR с iPhone приводится к обычному Rec.709, цвета у получателя не выцветают.
struct Transcoder {
    let asset: AVURLAsset
    let seconds: Double
    var edit: VideoEdit? = nil

    struct Failed: Error {}
    /// Общие флаги для обработчиков на очереди кодирования.
    private final class Box: @unchecked Sendable { var finished = false; var lastReport = -1.0 }

    func run(to out: URL, progress: @escaping @MainActor (Double) -> Void) async throws {
        guard let video = try await asset.loadTracks(withMediaType: .video).first else { throw Failed() }
        let audio = try await asset.loadTracks(withMediaType: .audio).first
        let natural = try await video.load(.naturalSize)
        let transform = try await video.load(.preferredTransform)
        let fps = try await video.load(.nominalFrameRate)
        let duration = try await asset.load(.duration)

        // кадр после поворота
        let rect = CGRect(origin: .zero, size: natural).applying(transform)
        let shown = CGSize(width: abs(rect.width), height: abs(rect.height))
        guard shown.width >= 2, shown.height >= 2, duration.seconds > 0 else { throw Failed() }

        // отрезок по времени (обрезка в предпросмотре)
        let startSec = max(0, min(edit?.start ?? 0, duration.seconds - 0.1))
        let endSec = min(edit?.end ?? duration.seconds, duration.seconds)
        let range = CMTimeRange(start: CMTime(seconds: startSec, preferredTimescale: 600),
                                end: CMTime(seconds: max(endSec, startSec + 0.1), preferredTimescale: 600))
        let clip = max(range.duration.seconds, 0.1)

        // формат кадра: обрезка по центру до выбранных пропорций
        var crop = CGRect(origin: .zero, size: shown)
        if let a = edit?.aspect, a > 0 {
            if shown.width / shown.height > a {
                let cw = shown.height * a
                crop = CGRect(x: (shown.width - cw) / 2, y: 0, width: cw, height: shown.height)
            } else {
                let ch = shown.width / a
                crop = CGRect(x: 0, y: (shown.height - ch) / 2, width: shown.width, height: ch)
            }
        }

        // битрейт под длину: 2,5 Мбит/с, а длинному видео — сколько влезает в 140 МБ; при малом битрейте и кадр меньше.
        // Разрешение выбрано вручную (1080…240) — кадр по нему, битрейт по таблице, но не больше, чем влезает.
        let audioBits = audio == nil ? 0.0 : 128_000.0
        let fits = MediaPrep.budgetBits / max(min(seconds, clip), 1) - audioBits
        var vbr: Double
        var scale: CGFloat
        if let s = edit?.shortSide {
            let short = min(crop.width, crop.height)
            scale = min(1, s / short)
            let table: [CGFloat: Double] = [1080: 4_500_000, 720: 2_500_000, 480: 1_200_000, 360: 800_000, 240: 450_000]
            vbr = min(table[s] ?? 2_500_000, fits)
        } else {
            vbr = min(2_500_000, fits)
            var side: CGFloat = 1280
            if vbr < 1_100_000 { side = 854 }
            if vbr < 550_000 { side = 640 }
            scale = min(1, side / max(crop.width, crop.height))
        }
        vbr = max(vbr, 250_000)
        let w = max(2, Int((crop.width * scale / 2).rounded()) * 2)
        let h = max(2, Int((crop.height * scale / 2).rounded()) * 2)
        let rate = fps > 1 ? min(Double(fps), 60) : 30
        let outSize = CGSize(width: w, height: h)

        let comp: AVMutableVideoComposition
        if edit?.aspect != nil || edit?.drawing != nil {
            // обрезка кадра и рисунок — через Core Image: кадр уже повёрнут, режем, масштабируем, кладём рисунок сверху
            let k = CGFloat(w) / crop.width
            // в Core Image начало координат внизу: y обрезки считаем от низа кадра
            let ciCrop = CGRect(x: crop.minX, y: shown.height - crop.maxY, width: crop.width, height: crop.height)
            let overlay: CIImage? = edit?.drawing.flatMap { CIImage(image: $0) }.flatMap { ci -> CIImage? in
                guard ci.extent.width > 0, ci.extent.height > 0 else { return nil }
                return ci.transformed(by: CGAffineTransform(translationX: -ci.extent.minX, y: -ci.extent.minY))
                    .transformed(by: CGAffineTransform(scaleX: outSize.width / ci.extent.width, y: outSize.height / ci.extent.height))
            }
            let base = try await AVMutableVideoComposition.videoComposition(with: asset, applyingCIFiltersWithHandler: { request in
                var img = request.sourceImage.cropped(to: ciCrop)
                    .transformed(by: CGAffineTransform(translationX: -ciCrop.minX, y: -ciCrop.minY))
                    .transformed(by: CGAffineTransform(scaleX: k, y: k))
                if let overlay { img = overlay.composited(over: img) }
                request.finish(with: img.cropped(to: CGRect(origin: .zero, size: outSize)), context: nil)
            })
            guard let m = base.mutableCopy() as? AVMutableVideoComposition else { throw Failed() }
            comp = m
        } else {
            comp = AVMutableVideoComposition()
            let instruction = AVMutableVideoCompositionInstruction()
            instruction.timeRange = CMTimeRange(start: .zero, duration: duration)
            let layer = AVMutableVideoCompositionLayerInstruction(assetTrack: video)
            // поворот, сдвиг в начало координат, масштаб под размер вывода
            let fit = transform
                .concatenating(CGAffineTransform(translationX: -rect.minX, y: -rect.minY))
                .concatenating(CGAffineTransform(scaleX: CGFloat(w) / shown.width, y: CGFloat(h) / shown.height))
            layer.setTransform(fit, at: .zero)
            instruction.layerInstructions = [layer]
            comp.instructions = [instruction]
        }
        comp.renderSize = outSize
        comp.frameDuration = CMTime(value: 1, timescale: CMTimeScale(rate.rounded()))
        comp.colorPrimaries = AVVideoColorPrimaries_ITU_R_709_2
        comp.colorTransferFunction = AVVideoTransferFunction_ITU_R_709_2
        comp.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2

        let writer = try AVAssetWriter(outputURL: out, fileType: .mp4)
        writer.shouldOptimizeForNetworkUse = true
        let color: [String: Any] = [
            AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
            AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
            AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
        ]
        let vIn = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: w,
            AVVideoHeightKey: h,
            AVVideoColorPropertiesKey: color,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: Int(vbr),
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                AVVideoMaxKeyFrameIntervalKey: Int(rate.rounded()) * 2,
            ] as [String: Any],
        ])
        vIn.expectsMediaDataInRealTime = false
        guard writer.canAdd(vIn) else { throw Failed() }
        writer.add(vIn)

        var aIn: AVAssetWriterInput?
        if let audio {
            var channels = 2
            var sampleRate = 44_100.0
            if let desc = try? await audio.load(.formatDescriptions).first,
               let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(desc)?.pointee {
                channels = Int(min(2, max(1, asbd.mChannelsPerFrame)))
                if asbd.mSampleRate == 48_000 { sampleRate = 48_000 }
            }
            let i = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVNumberOfChannelsKey: channels,
                AVSampleRateKey: sampleRate,
                AVEncoderBitRateKey: channels == 1 ? 96_000 : 128_000,
            ])
            i.expectsMediaDataInRealTime = false
            if writer.canAdd(i) { writer.add(i); aIn = i }
        }

        let reader = try AVAssetReader(asset: asset)
        reader.timeRange = range
        let vOut = AVAssetReaderVideoCompositionOutput(videoTracks: [video], videoSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
        ])
        vOut.videoComposition = comp
        vOut.alwaysCopiesSampleData = false
        guard reader.canAdd(vOut) else { throw Failed() }
        reader.add(vOut)
        var aOut: AVAssetReaderTrackOutput?
        if let audio, aIn != nil {
            let o = AVAssetReaderTrackOutput(track: audio, outputSettings: [AVFormatIDKey: kAudioFormatLinearPCM])
            o.alwaysCopiesSampleData = false
            if reader.canAdd(o) { reader.add(o); aOut = o }
        }

        guard writer.startWriting() else { throw writer.error ?? Failed() }
        guard reader.startReading() else { writer.cancelWriting(); throw reader.error ?? Failed() }
        writer.startSession(atSourceTime: range.start)

        let total = clip
        let t0 = range.start.seconds
        let queue = DispatchQueue(label: "sguardo.transcode")
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                let group = DispatchGroup()
                func pump(_ input: AVAssetWriterInput, _ output: AVAssetReaderOutput, reports: Bool) {
                    let box = Box()
                    group.enter()
                    input.requestMediaDataWhenReady(on: queue) {
                        while input.isReadyForMoreMediaData && !box.finished {
                            guard reader.status == .reading, let buf = output.copyNextSampleBuffer(), input.append(buf) else {
                                box.finished = true
                                input.markAsFinished()
                                group.leave()
                                return
                            }
                            if reports {
                                let f = min(0.99, max(0, CMSampleBufferGetPresentationTimeStamp(buf).seconds - t0) / total)
                                if f - box.lastReport >= 0.01 { box.lastReport = f; Task { @MainActor in progress(f) } }
                            }
                        }
                    }
                }
                pump(vIn, vOut, reports: true)
                if let aIn, let aOut { pump(aIn, aOut, reports: false) }
                group.notify(queue: queue) {
                    if reader.status != .completed || writer.status == .failed {
                        let error = reader.error ?? writer.error ?? Failed()
                        reader.cancelReading()
                        writer.cancelWriting()
                        cont.resume(throwing: error)
                        return
                    }
                    writer.finishWriting {
                        if writer.status == .completed { cont.resume() } else { cont.resume(throwing: writer.error ?? Failed()) }
                    }
                }
            }
        } onCancel: {
            reader.cancelReading()
        }
        await progress(1)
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
    /// Загрузить файл с диска с прогрессом. С 01.12.2026 файл уходит сам телом запроса (без формы) через фоновую
    /// сессию iOS: свернули приложение — загрузка продолжается, сервер пишет файл на диск потоком (до 150 МБ).
    static func upload(file: URL, name: String, mime: String, progress: @escaping @Sendable (Double) -> Void) async throws -> Attachment {
        let size = MediaPrep.size(file)
        guard size > 0 else { throw APIError(status: 0, message: "Файл не найден на телефоне, выбери его заново") }
        if size > MediaPrep.maxUpload { throw APIError(status: 413, message: "Файл больше 150 МБ: так много мессенджеры не принимают") }
        var req = URLRequest(url: url("/api/files/upload/"))
        req.httpMethod = "POST"
        req.setValue(mime, forHTTPHeaderField: "Content-Type")
        // в заголовке только ASCII: имя кодируем как encodeURIComponent (сервер раскодирует)
        let safe = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_.~")
        req.setValue(name.addingPercentEncoding(withAllowedCharacters: safe) ?? "file", forHTTPHeaderField: "X-File-Name")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        // фоновая сессия не берёт куки сама — кладём сессию в заголовок явно (только для своего сервера)
        for (k, v) in HTTPCookie.requestHeaderFields(with: cookies) { req.setValue(v, forHTTPHeaderField: k) }
        let d: Data, status: Int
        if Relay.on {
            // системная фоновая загрузка прокси не гарантирует — отправляем из приложения
            req.timeoutInterval = 120
            let (data, resp) = try await session.upload(for: req, fromFile: file, delegate: UploadProgress { progress(min(0.99, $0)) })
            (d, status) = (data, (resp as? HTTPURLResponse)?.statusCode ?? 0)
        } else {
            (d, status) = try await BackgroundUploads.shared.upload(req, file: file, progress: progress)
        }
        if status >= 400 { throw APIError(status: status, message: errorText(d, status: status)) }
        progress(1)
        return try decode(UploadResponse.self, d).attachment
    }
}

/// Немного времени у iOS после сворачивания (обычно ~30 с), чтобы сообщение с файлом успело уйти.
/// Время кончилось — честно возвращаем его системе (иначе iOS закрыла бы приложение). Только с главного потока.
final class BackgroundTime {
    private var id: UIBackgroundTaskIdentifier = .invalid

    static func begin(_ name: String) -> BackgroundTime {
        let t = BackgroundTime()
        t.id = UIApplication.shared.beginBackgroundTask(withName: name) { [weak t] in t?.end() }
        return t
    }

    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}

/// Фоновая сессия загрузок: файл отдаётся системе, и она догружает его, даже когда приложение свернуто.
/// Вернулись в приложение — ответ сервера приходит сюда, и отправка сообщения продолжается.
final class BackgroundUploads: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    static let shared = BackgroundUploads()
    static let identifier = "dev.disify.batch.uploads"

    /// Система разбудила приложение после фоновой загрузки — этот обработчик зовём, когда события разобраны.
    var systemCompletion: (() -> Void)?

    private final class Job {
        var data = Data()
        let progress: @Sendable (Double) -> Void
        let done: (Result<(Data, Int), Error>) -> Void
        init(progress: @escaping @Sendable (Double) -> Void, done: @escaping (Result<(Data, Int), Error>) -> Void) {
            self.progress = progress
            self.done = done
        }
    }
    private final class TaskRef: @unchecked Sendable { var task: URLSessionTask? }

    private let lock = NSLock()
    private var jobs: [Int: Job] = [:]
    private var session: URLSession!

    private override init() {
        super.init()
        let c = URLSessionConfiguration.background(withIdentifier: Self.identifier)
        c.sessionSendsLaunchEvents = true
        c.isDiscretionary = false
        c.httpShouldSetCookies = false
        c.httpCookieAcceptPolicy = .never
        c.timeoutIntervalForResource = 6 * 60 * 60
        session = URLSession(configuration: c, delegate: self, delegateQueue: nil)
    }

    /// Разбудить сессию при запуске: если система закончила загрузку, пока приложения не было, — она расскажет.
    func wake() { _ = session }

    func upload(_ req: URLRequest, file: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> (Data, Int) {
        let ref = TaskRef()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<(Data, Int), Error>) in
                let task = session.uploadTask(with: req, fromFile: file)
                let job = Job(progress: progress) { cont.resume(with: $0) }
                lock.lock()
                jobs[task.taskIdentifier] = job
                ref.task = task
                lock.unlock()
                task.resume()
            }
        } onCancel: {
            lock.lock(); let t = ref.task; lock.unlock()
            t?.cancel()
        }
    }

    private func job(_ task: URLSessionTask) -> Job? {
        lock.lock(); defer { lock.unlock() }
        return jobs[task.taskIdentifier]
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64, totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        guard totalBytesExpectedToSend > 0, let j = job(task) else { return }
        // 99%: последний процент — ответ сервера (он ещё считает превью)
        j.progress(min(0.99, Double(totalBytesSent) / Double(totalBytesExpectedToSend)))
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock(); jobs[dataTask.taskIdentifier]?.data.append(data); lock.unlock()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock(); let j = jobs.removeValue(forKey: task.taskIdentifier); lock.unlock()
        guard let j else { return }
        if let error {
            let cancelled = (error as? URLError)?.code == .cancelled
            j.done(.failure(cancelled ? CancellationError() : APIError(status: 0, message: "Связь прервалась — нажми «Повторить»")))
        } else {
            j.done(.success((j.data, (task.response as? HTTPURLResponse)?.statusCode ?? 0)))
        }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        DispatchQueue.main.async {
            self.systemCompletion?()
            self.systemCompletion = nil
        }
    }
}
