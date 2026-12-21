import SwiftUI
import AVFoundation
import AVKit

/// Камера для «кружка» Telegram: фронтальная, VGA. Запись — AVAssetWriter из потока кадров, поэтому камеру можно
/// перевернуть прямо во время записи (как в Telegram), а запись идёт с момента касания, не дожидаясь «готовности».
/// Сервер обрезает видео в квадрат 384 px и отправляет в Telegram как video note.
final class CameraModel: NSObject, ObservableObject, AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate {
    @Published var ready = false
    @Published var recording = false
    /// длительность готового кружка; во время записи — `liveElapsed` (не публикуется, чтобы экран чата не перерисовывался)
    var elapsed: TimeInterval = 0
    @Published var outputURL: URL?
    @Published var problem: String?
    /// запись остановили раньше первого кадра — файла не будет
    @Published var emptyStops = 0
    /// сейчас снимает фронтальная камера (для вспышки: экран или фонарик)
    @Published var isFront = true

    let session = AVCaptureSession()
    private let videoOut = AVCaptureVideoDataOutput()
    private let audioOut = AVCaptureAudioDataOutput()
    private let queue = DispatchQueue(label: "sguardo.camera")
    private let dataQueue = DispatchQueue(label: "sguardo.camera.data")
    private var startedAt: Date?
    private var configured = false
    private var front = true
    static let maxDuration: Double = 60

    // состояние записи — только на dataQueue
    private var writer: AVAssetWriter?
    private var vIn: AVAssetWriterInput?
    private var aIn: AVAssetWriterInput?
    private var wantWrite = false
    private var sessionStart: CMTime?
    private var fileURL: URL?
    private var hasAudio = false

    /// Время записи прямо сейчас (с момента касания).
    var liveElapsed: TimeInterval {
        guard recording, let s = startedAt else { return elapsed }
        return min(Self.maxDuration, Date().timeIntervalSince(s))
    }

    /// Заранее (чат Telegram открыт): настроить камеру без запуска, чтобы по нажатию картинка пошла сразу.
    func warm() {
        guard AVCaptureDevice.authorizationStatus(for: .video) == .authorized else { return }
        let audio = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        queue.async { self.configure(audio: audio, run: false) }
    }

    func prepare() {
        // доступ уже есть — включаем камеру сразу, без ожидания системных вопросов
        let vs = AVCaptureDevice.authorizationStatus(for: .video)
        let asr = AVCaptureDevice.authorizationStatus(for: .audio)
        if vs == .authorized, asr != .notDetermined {
            let audio = asr == .authorized
            queue.async { self.configure(audio: audio, run: true) }
            return
        }
        Task { @MainActor in
            let video: Bool = await AVCaptureDevice.requestAccess(for: .video)
            let audio: Bool = await AVCaptureDevice.requestAccess(for: .audio)
            guard video else {
                self.problem = "Нет доступа к камере — разреши в настройках iPhone"
                return
            }
            self.queue.async { self.configure(audio: audio, run: true) }
        }
    }

    private func configure(audio: Bool, run: Bool) {
        if configured {
            guard run else { return }
            if !session.isRunning { session.startRunning() }
            DispatchQueue.main.async { self.ready = self.session.isRunning }
            return
        }
        configured = true
        session.beginConfiguration()
        session.sessionPreset = session.canSetSessionPreset(.vga640x480) ? .vga640x480 : .medium
        guard let cam = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front),
              let input = try? AVCaptureDeviceInput(device: cam), session.canAddInput(input) else {
            session.commitConfiguration()
            DispatchQueue.main.async { self.problem = "Камера недоступна на этом устройстве" }
            return
        }
        session.addInput(input)
        front = true
        var micOK = false
        if audio, let mic = AVCaptureDevice.default(for: .audio), let micInput = try? AVCaptureDeviceInput(device: mic), session.canAddInput(micInput) {
            session.addInput(micInput)
            micOK = true
        }
        videoOut.alwaysDiscardsLateVideoFrames = true
        videoOut.setSampleBufferDelegate(self, queue: dataQueue)
        if session.canAddOutput(videoOut) { session.addOutput(videoOut) }
        if micOK {
            audioOut.setSampleBufferDelegate(self, queue: dataQueue)
            if session.canAddOutput(audioOut) { session.addOutput(audioOut) } else { micOK = false }
        }
        let withAudio = micOK
        dataQueue.async { self.hasAudio = withAudio }
        orientVideo()
        session.commitConfiguration()
        guard run else { return }
        session.startRunning()
        DispatchQueue.main.async { self.ready = self.session.isRunning }
    }

    /// Портрет и зеркало у фронтальной — заново после каждой смены камеры (соединение пересоздаётся).
    private func orientVideo() {
        guard let c = videoOut.connection(with: .video) else { return }
        if c.isVideoRotationAngleSupported(90) { c.videoRotationAngle = 90 }
        if c.isVideoMirroringSupported { c.automaticallyAdjustsVideoMirroring = false; c.isVideoMirrored = front }
    }

    /// Начать запись сейчас: файл пойдёт с первого кадра камеры (если она ещё включается — чуть позже).
    func record() {
        guard !recording else { return }
        outputURL = nil
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("note-\(String(UUID().uuidString.prefix(8))).mov")
        recording = true
        elapsed = 0
        startedAt = Date()
        dataQueue.async {
            self.fileURL = url
            self.writer = nil
            self.vIn = nil
            self.aIn = nil
            self.sessionStart = nil
            self.wantWrite = true
        }
    }

    func stop() {
        guard recording else { return }
        dataQueue.async { self.finish() }
    }

    /// dataQueue: закрыть файл и отдать его (или сообщить, что кадров не было).
    private func finish() {
        guard wantWrite else { return }
        wantWrite = false
        guard let w = writer, w.status == .writing else {
            writer?.cancelWriting()
            writer = nil
            DispatchQueue.main.async {
                self.recording = false
                self.elapsed = 0
                self.emptyStops += 1
            }
            return
        }
        vIn?.markAsFinished()
        aIn?.markAsFinished()
        let url = fileURL
        writer = nil
        w.finishWriting {
            DispatchQueue.main.async {
                if let s = self.startedAt { self.elapsed = min(Self.maxDuration, Date().timeIntervalSince(s)) }
                self.recording = false
                if w.status == .completed, let url { self.outputURL = url } else { self.problem = "Запись не получилась, попробуй ещё раз" }
            }
        }
    }

    func reset() {
        if let outputURL { try? FileManager.default.removeItem(at: outputURL) }
        outputURL = nil
        elapsed = 0
    }

    /// Фронтальная ↔ основная камера — прямо во время записи, файл не прерывается.
    func switchCamera() {
        queue.async {
            let inputs: [AVCaptureDeviceInput] = self.session.inputs.compactMap { $0 as? AVCaptureDeviceInput }
            guard let current = inputs.first(where: { $0.device.hasMediaType(.video) }) else { return }
            let pos: AVCaptureDevice.Position = current.device.position == .front ? .back : .front
            guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: pos),
                  let input = try? AVCaptureDeviceInput(device: device) else { return }
            self.session.beginConfiguration()
            self.session.removeInput(current)
            if self.session.canAddInput(input) {
                self.session.addInput(input)
                self.front = pos == .front
                let f = self.front
                DispatchQueue.main.async { self.isFront = f }
            } else {
                self.session.addInput(current)
            }
            self.orientVideo()
            self.session.commitConfiguration()
        }
    }

    /// Фонарик основной камеры (у фронтальной его нет — там светит экран).
    func torch(_ on: Bool) {
        queue.async {
            guard let d = self.session.inputs.compactMap({ ($0 as? AVCaptureDeviceInput)?.device }).first(where: { $0.hasMediaType(.video) }),
                  d.hasTorch, (try? d.lockForConfiguration()) != nil else { return }
            if on, d.isTorchModeSupported(.on) { try? d.setTorchModeOn(level: 1.0) } else if d.torchMode != .off { d.torchMode = .off }
            d.unlockForConfiguration()
        }
    }

    func shutdown() {
        ready = false
        torch(false)
        dataQueue.async { if self.wantWrite { self.finish() } }
        queue.async { self.session.stopRunning() }
    }

    // MARK: кадры и звук (dataQueue)

    func captureOutput(_ output: AVCaptureOutput, didOutput sb: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard wantWrite, let url = fileURL else { return }
        let pts = CMSampleBufferGetPresentationTimeStamp(sb)
        let isVideo = output === videoOut
        if writer == nil {
            // файл открываем по первому кадру: размер берём из него (портрет 480×640)
            guard isVideo, let fmt = CMSampleBufferGetFormatDescription(sb) else { return }
            let dims = CMVideoFormatDescriptionGetDimensions(fmt)
            guard let w = try? AVAssetWriter(outputURL: url, fileType: .mov) else { return }
            let v = AVAssetWriterInput(mediaType: .video, outputSettings: [
                AVVideoCodecKey: AVVideoCodecType.h264,
                AVVideoWidthKey: Int(dims.width),
                AVVideoHeightKey: Int(dims.height),
                AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 1_400_000],
            ])
            v.expectsMediaDataInRealTime = true
            if w.canAdd(v) { w.add(v) }
            var a: AVAssetWriterInput?
            if hasAudio {
                let ai = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                    AVFormatIDKey: kAudioFormatMPEG4AAC, AVNumberOfChannelsKey: 1, AVSampleRateKey: 44_100, AVEncoderBitRateKey: 64_000,
                ])
                ai.expectsMediaDataInRealTime = true
                if w.canAdd(ai) { w.add(ai); a = ai }
            }
            guard w.startWriting() else { return }
            w.startSession(atSourceTime: pts)
            writer = w
            vIn = v
            aIn = a
            sessionStart = pts
        }
        guard let w = writer, w.status == .writing, let start = sessionStart else { return }
        if CMTimeGetSeconds(CMTimeSubtract(pts, start)) >= Self.maxDuration {
            finish()
            return
        }
        if isVideo {
            if let v = vIn, v.isReadyForMoreMediaData { v.append(sb) }
        } else if let a = aIn, a.isReadyForMoreMediaData, CMTimeCompare(pts, start) >= 0 {
            a.append(sb)
        }
    }
}

struct CameraPreview: UIViewRepresentable {
    let session: AVCaptureSession

    final class PreviewView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var preview: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    }

    func makeUIView(context: Context) -> PreviewView {
        let v = PreviewView()
        v.preview.session = session
        v.preview.videoGravity = .resizeAspectFill
        return v
    }

    func updateUIView(_ uiView: PreviewView, context: Context) {}
}

/// Зацикленный просмотр записанного кружка.
struct LoopingVideo: UIViewRepresentable {
    let url: URL

    final class PlayerView: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
        var looper: AVPlayerLooper?
    }

    func makeUIView(context: Context) -> PlayerView {
        let v = PlayerView()
        let q = AVQueuePlayer()
        v.looper = AVPlayerLooper(player: q, templateItem: AVPlayerItem(url: url))
        v.playerLayer.player = q
        v.playerLayer.videoGravity = .resizeAspectFill
        try? AVAudioSession.sharedInstance().setCategory(.playback)
        q.play()
        return v
    }

    func updateUIView(_ uiView: PlayerView, context: Context) {}

    static func dismantleUIView(_ uiView: PlayerView, coordinator: ()) {
        uiView.playerLayer.player?.pause()
        uiView.looper = nil
    }
}
