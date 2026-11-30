import SwiftUI
import Photos
import AVFoundation
import PencilKit

/// Предпросмотр вложений на весь экран, как в Telegram: листание, кружок выбора с номером, подпись и отправка.
/// Фото: обрезка и рисование. Видео: просмотр, обрезка по длине, формат кадра, рисование, разрешение 1080…240.
struct AttachPreview: View {
    let items: [GalleryItem]
    let start: Int
    /// открыто из счётчика: только выбранное (кнопка «+» — вернуться к сетке и добавить ещё)
    let onlyPicked: Bool
    let manager: PHCachingImageManager
    @Binding var picked: [String]
    @Binding var edited: [String: UIImage]
    @Binding var videoEdits: [String: VideoEdit]
    @Binding var caption: String
    @Binding var options: AttachOptions
    let onSend: (String?) -> Void
    let onClose: () -> Void

    @State private var index = 0
    @State private var cropTarget: EditTarget?
    @State private var drawTarget: EditTarget?
    @State private var drawingVideo = false
    @State private var drawings: [String: PKDrawing] = [:]
    @State private var videoInfo: [String: VideoInfo] = [:]
    @State private var playhead: [String: Double] = [:]
    @FocusState private var captionFocused: Bool

    struct EditTarget: Identifiable { let id = UUID(); let itemId: String; let image: UIImage }

    private var current: GalleryItem? { items.indices.contains(index) ? items[index] : nil }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            TabView(selection: $index) {
                ForEach(Array(items.enumerated()), id: \.element.id) { i, item in
                    page(item, isCurrent: i == index)
                        .tag(i)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .ignoresSafeArea()
            .scrollDisabled(drawingVideo)

            VStack(spacing: 0) {
                topBar
                Spacer()
                if !drawingVideo { bottomPanel }
            }
        }
        .preferredColorScheme(.dark)
        .onAppear { index = min(max(0, start), max(0, items.count - 1)) }
        .onReceive(NotificationCenter.default.publisher(for: .attachDrawDone)) { _ in withAnimation(Springs.ios) { drawingVideo = false } }
        .fullScreenCover(item: $cropTarget) { t in
            CropEditor(image: t.image) { result in
                if let result { edited[t.itemId] = result; select(t.itemId) }
                cropTarget = nil
            }
        }
        .fullScreenCover(item: $drawTarget) { t in
            PhotoEditorView(image: t.image) { result in
                if let result { edited[t.itemId] = result; select(t.itemId) }
                drawTarget = nil
            }
        }
    }

    // MARK: верх

    private var topBar: some View {
        HStack {
            Button { haptic(); onClose() } label: {
                Image(systemName: drawingVideo ? "xmark" : "chevron.left").font(.system(size: 17, weight: .semibold)).foregroundStyle(.white)
                    .frame(width: 44, height: 44).contentShape(Circle())
            }
            .glass(.light, in: Circle(), interactive: true)
            .opacity(drawingVideo ? 0 : 1)
            .accessibilityLabel("Назад")
            Spacer()
            if items.count > 1 {
                Text("\(index + 1) из \(items.count)").font(Typo.chat(15, .semibold)).foregroundStyle(.white)
                    .padding(.horizontal, 12).frame(height: 32).glassCapsule()
            }
            Spacer()
            if let item = current {
                let n = picked.firstIndex(of: item.id).map { $0 + 1 }
                Button { toggle(item.id) } label: {
                    ZStack {
                        if let n {
                            Circle().fill(Pal.acc)
                            Text("\(n)").font(Typo.chat(15, .bold)).foregroundStyle(Pal.onAcc)
                        } else {
                            Circle().fill(Color.black.opacity(0.25))
                        }
                        Circle().stroke(Color.white, lineWidth: 2)
                    }
                    .frame(width: 30, height: 30)
                    .frame(width: 44, height: 44).contentShape(Circle())
                }
                .buttonStyle(PressStyle())
                .animation(Springs.bounce, value: n)
                .opacity(drawingVideo ? 0 : 1)
                .accessibilityLabel(n == nil ? "Выбрать" : "Снять выбор")
            }
        }
        .padding(.horizontal, 12).padding(.top, 4)
    }

    // MARK: страница

    @ViewBuilder private func page(_ item: GalleryItem, isCurrent: Bool) -> some View {
        if item.isVideo {
            VideoEditPage(item: item, isCurrent: isCurrent, info: infoBinding(item.id), edit: editBinding(item.id),
                          playhead: Binding(get: { playhead[item.id] ?? 0 }, set: { playhead[item.id] = $0 }),
                          drawing: Binding(get: { drawings[item.id] ?? PKDrawing() }, set: { drawings[item.id] = $0 }),
                          drawingMode: isCurrent && drawingVideo)
        } else {
            PhotoPage(item: item, manager: manager, override: edited[item.id])
        }
    }

    private func infoBinding(_ id: String) -> Binding<VideoInfo?> {
        Binding(get: { videoInfo[id] }, set: { videoInfo[id] = $0 })
    }

    private func editBinding(_ id: String) -> Binding<VideoEdit> {
        Binding(get: { videoEdits[id] ?? VideoEdit() }, set: { videoEdits[id] = $0 })
    }

    // MARK: низ

    @ViewBuilder private var bottomPanel: some View {
        VStack(spacing: 10) {
            if let item = current {
                if item.isVideo, let info = videoInfo[item.id] {
                    videoTools(item, info: info)
                } else if !item.isVideo {
                    photoTools(item)
                }
            }
            HStack(alignment: .bottom, spacing: 8) {
                if onlyPicked {
                    Button { haptic(); onClose() } label: {
                        Image(systemName: "plus").font(.system(size: 18, weight: .semibold)).foregroundStyle(.white)
                            .frame(width: 44, height: 44).contentShape(Circle())
                    }
                    .glass(.light, in: Circle(), interactive: true)
                    .accessibilityLabel("Добавить ещё фото")
                }
                TextField("", text: $caption, prompt: Text("Добавить подпись…").foregroundColor(.white.opacity(0.5)), axis: .vertical)
                    .lineLimit(1...5)
                    .focused($captionFocused)
                    .font(Typo.chat(16)).foregroundStyle(.white)
                    .padding(.horizontal, 16).padding(.vertical, 11)
                    .frame(minHeight: 44)
                    .glass(.light, in: RoundedRectangle(cornerRadius: 22, style: .continuous), interactive: true)
                AttachSendButton(options: $options, busy: false, count: max(1, picked.count)) { onSend(current?.id) }
            }
        }
        .padding(.horizontal, 12).padding(.bottom, 8)
    }

    private func photoTools(_ item: GalleryItem) -> some View {
        HStack(spacing: 10) {
            toolButton("crop", "Обрезать") { loadFull(item) { img in cropTarget = EditTarget(itemId: item.id, image: img) } }
            toolButton("scribble", "Рисовать") { loadFull(item) { img in drawTarget = EditTarget(itemId: item.id, image: img) } }
            if edited[item.id] != nil {
                toolButton("arrow.uturn.backward", "Сбросить") { edited[item.id] = nil }
            }
            Spacer()
        }
    }

    private func videoTools(_ item: GalleryItem, info: VideoInfo) -> some View {
        let edit = editBinding(item.id)
        return VStack(spacing: 10) {
            TrimBar(asset: info.asset, duration: info.duration,
                    start: Binding(get: { edit.wrappedValue.start }, set: { edit.wrappedValue.start = $0 }),
                    end: Binding(get: { edit.wrappedValue.end ?? info.duration }, set: { edit.wrappedValue.end = $0 >= info.duration - 0.05 ? nil : $0 }),
                    playhead: playhead[item.id] ?? 0)
            HStack(spacing: 8) {
                Menu {
                    ForEach(VideoInfo.aspects.indices, id: \.self) { i in
                        let a = VideoInfo.aspects[i]
                        Button {
                            haptic()
                            withAnimation(Springs.ios) { edit.wrappedValue.aspect = a.value; edit.wrappedValue.drawing = nil; drawings[item.id] = nil }
                        } label: {
                            if edit.wrappedValue.aspect == a.value { Label(a.title, systemImage: "checkmark") } else { Text(a.title) }
                        }
                    }
                } label: {
                    toolLabel("crop", VideoInfo.aspects.first { $0.value == edit.wrappedValue.aspect }?.title ?? "Формат")
                }
                toolButton("scribble", "Рисовать") { withAnimation(Springs.ios) { drawingVideo = true } }
                Spacer(minLength: 0)
                ResolutionSlider(steps: info.steps,
                                 value: Binding(get: { edit.wrappedValue.shortSide ?? info.autoSide },
                                                set: { edit.wrappedValue.shortSide = $0 }),
                                 seconds: max(0.5, (edit.wrappedValue.end ?? info.duration) - edit.wrappedValue.start))
                    .frame(width: 190)
            }
        }
    }

    private func toolButton(_ icon: String, _ title: String, action: @escaping () -> Void) -> some View {
        Button { haptic(); action() } label: { toolLabel(icon, title) }
            .buttonStyle(PressStyle())
    }

    private func toolLabel(_ icon: String, _ title: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon).font(.system(size: 14, weight: .semibold))
            Text(title).font(Typo.chat(14, .semibold)).lineLimit(1)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 12).frame(height: 36)
        .glassCapsule(interactive: true)
    }

    private func toggle(_ id: String) {
        haptic()
        withAnimation(Springs.bounce) {
            if let i = picked.firstIndex(of: id) { picked.remove(at: i) }
            else if picked.count < 10 { picked.append(id) }
        }
    }

    /// Правка кадра = выбор (как в Telegram).
    private func select(_ id: String) {
        if !picked.contains(id) && picked.count < 10 { picked.append(id) }
    }

    /// Фото в полном размере для обрезки и рисования (уже изменённое — его и правим).
    private func loadFull(_ item: GalleryItem, _ done: @escaping (UIImage) -> Void) {
        if let e = edited[item.id] { done(e); return }
        switch item {
        case .shot(let s):
            if let d = try? Data(contentsOf: s.url), let img = MediaPrep.downsample(d, maxPixel: 2560) { done(img) }
        case .asset(let a):
            let o = PHImageRequestOptions()
            o.isNetworkAccessAllowed = true
            o.deliveryMode = .highQualityFormat
            manager.requestImage(for: a, targetSize: CGSize(width: 2560, height: 2560), contentMode: .aspectFit, options: o) { img, info in
                let degraded = (info?[PHImageResultIsDegradedKey] as? Bool) ?? false
                guard let img, !degraded else { return }
                DispatchQueue.main.async { done(img) }
            }
        }
    }
}

// MARK: - фото

struct PhotoPage: View {
    let item: GalleryItem
    let manager: PHCachingImageManager
    var override: UIImage?
    @State private var image: UIImage?
    @State private var zoom: CGFloat = 1
    @State private var lastZoom: CGFloat = 1

    var body: some View {
        ZStack {
            if let img = override ?? image {
                Image(uiImage: img).resizable().scaledToFit()
                    .scaleEffect(zoom)
                    .gesture(MagnificationGesture()
                        .onChanged { v in zoom = max(1, min(4, lastZoom * v)) }
                        .onEnded { _ in lastZoom = zoom; if zoom < 1.05 { withAnimation(Springs.ios) { zoom = 1; lastZoom = 1 } } })
                    .onTapGesture(count: 2) { withAnimation(Springs.ios) { zoom = zoom > 1 ? 1 : 2.2; lastZoom = zoom } }
            } else {
                ProgressView().tint(.white)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: item.id) {
            switch item {
            case .shot(let s):
                if let d = try? Data(contentsOf: s.url) { image = MediaPrep.downsample(d, maxPixel: 2048) }
            case .asset(let a):
                let o = PHImageRequestOptions()
                o.isNetworkAccessAllowed = true
                o.deliveryMode = .opportunistic
                manager.requestImage(for: a, targetSize: CGSize(width: 2048, height: 2048), contentMode: .aspectFit, options: o) { img, _ in
                    if let img { DispatchQueue.main.async { image = img } }
                }
            }
        }
    }
}

// MARK: - видео

/// Сведения о видео для правок: сам ролик (для плеера и полоски кадров), размер кадра после поворота, длительность.
struct VideoInfo {
    let asset: AVAsset
    let size: CGSize
    let duration: Double

    static let aspects: [(title: String, value: CGFloat?)] = [("Оригинал", nil), ("Квадрат", 1), ("9:16", 9.0 / 16.0), ("16:9", 16.0 / 9.0), ("4:5", 4.0 / 5.0)]

    /// Разрешения, как в Telegram: 1080 / 720 / 480 / 360 / 240 — не больше, чем снято.
    var steps: [CGFloat] {
        let short = min(size.width, size.height)
        let all: [CGFloat] = [240, 360, 480, 720, 1080]
        let s = all.filter { $0 <= short + 1 }
        return s.isEmpty ? [240] : s
    }

    /// Без выбора: как при обычной отправке (~720p, длинное — меньше).
    var autoSide: CGFloat {
        let fits = MediaPrep.budgetBits / max(duration, 1) - 128_000
        let target: CGFloat = fits < 550_000 ? 360 : (fits < 1_100_000 ? 480 : 720)
        return steps.last { $0 <= target } ?? steps[0]
    }
}

struct VideoEditPage: View {
    let item: GalleryItem
    let isCurrent: Bool
    @Binding var info: VideoInfo?
    @Binding var edit: VideoEdit
    @Binding var playhead: Double
    @Binding var drawing: PKDrawing
    let drawingMode: Bool

    @State private var player: AVPlayer?
    @State private var observer: Any?
    @State private var playing = true
    @State private var color: UIColor = .systemRed
    @State private var canvasSize: CGSize = .zero

    var body: some View {
        GeometryReader { geo in
            let area = CGRect(x: 0, y: 110, width: geo.size.width, height: max(100, geo.size.height - 110 - (drawingMode ? 120 : 240)))
            let frame = fitted(in: area)
            ZStack(alignment: .topLeading) {
                Color.black
                if let player {
                    AttachPlayerView(player: player)
                        .frame(width: frame.width, height: frame.height)
                        .clipped()
                        .overlay {
                            if drawingMode {
                                DrawCanvas(drawing: $drawing, color: color)
                            } else if let d = edit.drawing {
                                Image(uiImage: d).resizable().allowsHitTesting(false)
                            }
                        }
                        .overlay {
                            if !playing && !drawingMode {
                                Image(systemName: "play.fill").font(.system(size: 30)).foregroundStyle(.white)
                                    .frame(width: 64, height: 64).glass(.light, in: Circle())
                                    .allowsHitTesting(false)
                            }
                        }
                        .contentShape(Rectangle())
                        .onTapGesture { if !drawingMode { togglePlay() } }
                        .offset(x: frame.minX, y: frame.minY)
                        .animation(Springs.ios, value: edit.aspect)
                } else {
                    ProgressView().tint(.white).frame(width: geo.size.width, height: geo.size.height)
                }
                if drawingMode { drawBar(frame: frame, width: geo.size.width, bottom: geo.size.height) }
            }
            .onAppear { canvasSize = frame.size }
            .onChange(of: frame.size) { _, s in canvasSize = s }
        }
        .task(id: item.id) { await load() }
        .onChange(of: isCurrent) { _, now in
            if now { player?.play(); playing = true } else { player?.pause(); playing = false }
        }
        .onChange(of: edit.start) { _, s in player?.seek(to: CMTime(seconds: s, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) }
        .onDisappear {
            player?.pause()
            if let observer { player?.removeTimeObserver(observer) }
            observer = nil
        }
    }

    /// Рамка кадра с учётом выбранного формата (обрезка по центру) внутри доступной области.
    private func fitted(in area: CGRect) -> CGRect {
        guard let info, info.size.width > 0, info.size.height > 0 else { return area }
        let ratio = edit.aspect ?? (info.size.width / info.size.height)
        var w = area.width, h = w / ratio
        if h > area.height { h = area.height; w = h * ratio }
        return CGRect(x: area.midX - w / 2, y: area.midY - h / 2, width: w, height: h)
    }

    private func drawBar(frame: CGRect, width: CGFloat, bottom: CGFloat) -> some View {
        VStack(spacing: 12) {
            HStack(spacing: 14) {
                ForEach(PhotoEditorView.colors.indices, id: \.self) { i in
                    let c = UIColor(PhotoEditorView.colors[i])
                    Circle().fill(Color(c)).frame(width: 26, height: 26)
                        .overlay(Circle().stroke(Color.white, lineWidth: color == c ? 3 : 1))
                        .onTapGesture { haptic(); color = c }
                }
            }
            HStack(spacing: 10) {
                Button { haptic(); drawing = PKDrawing(); edit.drawing = nil } label: {
                    Text("Очистить").font(Typo.chat(15, .semibold)).foregroundStyle(.white).padding(.horizontal, 16).frame(height: 40).glassCapsule(interactive: true)
                }
                Spacer()
                Button {
                    haptic()
                    // рисунок — прозрачный слой в размере кадра; при отправке ляжет поверх видео
                    edit.drawing = drawing.bounds.isEmpty ? nil : drawing.image(from: CGRect(origin: .zero, size: canvasSize), scale: UIScreen.main.scale)
                    NotificationCenter.default.post(name: .attachDrawDone, object: nil)
                } label: {
                    Text("Готово").font(Typo.chat(15, .semibold)).foregroundStyle(Pal.onAcc).padding(.horizontal, 20).frame(height: 40).background(Capsule().fill(Pal.acc))
                }
            }
        }
        .padding(.horizontal, 16)
        .frame(width: width)
        .offset(y: bottom - 120)
    }

    private func togglePlay() {
        guard let player else { return }
        haptic()
        if playing { player.pause() } else { player.play() }
        playing.toggle()
    }

    private func load() async {
        if info == nil {
            let asset: AVAsset?
            switch item {
            case .shot(let s): asset = AVURLAsset(url: s.url)
            case .asset(let a): asset = await Self.avAsset(a)
            }
            guard let asset else { return }
            guard let track = try? await asset.loadTracks(withMediaType: .video).first,
                  let natural = try? await track.load(.naturalSize),
                  let transform = try? await track.load(.preferredTransform),
                  let duration = try? await asset.load(.duration) else { return }
            let r = CGRect(origin: .zero, size: natural).applying(transform)
            info = VideoInfo(asset: asset, size: CGSize(width: abs(r.width), height: abs(r.height)), duration: max(0.1, duration.seconds))
        }
        guard let info, player == nil else { return }
        let p = AVPlayer(playerItem: AVPlayerItem(asset: info.asset))
        p.isMuted = false
        // играем по кругу внутри выбранного отрезка
        observer = p.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.05, preferredTimescale: 600), queue: .main) { t in
            let s = t.seconds
            playhead = s
            let end = edit.end ?? info.duration
            if s >= end - 0.03 || s < edit.start - 0.2 {
                p.seek(to: CMTime(seconds: edit.start, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
            }
        }
        player = p
        if edit.start > 0 { _ = await p.seek(to: CMTime(seconds: edit.start, preferredTimescale: 600)) }
        if isCurrent { p.play(); playing = true } else { playing = false }
    }

    static func avAsset(_ a: PHAsset) async -> AVAsset? {
        await withCheckedContinuation { c in
            let o = PHVideoRequestOptions()
            o.isNetworkAccessAllowed = true
            o.version = .current
            o.deliveryMode = .highQualityFormat
            PHImageManager.default().requestAVAsset(forVideo: a, options: o) { av, _, _ in c.resume(returning: av) }
        }
    }
}

extension Notification.Name {
    /// Рисунок на видео готов — предпросмотр выходит из режима рисования.
    static let attachDrawDone = Notification.Name("attachDrawDone")
}

/// Слой плеера, заполняющий рамку (обрезка по центру = выбранный формат кадра).
struct AttachPlayerView: UIViewRepresentable {
    let player: AVPlayer

    final class LayerView: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }

    func makeUIView(context: Context) -> LayerView {
        let v = LayerView()
        v.playerLayer.videoGravity = .resizeAspectFill
        v.playerLayer.player = player
        v.backgroundColor = .black
        return v
    }

    func updateUIView(_ v: LayerView, context: Context) {
        if v.playerLayer.player !== player { v.playerLayer.player = player }
    }
}

/// Холст для рисования поверх видео (PencilKit, прозрачный).
struct DrawCanvas: UIViewRepresentable {
    @Binding var drawing: PKDrawing
    let color: UIColor

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> PKCanvasView {
        let c = PKCanvasView()
        c.backgroundColor = .clear
        c.isOpaque = false
        c.drawingPolicy = .anyInput
        c.drawing = drawing
        c.tool = PKInkingTool(.marker, color: color, width: 12)
        c.delegate = context.coordinator
        return c
    }

    func updateUIView(_ c: PKCanvasView, context: Context) {
        context.coordinator.parent = self
        c.tool = PKInkingTool(.marker, color: color, width: 12)
        if c.drawing != drawing { c.drawing = drawing }
    }

    final class Coordinator: NSObject, PKCanvasViewDelegate {
        var parent: DrawCanvas
        init(_ parent: DrawCanvas) { self.parent = parent }
        func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
            if parent.drawing != canvasView.drawing { parent.drawing = canvasView.drawing }
        }
    }
}

/// Полоска кадров с ручками: обрезка видео по длине (как в Telegram).
struct TrimBar: View {
    let asset: AVAsset
    let duration: Double
    @Binding var start: Double
    @Binding var end: Double
    var playhead: Double

    @State private var frames: [UIImage] = []
    private let handle: CGFloat = 16
    private let minLength = 1.0

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width - handle * 2
            let x0 = handle + w * CGFloat(start / duration)
            let x1 = handle + w * CGFloat(end / duration)
            ZStack(alignment: .leading) {
                HStack(spacing: 0) {
                    ForEach(frames.indices, id: \.self) { i in
                        Image(uiImage: frames[i]).resizable().scaledToFill()
                            .frame(width: w / CGFloat(max(1, frames.count)), height: 44).clipped()
                    }
                }
                .frame(width: w, height: 44, alignment: .leading)
                .background(Color.white.opacity(0.1))
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .offset(x: handle)
                // затемнение вне отрезка
                Rectangle().fill(Color.black.opacity(0.6)).frame(width: max(0, x0 - handle), height: 44).offset(x: handle)
                Rectangle().fill(Color.black.opacity(0.6)).frame(width: max(0, handle + w - x1), height: 44).offset(x: x1)
                // рамка отрезка
                RoundedRectangle(cornerRadius: 8).stroke(Color.white, lineWidth: 3)
                    .frame(width: max(handle * 2, x1 - x0 + handle * 2), height: 48)
                    .offset(x: x0 - handle)
                    .allowsHitTesting(false)
                // бегунок
                Rectangle().fill(Color.white).frame(width: 2, height: 50)
                    .offset(x: handle + w * CGFloat(min(max(playhead, start), end) / duration) - 1)
                    .allowsHitTesting(false)
                grip(left: true).offset(x: x0 - handle)
                    .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("trim")).onChanged { v in
                        let t = Double((v.location.x - handle) / w) * duration
                        start = min(max(0, t), end - minLength)
                    })
                grip(left: false).offset(x: x1)
                    .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("trim")).onChanged { v in
                        let t = Double((v.location.x - handle) / w) * duration
                        end = max(min(duration, t), start + minLength)
                    })
            }
            .coordinateSpace(name: "trim")
        }
        .frame(height: 50)
        .overlay(alignment: .topTrailing) {
            Text(durationText(end - start)).font(Typo.chat(11, .semibold)).foregroundStyle(.white)
                .padding(.horizontal, 6).padding(.vertical, 2).background(Capsule().fill(Color.black.opacity(0.5)))
                .offset(y: -20)
        }
        .task { await loadFrames() }
    }

    private func grip(left: Bool) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 6).fill(Color.white)
            Image(systemName: left ? "chevron.compact.left" : "chevron.compact.right").font(.system(size: 14, weight: .bold)).foregroundStyle(.black)
        }
        .frame(width: handle, height: 48)
        .contentShape(Rectangle().inset(by: -12))
    }

    private func loadFrames() async {
        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: 160, height: 160)
        var out: [UIImage] = []
        let n = 8
        for i in 0..<n {
            let t = CMTime(seconds: duration * (Double(i) + 0.5) / Double(n), preferredTimescale: 600)
            if let cg = try? await gen.image(at: t).image { out.append(UIImage(cgImage: cg)) }
        }
        frames = out
    }
}

/// Стеклянный ползунок разрешения видео: 1080 / 720 / 480 / 360 / 240 и примерный размер файла.
struct ResolutionSlider: View {
    let steps: [CGFloat]
    @Binding var value: CGFloat
    let seconds: Double

    private var idx: Int { steps.firstIndex(of: value) ?? steps.lastIndex { $0 <= value } ?? 0 }
    private var megabytes: Int {
        let table: [CGFloat: Double] = [1080: 4_500_000, 720: 2_500_000, 480: 1_200_000, 360: 800_000, 240: 450_000]
        let bits = (table[steps[idx]] ?? 2_500_000) + 128_000
        return max(1, Int((bits * seconds / 8 / 1_000_000).rounded()))
    }

    var body: some View {
        VStack(spacing: 4) {
            HStack {
                Text("\(Int(steps[idx]))p").font(Typo.chat(13, .bold)).foregroundStyle(.white).monospacedDigit()
                Spacer()
                Text("≈ \(megabytes) МБ").font(Typo.chat(12, .medium)).foregroundStyle(.white.opacity(0.7)).monospacedDigit()
            }
            GeometryReader { geo in
                let n = max(1, steps.count - 1)
                let w = geo.size.width - 28
                let x = 14 + w * CGFloat(idx) / CGFloat(n)
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.18)).frame(height: 6).padding(.horizontal, 14)
                    Capsule().fill(Pal.acc).frame(width: max(0, x - 14), height: 6).offset(x: 14)
                    ForEach(steps.indices, id: \.self) { i in
                        Circle().fill(Color.white.opacity(i <= idx ? 0.9 : 0.4)).frame(width: 5, height: 5)
                            .offset(x: 14 + w * CGFloat(i) / CGFloat(n) - 2.5)
                    }
                    Circle().fill(Color.white.opacity(0.001))
                        .frame(width: 28, height: 28)
                        .glass(.light, in: Circle(), interactive: true)
                        .offset(x: x - 14)
                        .animation(Springs.bounce, value: idx)
                }
                .frame(height: 30)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                    let i = Int(((v.location.x - 14) / w * CGFloat(n)).rounded())
                    let c = min(max(0, i), steps.count - 1)
                    if steps[c] != value { haptic(); value = steps[c] }
                })
            }
            .frame(height: 30)
        }
        .padding(.horizontal, 12).padding(.vertical, 6)
        .glass(.light, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Разрешение видео \(Int(steps[idx]))p")
        .accessibilityAdjustableAction { dir in
            switch dir {
            case .increment: if idx < steps.count - 1 { value = steps[idx + 1] }
            case .decrement: if idx > 0 { value = steps[idx - 1] }
            @unknown default: break
            }
        }
    }
}

// MARK: - обрезка фото

/// Обрезка фото: рамка с ручками по углам, форматы (свободно, оригинал, 1:1, 4:3, 3:4, 16:9, 9:16), поворот на 90°.
struct CropEditor: View {
    let onDone: (UIImage?) -> Void
    @State private var image: UIImage
    /// рамка в долях картинки 0…1
    @State private var rect = CGRect(x: 0, y: 0, width: 1, height: 1)
    @State private var aspect: CGFloat?
    @State private var dragOrigin: CGRect?

    init(image: UIImage, onDone: @escaping (UIImage?) -> Void) {
        self.onDone = onDone
        _image = State(initialValue: CropEditor.normalized(image))
    }

    private static let presets: [(String, CGFloat?)] = [("Свободно", nil), ("Оригинал", -1), ("1:1", 1), ("4:3", 4.0 / 3.0), ("3:4", 3.0 / 4.0), ("16:9", 16.0 / 9.0), ("9:16", 9.0 / 16.0)]

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 0) {
                HStack {
                    Button("Отмена") { haptic(); onDone(nil) }.font(Typo.chat(16, .semibold)).foregroundStyle(.white)
                    Spacer()
                    Button { haptic(); rotate() } label: {
                        Image(systemName: "rotate.left").font(.system(size: 18, weight: .semibold)).foregroundStyle(.white).frame(width: 44, height: 44)
                    }
                    .glass(.light, in: Circle(), interactive: true)
                    .accessibilityLabel("Повернуть")
                    Spacer()
                    Button("Готово") { haptic(); onDone(crop()) }.font(Typo.chat(16, .bold)).foregroundStyle(Pal.acc)
                }
                .padding(.horizontal, 18).padding(.vertical, 8)
                GeometryReader { geo in
                    let fit = fitRect(in: geo.size)
                    let r = CGRect(x: fit.minX + rect.minX * fit.width, y: fit.minY + rect.minY * fit.height,
                                   width: rect.width * fit.width, height: rect.height * fit.height)
                    ZStack(alignment: .topLeading) {
                        Image(uiImage: image).resizable().frame(width: fit.width, height: fit.height).offset(x: fit.minX, y: fit.minY)
                        // затемнение вне рамки
                        Path { p in
                            p.addRect(CGRect(origin: .zero, size: geo.size))
                            p.addRect(r)
                        }
                        .fill(Color.black.opacity(0.55), style: FillStyle(eoFill: true))
                        .allowsHitTesting(false)
                        // сетка 3×3
                        Path { p in
                            for i in 1..<3 {
                                let x = r.minX + r.width * CGFloat(i) / 3, y = r.minY + r.height * CGFloat(i) / 3
                                p.move(to: CGPoint(x: x, y: r.minY)); p.addLine(to: CGPoint(x: x, y: r.maxY))
                                p.move(to: CGPoint(x: r.minX, y: y)); p.addLine(to: CGPoint(x: r.maxX, y: y))
                            }
                        }
                        .stroke(Color.white.opacity(0.45), lineWidth: 0.7)
                        .allowsHitTesting(false)
                        Rectangle().stroke(Color.white, lineWidth: 1.5).frame(width: r.width, height: r.height).offset(x: r.minX, y: r.minY)
                            .contentShape(Rectangle())
                            .gesture(DragGesture().onChanged { v in move(v.translation, fit: fit) }.onEnded { _ in dragOrigin = nil })
                        ForEach(0..<4, id: \.self) { c in
                            let p = CGPoint(x: c % 2 == 0 ? r.minX : r.maxX, y: c < 2 ? r.minY : r.maxY)
                            Circle().fill(Color.white).frame(width: 18, height: 18)
                                .frame(width: 44, height: 44).contentShape(Rectangle())
                                .position(p)
                                .gesture(DragGesture(coordinateSpace: .named("crop")).onChanged { v in corner(c, v.location, fit: fit) })
                        }
                    }
                    .coordinateSpace(name: "crop")
                }
                .padding(20)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(Self.presets.indices, id: \.self) { i in
                            let p = Self.presets[i]
                            let on = aspect == p.1
                            Button { haptic(); setAspect(p.1) } label: {
                                Text(p.0).font(Typo.chat(14, .semibold)).foregroundStyle(on ? Pal.onAcc : .white)
                                    .padding(.horizontal, 14).frame(height: 36)
                                    .background { if on { Capsule().fill(Pal.acc) } }
                                    .glassCapsule(interactive: true)
                            }
                            .buttonStyle(PressStyle())
                        }
                    }
                    .padding(.horizontal, 16)
                }
                .padding(.bottom, 14)
            }
        }
        .preferredColorScheme(.dark)
    }

    private var px: CGSize { CGSize(width: image.size.width * image.scale, height: image.size.height * image.scale) }

    private func fitRect(in size: CGSize) -> CGRect {
        let k = min(size.width / image.size.width, size.height / image.size.height)
        let w = image.size.width * k, h = image.size.height * k
        return CGRect(x: (size.width - w) / 2, y: (size.height - h) / 2, width: w, height: h)
    }

    /// Пропорции рамки в долях: ширина/высота в пикселях = aspect.
    private func normalizedRatio(_ a: CGFloat) -> CGFloat { a * px.height / px.width }

    private func setAspect(_ a: CGFloat?) {
        let real: CGFloat? = a == -1 ? px.width / px.height : a
        withAnimation(Springs.ios) {
            aspect = a
            guard let real else { return }
            let r = normalizedRatio(real) // ширина/высота в долях
            var w: CGFloat = 1, h = w / r
            if h > 1 { h = 1; w = r }
            rect = CGRect(x: (1 - w) / 2, y: (1 - h) / 2, width: w, height: h)
        }
    }

    private func move(_ t: CGSize, fit: CGRect) {
        if dragOrigin == nil { dragOrigin = rect }
        guard let o = dragOrigin else { return }
        let dx = t.width / fit.width, dy = t.height / fit.height
        rect.origin = CGPoint(x: min(max(0, o.minX + dx), 1 - o.width), y: min(max(0, o.minY + dy), 1 - o.height))
    }

    private func corner(_ c: Int, _ loc: CGPoint, fit: CGRect) {
        let p = CGPoint(x: min(max(0, (loc.x - fit.minX) / fit.width), 1), y: min(max(0, (loc.y - fit.minY) / fit.height), 1))
        // противоположный угол стоит на месте
        let fixed = CGPoint(x: c % 2 == 0 ? rect.maxX : rect.minX, y: c < 2 ? rect.maxY : rect.minY)
        var w = max(0.08, abs(p.x - fixed.x)), h = max(0.08, abs(p.y - fixed.y))
        if let a = aspect {
            let r = normalizedRatio(a == -1 ? px.width / px.height : a)
            h = w / r
            let maxH = c < 2 ? fixed.y : 1 - fixed.y
            if h > maxH { h = maxH; w = h * r }
        }
        let x = c % 2 == 0 ? fixed.x - w : fixed.x
        let y = c < 2 ? fixed.y - h : fixed.y
        rect = CGRect(x: max(0, x), y: max(0, y), width: min(w, 1 - max(0, x)), height: min(h, 1 - max(0, y)))
    }

    private func rotate() {
        let src = image
        let size = CGSize(width: src.size.height, height: src.size.width)
        let f = UIGraphicsImageRendererFormat()
        f.scale = src.scale
        image = UIGraphicsImageRenderer(size: size, format: f).image { ctx in
            ctx.cgContext.translateBy(x: 0, y: size.height)
            ctx.cgContext.rotate(by: -.pi / 2)
            src.draw(in: CGRect(origin: .zero, size: src.size))
        }
        rect = CGRect(x: 0, y: 0, width: 1, height: 1)
        if aspect != nil { setAspect(aspect) }
    }

    private func crop() -> UIImage? {
        guard let cg = image.cgImage else { return image }
        let r = CGRect(x: rect.minX * CGFloat(cg.width), y: rect.minY * CGFloat(cg.height),
                       width: rect.width * CGFloat(cg.width), height: rect.height * CGFloat(cg.height)).integral
        guard let out = cg.cropping(to: r) else { return image }
        return UIImage(cgImage: out, scale: image.scale, orientation: .up)
    }

    /// Картинка с ориентацией «вверх» (иначе обрезка по cgImage уехала бы для снимков с поворотом в EXIF).
    static func normalized(_ img: UIImage) -> UIImage {
        if img.imageOrientation == .up { return img }
        let f = UIGraphicsImageRendererFormat()
        f.scale = img.scale
        return UIGraphicsImageRenderer(size: img.size, format: f).image { _ in img.draw(in: CGRect(origin: .zero, size: img.size)) }
    }
}
