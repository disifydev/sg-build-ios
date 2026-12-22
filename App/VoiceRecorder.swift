import SwiftUI
import AVFoundation

/// Запись голосового как в Telegram: удержание — запись, влево — отмена, вверх — запись без рук,
/// в режиме без рук можно остановить и прослушать перед отправкой. Пишем AAC m4a моно,
/// сервер перекодирует в ogg/opus и отправляет настоящим голосовым (Telegram — voice, WhatsApp — ptt).
///
/// Плавность: файл и категория звука готовятся заранее (`prewarm` при открытии чата), включение микрофона
/// и старт записи идут не на главном потоке — кнопка реагирует сразу. Время и громкость не «наблюдаемые»:
/// их читают только полоски записи в `TimelineView`, поэтому весь экран чата не перерисовывается 10 раз в секунду.
@MainActor
@Observable
final class VoiceRecorder {
    enum Phase { case idle, recording, locked, preview }

    var phase: Phase = .idle
    @ObservationIgnored var elapsed: TimeInterval = 0
    @ObservationIgnored var levels: [CGFloat] = []
    /// громкость сейчас 0…1 (для пульсации кнопки)
    @ObservationIgnored private(set) var level: CGFloat = 0
    var playing = false
    var paused = false
    var playProgress: Double = 0
    private(set) var fileURL: URL?

    @ObservationIgnored private var recorder: AVAudioRecorder?
    @ObservationIgnored private var prepared: (AVAudioRecorder, URL)?
    @ObservationIgnored private var player: AVAudioPlayer?
    @ObservationIgnored private var timer: Timer?
    /// номер попытки: отпустили раньше, чем микрофон включился, — фоновый старт это увидит
    @ObservationIgnored private var attempt = 0

    static let maxDuration: TimeInterval = VoiceIO.maxDuration

    var isActive: Bool { phase != .idle }

    /// Время записи прямо сейчас (для таймера с сотыми).
    var liveElapsed: TimeInterval {
        if let r = recorder, phase == .recording || phase == .locked { return r.currentTime }
        return elapsed
    }

    /// Заранее (при открытии чата): категория звука и готовый файл записи. Микрофон не включаем — музыка у человека не прерывается.
    func prewarm() {
        guard AVAudioApplication.shared.recordPermission == .granted, prepared == nil, phase == .idle else { return }
        VoiceIO.queue.async {
            try? AVAudioSession.sharedInstance().setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetooth])
            let url = VoiceIO.newURL()
            guard let r = try? AVAudioRecorder(url: url, settings: VoiceIO.settings) else { return }
            r.isMeteringEnabled = true
            r.prepareToRecord()
            Task { @MainActor in
                if self.prepared == nil { self.prepared = (r, url) } else { r.deleteRecording() }
            }
        }
    }

    /// Чат закрыт: убрать заготовку и отпустить звук.
    func teardown() {
        if phase != .idle { cancel() }
        if let r = prepared?.0 { r.deleteRecording() }
        prepared = nil
        VoiceIO.queue.async { try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation) }
    }

    /// Нажали микрофон: интерфейс записи сразу, звук включается в фоне. false — нет доступа.
    func start() async -> Bool {
        switch AVAudioApplication.shared.recordPermission {
        case .denied: return false
        case .undetermined:
            let granted: Bool = await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
                AVAudioApplication.requestRecordPermission { ok in c.resume(returning: ok) }
            }
            if !granted { return false }
        default: break
        }
        attempt += 1
        let my = attempt
        elapsed = 0
        levels = []
        level = 0
        playProgress = 0
        paused = false
        phase = .recording
        startTimer()
        let ready = prepared
        prepared = nil
        let ok: Bool = await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
            VoiceIO.queue.async {
                do {
                    let s = AVAudioSession.sharedInstance()
                    if s.category != .playAndRecord {
                        try s.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetooth])
                    }
                    try s.setActive(true)
                    var pair = ready
                    if pair == nil {
                        let url = VoiceIO.newURL()
                        let r = try AVAudioRecorder(url: url, settings: VoiceIO.settings)
                        r.isMeteringEnabled = true
                        pair = (r, url)
                    }
                    guard let got = pair else { c.resume(returning: false); return }
                    let r = got.0, url = got.1
                    // первый record() после запуска иногда возвращает false — вторая попытка проходит
                    let started = r.record(forDuration: VoiceIO.maxDuration) || r.record(forDuration: VoiceIO.maxDuration)
                    Task { @MainActor in
                        if started && self.attempt == my && self.phase != .idle {
                            self.recorder = r
                            self.fileURL = url
                        } else {
                            r.stop()
                            r.deleteRecording()
                        }
                        c.resume(returning: started)
                    }
                } catch {
                    c.resume(returning: false)
                }
            }
        }
        if !ok && attempt == my {
            stopTimer()
            phase = .idle
        }
        return ok
    }

    func lock() {
        guard phase == .recording else { return }
        phase = .locked
        haptic(.medium)
    }

    /// Пауза записи без рук (как в Telegram): запись продолжается в тот же файл.
    func togglePause() {
        guard phase == .locked, let r = recorder else { return }
        if paused { r.record(); paused = false } else { r.pause(); paused = true }
        haptic()
    }

    /// Остановить запись и перейти к прослушиванию.
    func toPreview() {
        elapsed = recorder?.currentTime ?? elapsed
        paused = false
        recorder?.stop()
        recorder = nil
        stopTimer()
        phase = .preview
        VoiceIO.queue.async { try? AVAudioSession.sharedInstance().setCategory(.playback) }
    }

    /// Закончить запись и отдать файл (nil — слишком короткая или нет файла).
    func finish() -> URL? {
        elapsed = recorder?.currentTime ?? elapsed
        paused = false
        recorder?.stop()
        recorder = nil
        player?.stop()
        player = nil
        stopTimer()
        let url = fileURL
        fileURL = nil
        let long = elapsed >= 0.7
        attempt += 1
        phase = .idle
        playing = false
        afterUse()
        if !long, let url { try? FileManager.default.removeItem(at: url) }
        return long ? url : nil
    }

    func cancel() {
        paused = false
        recorder?.stop()
        recorder?.deleteRecording()
        recorder = nil
        player?.stop()
        player = nil
        stopTimer()
        if let fileURL { try? FileManager.default.removeItem(at: fileURL) }
        fileURL = nil
        attempt += 1
        phase = .idle
        playing = false
        elapsed = 0
        levels = []
        level = 0
        afterUse()
    }

    /// После записи: отпустить микрофон в фоне (музыка вернётся) и сразу приготовить следующий файл.
    private func afterUse() {
        VoiceIO.queue.async { try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation) }
        prewarm()
    }

    func togglePlay() {
        guard phase == .preview, let fileURL else { return }
        if playing {
            player?.pause()
            playing = false
            return
        }
        if player == nil {
            try? AVAudioSession.sharedInstance().setCategory(.playback)
            player = try? AVAudioPlayer(contentsOf: fileURL)
            startTimer()
        }
        player?.play()
        playing = player != nil
    }

    private func startTimer() {
        stopTimer()
        // 30 раз в секунду: замер громкости; рисуют полоски сами по частоте экрана
        let t = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    private func tick() {
        if let r = recorder {
            if r.isRecording {
                r.updateMeters()
                elapsed = r.currentTime
                let db: Float = r.averagePower(forChannel: 0)
                let raw: CGFloat = max(0.06, min(1, CGFloat(pow(10, Double(db) / 40))))
                level = level * 0.6 + raw * 0.4
                levels.append(raw)
                if levels.count > 1800 { levels.removeFirst(levels.count - 1800) }
            } else if (phase == .recording || phase == .locked) && !paused {
                // упёрлись в предел длительности — к прослушиванию
                toPreview()
            }
        }
        if let p = player {
            let v = p.duration > 0 ? p.currentTime / p.duration : 0
            if abs(v - playProgress) > 0.004 { playProgress = v }
            if playing && !p.isPlaying {
                playing = false
                playProgress = 0
                stopTimer()
            }
        }
    }
}

/// Всё, что нужно записи вне главного потока: очередь, настройки файла, новый путь.
enum VoiceIO {
    static let maxDuration: TimeInterval = 600
    static let queue = DispatchQueue(label: "sguardo.voice", qos: .userInteractive)
    static let settings: [String: Any] = [
        AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
        AVSampleRateKey: 44_100,
        AVNumberOfChannelsKey: 1,
        AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue,
    ]
    static func newURL() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("voice-\(String(UUID().uuidString.prefix(8))).m4a")
    }
}

/// Полоса громкости записи: последние значения сжаты до `count` столбиков.
struct LevelBars: View {
    let levels: [CGFloat]
    var count: Int = 36
    var color: Color = Pal.fg
    var progress: Double? = nil

    var body: some View {
        let bars: [CGFloat] = LevelBars.compress(levels, count: count)
        HStack(alignment: .center, spacing: 2) {
            ForEach(bars.indices, id: \.self) { i in
                let played: Bool = progress.map { Double(i) / Double(max(1, bars.count)) < $0 } ?? true
                Capsule()
                    .fill(color.opacity(played ? 0.95 : 0.4))
                    .frame(width: 3, height: max(3, bars[i] * 24))
            }
        }
        .frame(height: 26)
    }

    static func compress(_ levels: [CGFloat], count: Int) -> [CGFloat] {
        guard !levels.isEmpty else { return Array(repeating: 0.08, count: count) }
        if levels.count <= count {
            let pad: [CGFloat] = Array(repeating: 0.08, count: count - levels.count)
            return pad + levels
        }
        var out: [CGFloat] = []
        out.reserveCapacity(count)
        for i in 0..<count {
            let from: Int = i * levels.count / count
            let to: Int = max(from + 1, (i + 1) * levels.count / count)
            out.append(levels[from..<min(to, levels.count)].max() ?? 0.08)
        }
        return out
    }
}

/// «0:07,3» — таймер записи с десятыми, как в Telegram.
func durationTenths(_ t: TimeInterval) -> String {
    let s: Int = max(0, Int(t.rounded(.down)))
    let d: Int = max(0, Int((t - Double(s)) * 10))
    return String(format: "%d:%02d,%d", s / 60, s % 60, d)
}

/// «0:03,27» — с сотыми, как таймер записи в Telegram.
func durationCenti(_ t: TimeInterval) -> String {
    let s: Int = max(0, Int(t.rounded(.down)))
    let c: Int = max(0, min(99, Int((t - Double(s)) * 100)))
    return String(format: "%d:%02d,%02d", s / 60, s % 60, c)
}

func durationText(_ t: TimeInterval) -> String {
    let s: Int = max(0, Int(t.rounded(.down)))
    return String(format: "%d:%02d", s / 60, s % 60)
}

/// Волна готовой записи во всю свободную ширину: прослушанное залито, остальное бледнее.
struct FullWave: View {
    let levels: [CGFloat]
    var progress: Double?
    var body: some View {
        Canvas { ctx, size in
            let step: CGFloat = 5
            let bars = LevelBars.compress(levels, count: max(1, Int(size.width / step)))
            for (i, v) in bars.enumerated() {
                let h = max(3, min(1, v) * size.height)
                let played = progress.map { Double(i) / Double(bars.count) < $0 } ?? true
                ctx.fill(Path(roundedRect: CGRect(x: CGFloat(i) * step, y: (size.height - h) / 2, width: 3, height: h), cornerRadius: 1.5),
                         with: .color(Pal.acc.opacity(played ? 0.95 : 0.35)))
            }
        }
        .frame(maxWidth: .infinity).frame(height: 28)
        .accessibilityHidden(true)
    }
}

/// Живая волна записи: свежий звук появляется справа и уезжает влево, занимает всё свободное место.
struct LiveWave: View {
    let recorder: VoiceRecorder
    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: recorder.paused)) { _ in
            let levels = recorder.levels
            Canvas { ctx, size in
                let step: CGFloat = 5
                let n = Int(size.width / step)
                for i in 0..<max(0, n) {
                    let k = levels.count - 1 - i
                    let v: CGFloat = k >= 0 ? levels[k] : 0
                    let h = max(3, min(1, v) * size.height)
                    let x = size.width - CGFloat(i) * step - 3
                    // к левому краю волна тает
                    let fade = min(1, x / 36)
                    ctx.fill(Path(roundedRect: CGRect(x: x, y: (size.height - h) / 2, width: 3, height: h), cornerRadius: 1.5),
                             with: .color(Pal.acc.opacity((k >= 0 ? 0.9 : 0.25) * Double(max(0, fade)))))
                }
            }
        }
        .frame(maxWidth: .infinity).frame(height: 28)
        .accessibilityHidden(true)
    }
}
