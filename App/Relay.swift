import AVFoundation
import Foundation
import Network
import UniformTypeIdentifiers

/// Прокси: связь с sguardo.ru идёт через сервер в Москве, когда прямая рвётся. Включается кнопкой в «Ещё», на входе или из ошибки.
/// Прокси видит только зашифрованный поток (CONNECT) и соединяет лишь с sguardo.ru:443; куки, вход и сертификат остаются прежними.
enum Relay {
    static let key = "relayOn"
    static let host = "api.ksuhelp.com"
    static let port: UInt16 = 8443

    static var on: Bool { UserDefaults.standard.bool(forKey: key) }

    static func apply(to c: URLSessionConfiguration) {
        guard on, let p = NWEndpoint.Port(rawValue: port) else { return }
        var proxy = ProxyConfiguration(httpCONNECTProxy: .hostPort(host: NWEndpoint.Host(host), port: p), tlsOptions: nil)
        proxy.matchDomains = ["sguardo.ru"]
        c.proxyConfigurations = [proxy]
    }

    static func isCancel(_ e: Error) -> Bool { (e as? URLError)?.code == .cancelled || e is CancellationError }

    /// Ошибки связи, при которых прокси может помочь.
    static let hints: Set<String> = ["Сервер долго не отвечает", "Сеть недоступна", "Связь прервалась"]
}

/// Сессии приложения. Прокси задаётся при создании сессии, поэтому после переключения их пересоздаём.
final class SessionBox: @unchecked Sendable {
    private let lock = NSLock()
    private let make: () -> URLSession
    private var value: URLSession

    init(_ make: @escaping () -> URLSession) { self.make = make; value = make() }

    var session: URLSession { lock.lock(); defer { lock.unlock() }; return value }

    /// Старую сессию не закрываем (задача, созданная в закрытой, уронила бы приложение), только снимаем зависшие запросы.
    func renew() {
        let fresh = make()
        lock.lock(); let old = value; value = fresh; lock.unlock()
        old.getAllTasks { $0.forEach { $0.cancel() } }
    }
}

extension API {
    /// Видео и звук. Системный плеер ходит в сеть сам, мимо наших сессий, поэтому при включённом прокси данные ему подаёт RelayMedia.
    static func asset(_ url: URL) -> AVURLAsset {
        guard Relay.on, isOwn(url), let asset = RelayMedia.asset(url) else { return AVURLAsset(url: url, options: assetOptions(for: url)) }
        return asset
    }
}

/// Отдаёт плееру файл кусками через сессию приложения (с прокси и кукой).
final class RelayMedia: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
    private static let scheme = "sguardo-relay"
    private static let queue = DispatchQueue(label: "relay.media")
    private static let piece: Int64 = 512 * 1024
    nonisolated(unsafe) private static var ownerKey: UInt8 = 0

    private let url: URL
    private var tasks: [ObjectIdentifier: Task<Void, Never>] = [:] // только на queue

    private init(_ url: URL) { self.url = url }

    static func asset(_ url: URL) -> AVURLAsset? {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        parts.scheme = scheme
        guard let fake = parts.url else { return nil }
        let owner = RelayMedia(url)
        let asset = AVURLAsset(url: fake)
        asset.resourceLoader.setDelegate(owner, queue: queue)
        // загрузчик держит делегата слабо: привязываем его к самому файлу
        objc_setAssociatedObject(asset, &ownerKey, owner, .OBJC_ASSOCIATION_RETAIN)
        return asset
    }

    func resourceLoader(_ loader: AVAssetResourceLoader, shouldWaitForLoadingOfRequestedResource request: AVAssetResourceLoadingRequest) -> Bool {
        let id = ObjectIdentifier(request)
        tasks[id] = Task { [url] in
            do {
                try await Self.feed(url, request)
                if !request.isCancelled { request.finishLoading() }
            } catch {
                if !request.isCancelled, !request.isFinished { request.finishLoading(with: error) }
            }
            Self.queue.async { [weak self] in self?.tasks[id] = nil }
        }
        return true
    }

    func resourceLoader(_ loader: AVAssetResourceLoader, didCancel request: AVAssetResourceLoadingRequest) {
        tasks.removeValue(forKey: ObjectIdentifier(request))?.cancel()
    }

    /// Тип для плеера. Незнакомый системе (dyn.…) не называем: пусть определит по содержимому.
    private static func type(_ mime: String?) -> String? {
        guard let mime, let id = UTType(mimeType: mime)?.identifier, !id.hasPrefix("dyn.") else { return nil }
        return id
    }

    private static func feed(_ url: URL, _ request: AVAssetResourceLoadingRequest) async throws {
        var at: Int64 = request.dataRequest?.requestedOffset ?? 0
        var end: Int64 = .max // не включая
        if let d = request.dataRequest, !d.requestsAllDataToEndOfResource { end = d.requestedOffset + Int64(d.requestedLength) }
        if request.dataRequest == nil { end = 2 }
        while at < end {
            try Task.checkCancellation()
            if request.isCancelled { return }
            var req = URLRequest(url: url)
            req.setValue("bytes=\(at)-\(min(end, at + piece) - 1)", forHTTPHeaderField: "Range")
            let (data, resp) = try await API.session.data(for: req)
            guard let http = resp as? HTTPURLResponse, http.statusCode == 200 || http.statusCode == 206 else { throw URLError(.badServerResponse) }
            let part = http.statusCode == 206
            let total: Int64 = part ? Int64(http.value(forHTTPHeaderField: "Content-Range")?.split(separator: "/").last ?? "") ?? 0 : Int64(data.count)
            guard total > 0, !data.isEmpty else { throw URLError(.zeroByteResource) }
            if let info = request.contentInformationRequest, info.contentLength == 0 {
                info.contentType = type(http.mimeType)
                info.contentLength = total
                info.isByteRangeAccessSupported = true
            }
            end = min(end, total)
            if part {
                request.dataRequest?.respond(with: data)
                at += Int64(data.count)
            } else {
                // сервер прислал файл целиком: берём из него нужный отрезок
                if at < end { request.dataRequest?.respond(with: data.subdata(in: Int(at)..<Int(end))) }
                return
            }
        }
    }
}
