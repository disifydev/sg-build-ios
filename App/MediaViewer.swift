import SwiftUI
import UIKit
import AVKit
import Photos
import UniformTypeIdentifiers

// MARK: - загрузка картинок

/// Картинки переписки: свой загрузчик вместо AsyncImage — кэш в памяти (лента не перезагружает фото при прокрутке)
/// и та же политика кук, что у файлов: свой хост — с сессией, чужой — без кук (API.download).
@MainActor
final class ImageLoader {
    static let shared = ImageLoader()
    private let cache = NSCache<NSString, UIImage>()
    private var tasks: [String: Task<UIImage?, Never>] = [:]

    init() { cache.totalCostLimit = 80 * 1024 * 1024 }

    func cached(_ raw: String) -> UIImage? { cache.object(forKey: raw as NSString) }

    /// Положить уже готовую картинку (своё только что отправленное фото) — пузырь не мигает загрузкой.
    func put(_ raw: String, _ img: UIImage) {
        let cost: Int = Int(img.size.width * img.size.height * img.scale * img.scale * 4)
        cache.setObject(img, forKey: raw as NSString, cost: cost)
    }

    func load(_ raw: String) async -> UIImage? {
        if let c = cached(raw) { return c }
        if let t = tasks[raw] { return await t.value }
        let t = Task<UIImage?, Never> {
            if raw.hasPrefix("fixture:") { return fixtureImage(raw) }
            guard let url = API.media(raw), let data = try? await API.download(url) else { return nil }
            // раскрываем не на главном потоке и не больше 2048 px: лента не дёргается при прокрутке
            return await Task.detached(priority: .userInitiated) { () -> UIImage? in
                if let img = MediaPrep.downsample(data, maxPixel: 2048) { return img.preparingForDisplay() ?? img }
                guard let img = UIImage(data: data) else { return nil }
                return img.preparingForDisplay() ?? img
            }.value
        }
        tasks[raw] = t
        let img = await t.value
        tasks[raw] = nil
        if let img {
            let cost: Int = Int(img.size.width * img.size.height * img.scale * img.scale * 4)
            cache.setObject(img, forKey: raw as NSString, cost: cost)
        }
        return img
    }

    func clear() {
        cache.removeAllObjects()
        for t in tasks.values { t.cancel() }
        tasks = [:]
    }
}

/// Картинка для снимков CI (`-fixture`): градиент без сети.
func fixtureImage(_ raw: String) -> UIImage {
    let size = CGSize(width: 900, height: 1200)
    let seed: Int = abs(raw.hashValue % 360)
    return UIGraphicsImageRenderer(size: size).image { ctx in
        let c1 = UIColor(hue: CGFloat(seed) / 360, saturation: 0.45, brightness: 0.95, alpha: 1)
        let c2 = UIColor(hue: CGFloat((seed + 60) % 360) / 360, saturation: 0.6, brightness: 0.55, alpha: 1)
        let colors: CFArray = [c1.cgColor, c2.cgColor] as CFArray
        if let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1]) {
            ctx.cgContext.drawLinearGradient(g, start: .zero, end: CGPoint(x: size.width, y: size.height), options: [])
        }
        UIColor.white.withAlphaComponent(0.35).setFill()
        ctx.cgContext.fillEllipse(in: CGRect(x: 520, y: 160, width: 220, height: 220))
    }
}

struct RemoteImage: View {
    let raw: String
    var mode: ContentMode = .fill
    /// без индикатора и подписи (аватарки)
    var quiet = false
    @State private var image: UIImage?
    @State private var failed = false

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image).resizable().aspectRatio(contentMode: mode)
            } else if quiet {
                Color.clear
            } else if failed {
                VStack(spacing: 6) {
                    Image(systemName: "photo").font(.system(size: 24))
                    Text("не загрузилось").font(Typo.body(12))
                }
                .foregroundStyle(Color.white.opacity(0.7))
            } else {
                ProgressView().tint(.white)
            }
        }
        .task(id: raw) {
            if image == nil { image = ImageLoader.shared.cached(raw) }
            guard image == nil else { return }
            let img = await ImageLoader.shared.load(raw)
            image = img
            failed = img == nil
        }
    }
}

// MARK: - полноэкранный просмотр

struct MediaItem: Identifiable, Hashable {
    let id: String
    let raw: String
    let kind: String
    let name: String
    let round: Bool
    let mime: String?

    var isVideo: Bool { kind == "video" }

    var fileExtension: String {
        if let mime, let ext = UTType(mimeType: mime)?.preferredFilenameExtension { return ext }
        return isVideo ? "mp4" : "jpg"
    }
}

struct ViewerState: Identifiable {
    let id = UUID()
    let items: [MediaItem]
    let start: Int
}

/// Фото и видео переписки (эталон MediaViewer.tsx): листание, плёнка миниатюр, зум щипком и двойным тапом (2.15×),
/// свой плеер (пауза, перемотка, 1× / 1.5× / 2×, звук), горизонтальный режим, «Правка» фото, смахнуть вниз — закрыть.
struct MediaViewer: View {
    let items: [MediaItem]
    let onClose: () -> Void
    /// отредактированное фото уходит в чат; без него — сохраняется в Фото
    var onEdited: ((UIImage) -> Void)? = nil
    @Environment(Store.self) private var store
    @State private var index: Int
    @State private var zoomed = false
    @State private var drag: CGFloat = 0
    @State private var chrome = true
    @State private var share: URLBox?
    @State private var busy = false
    @State private var landscape = false
    @State private var editTarget: EditImage?

    struct EditImage: Identifiable { let id = UUID(); let image: UIImage }

    init(items: [MediaItem], start: Int, onClose: @escaping () -> Void, onEdited: ((UIImage) -> Void)? = nil) {
        self.items = items
        self.onClose = onClose
        self.onEdited = onEdited
        _index = State(initialValue: min(max(0, start), max(0, items.count - 1)))
    }

    var body: some View {
        let progress: CGFloat = min(1, abs(drag) / 320)
        GeometryReader { geo in
            ZStack {
                Color.black.opacity(Double(1 - progress * 0.85)).ignoresSafeArea()
                pager
                    .frame(width: landscape ? geo.size.height : geo.size.width, height: landscape ? geo.size.width : geo.size.height)
                    .rotationEffect(.degrees(landscape ? 90 : 0))
                    .frame(width: geo.size.width, height: geo.size.height)
                    .offset(y: drag)
                    .scaleEffect(1 - progress * 0.12)
                if chrome {
                    controls.opacity(Double(1 - progress)).transition(.opacity)
                }
            }
        }
        .statusBarHidden(!chrome)
        .presentationBackground(.clear)
        .sheet(item: $share) { box in ShareSheet(items: [box.url]) }
        .fullScreenCover(item: $editTarget) { t in
            PhotoEditorView(image: t.image) { result in
                editTarget = nil
                guard let result else { return }
                if let onEdited {
                    onEdited(result)
                    onClose()
                } else {
                    Task { await saveImage(result) }
                }
            }
        }
        .onChange(of: index) { _, _ in zoomed = false }
    }

    private var pager: some View {
        TabView(selection: $index) {
            ForEach(Array(items.enumerated()), id: \.element.id) { i, item in
                page(item, active: i == index).tag(i)
            }
        }
        .tabViewStyle(.page(indexDisplayMode: .never))
        .ignoresSafeArea()
        .simultaneousGesture(dismissGesture, including: zoomed ? .subviews : .all)
        .onTapGesture { withAnimation(.easeInOut(duration: 0.2)) { chrome.toggle() } }
    }

    @ViewBuilder private func page(_ item: MediaItem, active: Bool) -> some View {
        if item.isVideo {
            VideoPage(item: item, active: active, chrome: chrome)
        } else {
            ZoomPage(raw: item.raw, zoomed: $zoomed)
        }
    }

    private var dismissGesture: some Gesture {
        DragGesture(minimumDistance: 12)
            .onChanged { v in
                guard !zoomed, !landscape, abs(v.translation.height) > abs(v.translation.width) else { return }
                drag = v.translation.height
            }
            .onEnded { v in
                guard !zoomed, !landscape else { return }
                let fling: CGFloat = v.predictedEndTranslation.height
                if abs(drag) > 120 || abs(fling) > 420 {
                    onClose()
                } else {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { drag = 0 }
                }
            }
    }

    private var controls: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                CircleButton(system: "xmark", iconSize: 16) { onClose() }
                    .accessibilityLabel("Закрыть")
                Spacer()
                if items.count > 1 {
                    Text("\(index + 1) из \(items.count)")
                        .font(Typo.chat(14, .semibold)).foregroundStyle(.white).monospacedDigit()
                        .padding(.horizontal, 14).frame(height: 36)
                        .glassCapsule()
                }
                Spacer()
                CircleButton(system: landscape ? "rectangle.portrait.rotate" : "rectangle.landscape.rotate", iconSize: 16) {
                    haptic()
                    withAnimation(Springs.sheet) { landscape.toggle(); zoomed = false }
                }
                .accessibilityLabel(landscape ? "Вертикально" : "Горизонтально")
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            Spacer()
            if items.count > 1 && !landscape { filmstrip.padding(.bottom, 12) }
            HStack(spacing: 8) {
                pill("Поделиться", "square.and.arrow.up") { Task { await prepareShare() } }
                if current?.isVideo == false {
                    pill("Правка", "pencil.tip.crop.circle") { Task { await openEditor() } }
                }
                pill("Сохранить", "square.and.arrow.down") { Task { await save() } }
            }
            .disabled(busy)
            .overlay { if busy { ProgressView().tint(.white) } }
            .padding(.bottom, 18)
        }
    }

    private func pill(_ title: String, _ icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon).font(Typo.chat(14, .semibold)).lineLimit(1).fixedSize()
                .foregroundStyle(.white).padding(.horizontal, 13).frame(height: 44)
        }
        .buttonStyle(PressStyle())
        .glassCapsule(interactive: true)
    }

    /// Плёнка миниатюр: текущая шире и в белой рамке, тап — перейти.
    private var filmstrip: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 3) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { i, item in
                        Button {
                            haptic()
                            withAnimation(Springs.snappy) { index = i }
                        } label: {
                            ZStack {
                                if item.isVideo {
                                    Color.white.opacity(0.12)
                                    Image(systemName: "play.fill").font(.system(size: 11)).foregroundStyle(.white)
                                } else {
                                    RemoteImage(raw: item.raw, quiet: true)
                                }
                            }
                            .frame(width: i == index ? 44 : 30, height: 46)
                            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).stroke(Color.white, lineWidth: i == index ? 2 : 0))
                            .opacity(i == index ? 1 : 0.6)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Перейти к \(i + 1)")
                        .id(i)
                    }
                }
                .padding(.horizontal, 16)
            }
            .frame(height: 50)
            .onAppear { proxy.scrollTo(index, anchor: .center) }
            .onChange(of: index) { _, i in withAnimation(Springs.snappy) { proxy.scrollTo(i, anchor: .center) } }
        }
    }

    private var current: MediaItem? { items.indices.contains(index) ? items[index] : nil }

    /// Файл текущего фото/видео во временной папке (её чистит выход из аккаунта).
    private func localFile(_ item: MediaItem) async throws -> URL {
        let data: Data
        if item.raw.hasPrefix("fixture:") {
            data = fixtureImage(item.raw).jpegData(compressionQuality: 0.9) ?? Data()
        } else {
            guard let url = API.media(item.raw) else { throw APIError(status: 0, message: "Файл недоступен") }
            data = try await API.download(url)
        }
        let dest = FileManager.default.temporaryDirectory.appendingPathComponent("sguardo-\(String(UUID().uuidString.prefix(6))).\(item.fileExtension)")
        try data.write(to: dest)
        return dest
    }

    private func prepareShare() async {
        guard let item = current else { return }
        busy = true
        defer { busy = false }
        do { share = URLBox(url: try await localFile(item)) } catch { store.show(friendly(error), ok: false) }
    }

    private func openEditor() async {
        guard let item = current, !item.isVideo else { return }
        busy = true
        defer { busy = false }
        if let img = await ImageLoader.shared.load(item.raw) {
            editTarget = EditImage(image: img)
        } else {
            store.show("Фото ещё не загрузилось", ok: false)
        }
    }

    private func saveImage(_ img: UIImage) async {
        let status: PHAuthorizationStatus = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            store.show("Нет доступа к Фото — разреши в настройках iPhone", ok: false)
            return
        }
        do {
            try await PHPhotoLibrary.shared().performChanges { _ = PHAssetChangeRequest.creationRequestForAsset(from: img) }
            store.show("Фото сохранено")
        } catch {
            store.show("Не получилось сохранить", ok: false)
        }
    }

    private func save() async {
        guard let item = current else { return }
        busy = true
        defer { busy = false }
        let status: PHAuthorizationStatus = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            store.show("Нет доступа к Фото — разреши в настройках iPhone", ok: false)
            return
        }
        do {
            let file = try await localFile(item)
            let video = item.isVideo
            try await PHPhotoLibrary.shared().performChanges {
                if video {
                    _ = PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: file)
                } else {
                    _ = PHAssetChangeRequest.creationRequestForAssetFromImage(atFileURL: file)
                }
            }
            store.show(video ? "Видео сохранено в Фото" : "Фото сохранено")
        } catch {
            store.show("Не получилось сохранить", ok: false)
        }
    }
}

private struct ZoomPage: View {
    let raw: String
    @Binding var zoomed: Bool
    @State private var image: UIImage?
    @State private var failed = false

    var body: some View {
        ZStack {
            if let image {
                ZoomableImage(image: image, zoomed: $zoomed)
            } else if failed {
                VStack(spacing: 8) {
                    Image(systemName: "photo").font(.system(size: 34))
                    Text("Фото не загрузилось").font(Typo.body(15))
                }
                .foregroundStyle(Color.white.opacity(0.7))
            } else {
                ProgressView().tint(.white)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: raw) {
            if image == nil { image = ImageLoader.shared.cached(raw) }
            guard image == nil else { return }
            let img = await ImageLoader.shared.load(raw)
            image = img
            failed = img == nil
        }
    }
}

/// Слой AVPlayer без системных контролов.
private struct ViewerPlayerLayer: UIViewRepresentable {
    let player: AVPlayer
    var fill = false

    final class LayerHost: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }

    func makeUIView(context: Context) -> LayerHost {
        let v = LayerHost()
        v.playerLayer.player = player
        v.playerLayer.videoGravity = fill ? .resizeAspectFill : .resizeAspect
        v.backgroundColor = .clear
        return v
    }

    func updateUIView(_ v: LayerHost, context: Context) {
        if v.playerLayer.player !== player { v.playerLayer.player = player }
    }
}

/// Позиция ролика: обновляется наблюдателем AVPlayer, не трогая состояние вью из фонового потока.
@MainActor @Observable
private final class PlaybackClock {
    var time: Double = 0
    var duration: Double = 0
    var ended = false
}

/// Видео со своим плеером: пауза, перемотка ползунком, скорость 1× / 1.5× / 2×, звук.
private struct VideoPage: View {
    let item: MediaItem
    let active: Bool
    let chrome: Bool
    @State private var player: AVPlayer?
    @State private var clock = PlaybackClock()
    @State private var playing = false
    @State private var muted = false
    @State private var rate: Float = 1
    @State private var scrubbing = false
    @State private var scrubTime: Double = 0
    @State private var observer: Any?

    var body: some View {
        ZStack {
            if let player {
                ViewerPlayerLayer(player: player, fill: item.round)
                    .frame(maxWidth: item.round ? 340 : .infinity, maxHeight: item.round ? 340 : .infinity)
                    .clipShape(item.round ? AnyShape(Circle()) : AnyShape(Rectangle()))
                if !playing {
                    Button { toggle() } label: {
                        Image(systemName: "play.fill").font(.system(size: 26)).foregroundStyle(.white)
                            .frame(width: 68, height: 68)
                    }
                    .glass(.dark, in: Circle(), interactive: true)
                    .accessibilityLabel("Воспроизвести")
                    .transition(.scale.combined(with: .opacity))
                }
            } else {
                ProgressView().tint(.white)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .bottom) {
            if chrome, player != nil { bar.padding(.bottom, 136).transition(.opacity) }
        }
        .onAppear(perform: setup)
        .onChange(of: active) { _, on in if on { play() } else { pause() } }
        .onChange(of: clock.ended) { _, e in
            if e { withAnimation(.easeOut(duration: 0.15)) { playing = false }; player?.seek(to: .zero); clock.ended = false }
        }
        .onDisappear {
            pause()
            if let observer { player?.removeTimeObserver(observer) }
            observer = nil
        }
    }

    private var bar: some View {
        HStack(spacing: 10) {
            Button { toggle() } label: {
                Image(systemName: playing ? "pause.fill" : "play.fill").font(.system(size: 15, weight: .semibold)).frame(width: 30, height: 30)
            }
            .accessibilityLabel(playing ? "Пауза" : "Воспроизвести")
            Text(fmt(scrubbing ? scrubTime : clock.time)).font(Typo.chat(12, .medium)).monospacedDigit()
            Slider(value: Binding(get: { scrubbing ? scrubTime : clock.time }, set: { scrubTime = $0 }),
                   in: 0...max(clock.duration, 0.1)) { editing in
                if editing { scrubTime = clock.time }
                scrubbing = editing
                if !editing {
                    clock.time = scrubTime
                    player?.seek(to: CMTime(seconds: scrubTime, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
                }
            }
            .tint(.white)
            Text(fmt(clock.duration)).font(Typo.chat(12, .medium)).monospacedDigit()
            Button {
                haptic()
                rate = rate == 1 ? 1.5 : (rate == 1.5 ? 2 : 1)
                if playing { player?.rate = rate }
            } label: {
                Text(rate == 1 ? "1×" : (rate == 1.5 ? "1.5×" : "2×")).font(Typo.chat(12.5, .bold)).frame(minWidth: 34, minHeight: 30)
            }
            .accessibilityLabel("Скорость")
            Button { muted.toggle(); player?.isMuted = muted } label: {
                Image(systemName: muted ? "speaker.slash.fill" : "speaker.wave.2.fill").font(.system(size: 14, weight: .semibold)).frame(width: 30, height: 30)
            }
            .accessibilityLabel(muted ? "Включить звук" : "Выключить звук")
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 12).frame(height: 46)
        .glassCapsule(.dark)
        .padding(.horizontal, 14)
    }

    private func setup() {
        guard player == nil, let url = API.media(item.raw), !item.raw.hasPrefix("fixture:") else { return }
        try? AVAudioSession.sharedInstance().setCategory(.playback)
        let p = AVPlayer(playerItem: AVPlayerItem(asset: AVURLAsset(url: url, options: API.assetOptions(for: url))))
        let c = clock
        observer = p.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.25, preferredTimescale: 600), queue: .main) { [weak p] t in
            let now = t.seconds.isFinite ? t.seconds : 0
            let d = p?.currentItem?.duration.seconds ?? 0
            MainActor.assumeIsolated {
                c.time = now
                if d.isFinite, d > 0 { c.duration = d }
                if c.duration > 0, now >= c.duration - 0.05, (p?.rate ?? 0) == 0 { c.ended = true }
            }
        }
        player = p
        if active { play() }
    }

    private func toggle() { haptic(); if playing { pause() } else { play() } }

    private func play() {
        guard let player else { return }
        player.playImmediately(atRate: rate)
        withAnimation(.easeOut(duration: 0.15)) { playing = true }
    }

    private func pause() {
        player?.pause()
        withAnimation(.easeOut(duration: 0.15)) { playing = false }
    }

    private func fmt(_ s: Double) -> String {
        let v = Int(max(0, s.isFinite ? s : 0))
        return String(format: "%d:%02d", v / 60, v % 60)
    }
}

/// Зум как в «Фото»: UIScrollView (щипок, двойной тап, инерция).
struct ZoomableImage: UIViewRepresentable {
    let image: UIImage
    @Binding var zoomed: Bool

    func makeCoordinator() -> Coordinator { Coordinator(zoomed: $zoomed) }

    func makeUIView(context: Context) -> UIScrollView {
        let sv = UIScrollView()
        sv.delegate = context.coordinator
        sv.minimumZoomScale = 1
        sv.maximumZoomScale = 5
        sv.bouncesZoom = true
        sv.showsHorizontalScrollIndicator = false
        sv.showsVerticalScrollIndicator = false
        sv.contentInsetAdjustmentBehavior = .never
        sv.backgroundColor = .clear
        let iv = UIImageView(image: image)
        iv.contentMode = .scaleAspectFit
        iv.translatesAutoresizingMaskIntoConstraints = false
        sv.addSubview(iv)
        NSLayoutConstraint.activate([
            iv.widthAnchor.constraint(equalTo: sv.frameLayoutGuide.widthAnchor),
            iv.heightAnchor.constraint(equalTo: sv.frameLayoutGuide.heightAnchor),
            iv.leadingAnchor.constraint(equalTo: sv.contentLayoutGuide.leadingAnchor),
            iv.trailingAnchor.constraint(equalTo: sv.contentLayoutGuide.trailingAnchor),
            iv.topAnchor.constraint(equalTo: sv.contentLayoutGuide.topAnchor),
            iv.bottomAnchor.constraint(equalTo: sv.contentLayoutGuide.bottomAnchor),
        ])
        context.coordinator.imageView = iv
        let dt = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.doubleTap(_:)))
        dt.numberOfTapsRequired = 2
        sv.addGestureRecognizer(dt)
        return sv
    }

    func updateUIView(_ sv: UIScrollView, context: Context) {
        if context.coordinator.imageView?.image !== image { context.coordinator.imageView?.image = image }
    }

    final class Coordinator: NSObject, UIScrollViewDelegate {
        var zoomed: Binding<Bool>
        weak var imageView: UIImageView?

        init(zoomed: Binding<Bool>) { self.zoomed = zoomed }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }

        func scrollViewDidZoom(_ scrollView: UIScrollView) {
            let z: Bool = scrollView.zoomScale > 1.01
            let binding = zoomed
            if binding.wrappedValue != z { DispatchQueue.main.async { binding.wrappedValue = z } }
        }

        func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
            let z: Bool = scale > 1.01
            let binding = zoomed
            DispatchQueue.main.async { if binding.wrappedValue != z { binding.wrappedValue = z } }
        }

        @objc func doubleTap(_ g: UITapGestureRecognizer) {
            guard let sv = g.view as? UIScrollView else { return }
            if sv.zoomScale > 1.01 {
                sv.setZoomScale(1, animated: true)
            } else {
                let p: CGPoint = g.location(in: imageView)
                let w: CGFloat = sv.bounds.width / 2.15
                let h: CGFloat = sv.bounds.height / 2.15
                sv.zoom(to: CGRect(x: p.x - w / 2, y: p.y - h / 2, width: w, height: h), animated: true)
            }
        }
    }
}

struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}
