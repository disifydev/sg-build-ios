// Проверка прокси на macOS без приложения: swiftc App/Relay.swift tools/relay-check/main.swift
import AVFoundation
import Foundation

enum API {
    nonisolated(unsafe) static let box = SessionBox { let c = URLSessionConfiguration.ephemeral; c.timeoutIntervalForRequest = 20; Relay.apply(to: c); return URLSession(configuration: c) }
    static var session: URLSession { box.session }
    static func isOwn(_ u: URL) -> Bool { u.host == "127.0.0.1" }
    static func assetOptions(for u: URL) -> [String: Any] { [:] }
}
final class Metrics: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    var proxied: Bool?
    func urlSession(_ s: URLSession, task: URLSessionTask, didFinishCollecting m: URLSessionTaskMetrics) { proxied = m.transactionMetrics.last?.isProxyConnection }
}
nonisolated(unsafe) var failed = false
func check(_ name: String, _ ok: Bool, _ info: String = "") { print(ok ? "ok  " : "FAIL", name, info); if !ok { failed = true } }
func hit(_ u: String) async -> (Int, Bool?) {
    let d = Metrics()
    do { let (_, r) = try await API.session.data(for: URLRequest(url: URL(string: u)!), delegate: d); return ((r as! HTTPURLResponse).statusCode, d.proxied) } catch { print("  ", error.localizedDescription); return (0, d.proxied) }
}

UserDefaults.standard.set(false, forKey: Relay.key)
var r = await hit("https://sguardo.ru/api/state/")
check("без прокси", r.0 == 401 && r.1 == false, "\(r)")
UserDefaults.standard.set(true, forKey: Relay.key); API.box.renew()
r = await hit("https://sguardo.ru/api/state/")
check("через прокси", r.0 == 401 && r.1 == true, "\(r)")
r = await hit("https://github.com/")
check("чужой сайт мимо прокси", r.0 == 200 && r.1 == false, "\(r)")
for (f, sec) in [("v.m4a", 7.0), ("v.mp4", 20.0), ("v.ogg", 7.0)] {
    let direct = try? await AVURLAsset(url: URL(string: "http://127.0.0.1:9555/\(f)")!).load(.duration).seconds
    let a = API.asset(URL(string: "http://127.0.0.1:9555/\(f)")!)
    let d = try? await a.load(.duration).seconds
    check("файл \(f)", a.url.scheme == "sguardo-relay" && (d.map { abs($0 - sec) < 0.6 } ?? (direct == nil)), "длина \(d ?? -1), напрямую \(direct ?? -1)")
}
let gen = AVAssetImageGenerator(asset: API.asset(URL(string: "http://127.0.0.1:9555/v.mp4")!))
check("кадр видео", (try? await gen.image(at: CMTime(seconds: 12, preferredTimescale: 600)).image.width) == 640)
let p = AVPlayer(playerItem: AVPlayerItem(asset: API.asset(URL(string: "http://127.0.0.1:9555/v.mp4")!)))
p.isMuted = true; p.play()
for _ in 0..<40 where p.currentTime().seconds < 1.5 { try await Task.sleep(nanoseconds: 250_000_000) }
check("видео играет", p.currentTime().seconds >= 1.5, "\(p.currentTime().seconds) с")
exit(failed ? 1 : 0)
