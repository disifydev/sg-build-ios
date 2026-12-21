import SwiftUI
import Photos
import PhotosUI
import AVFoundation
import VisionKit
import PDFKit
import UniformTypeIdentifiers

/// Кадр в сетке вложений: из Фотоплёнки или только что снятый камерой в приложении.
enum GalleryItem: Identifiable {
    case asset(PHAsset)
    case shot(LocalShot)

    var id: String {
        switch self {
        case .asset(let a): return a.localIdentifier
        case .shot(let s): return s.id
        }
    }
    var isVideo: Bool {
        switch self {
        case .asset(let a): return a.mediaType == .video
        case .shot(let s): return s.video
        }
    }
    var duration: TimeInterval {
        switch self {
        case .asset(let a): return a.duration
        case .shot(let s): return s.duration
        }
    }
}

/// Снятое камерой в приложении: файл во временной папке.
struct LocalShot {
    let id: String
    let url: URL
    let video: Bool
    let thumb: UIImage?
    let duration: TimeInterval
}

/// Альбом Фотоплёнки (переключается внутри приложения, без системного окна Apple).
struct GalleryAlbum: Identifiable, Hashable {
    let id: String
    let title: String
    let collection: PHAssetCollection?
}

/// Лист вложений как в Telegram: сетка с камерой первой клеткой, выбор кружочком (или проведением пальца),
/// тап по кадру — предпросмотр на весь экран с правками; альбомы внутри приложения; стеклянные вкладки поверх сетки.
struct AttachGallerySheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(Store.self) private var store
    /// готовые к отправке кадры, подпись и как отправить
    let onSend: ([PendingMedia.AlbumPart], String, AttachOptions) -> Void
    let onSystemPicker: () -> Void
    let onFiles: () -> Void
    let onScanned: (URL) -> Void
    let onInvoice: () -> Void
    let onTemplate: () -> Void
    var onPaid: () -> Void = {}
    /// отправить ещё раз файл, который уже лежит на сервере
    var onResend: (Attachment) -> Void = { _ in }

    enum Tab: String, CaseIterable { case gallery = "Галерея", file = "Файл", invoice = "Счёт", paid = "Оплатил", template = "Шаблон" }

    @State private var tab: Tab = .gallery
    @State private var status: PHAuthorizationStatus = PHPhotoLibrary.authorizationStatus(for: .readWrite)
    @State private var albums: [GalleryAlbum] = []
    @State private var album: GalleryAlbum?
    @State private var assets: [PHAsset] = []
    @State private var shots: [LocalShot] = []
    @State private var picked: [String] = []
    @State private var edited: [String: UIImage] = [:]
    @State private var videoEdits: [String: VideoEdit] = [:]
    @State private var caption = ""
    @State private var options = AttachOptions()
    @State private var busy = false
    @State private var scanning = false
    @State private var camera = false
    @State private var preview: PreviewTarget?
    // выбор проведением пальца по сетке
    @State private var dragStart: Int?
    @State private var dragAdd = true
    @State private var dragBase: [String] = []

    private static let sharedManager = PHCachingImageManager()
    private var manager: PHCachingImageManager { Self.sharedManager }

    private var items: [GalleryItem] { shots.map { .shot($0) } + assets.map { .asset($0) } }

    var body: some View {
        ZStack(alignment: .bottom) {
            VStack(spacing: 0) {
                Capsule().fill(CPal.text3.opacity(0.5)).frame(width: 36, height: 4.5).padding(.top, 8)
                header
                Group {
                    switch tab {
                    case .gallery: gallery
                    case .file: filesTab
                    default: Color.clear
                    }
                }
                .frame(maxHeight: .infinity)
            }
            // сетка уходит под стеклянную панель до самого низа — без пустоты под вкладками
            .ignoresSafeArea(.container, edges: .bottom)
            bottomBar
        }
        .presentationDetents([.fraction(0.64), .large])
        .presentationDragIndicator(.hidden)
        .presentationCornerRadius(38)
        .presentationBackground(.regularMaterial)
        .task { await prepare() }
        .fullScreenCover(item: $preview) { t in
            AttachPreview(items: t.items, start: t.start, onlyPicked: t.onlyPicked, manager: manager,
                          picked: $picked, edited: $edited, videoEdits: $videoEdits, caption: $caption, options: $options,
                          onSend: { id in
                              if picked.isEmpty, let id { picked = [id] }
                              preview = nil
                              // сначала закрывается предпросмотр, потом лист — иначе iOS путает анимации
                              Task {
                                  try? await Task.sleep(nanoseconds: 350_000_000)
                                  await send()
                              }
                          },
                          onClose: { preview = nil })
        }
        .fullScreenCover(isPresented: $camera) {
            CameraCapture { shot in
                camera = false
                guard let shot else { return }
                withAnimation(Springs.bounce) {
                    shots.insert(shot, at: 0)
                    if picked.count < 10 { picked.append(shot.id) }
                }
                // как в Telegram: снятое сразу открывается в предпросмотре
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                    preview = PreviewTarget(items: [.shot(shot)], start: 0, onlyPicked: true)
                }
            }
            .ignoresSafeArea()
        }
        .sheet(isPresented: $scanning) {
            DocumentScanner { url in
                scanning = false
                if let url { onScanned(url); dismiss() }
            }
            .ignoresSafeArea()
        }
    }

    struct PreviewTarget: Identifiable {
        let id = UUID()
        let items: [GalleryItem]
        let start: Int
        let onlyPicked: Bool
    }

    // MARK: шапка

    private var header: some View {
        HStack {
            Button { dismiss() } label: {
                Image(systemName: "xmark").font(.system(size: 15, weight: .semibold)).foregroundStyle(CPal.text)
                    .frame(width: 36, height: 36).contentShape(Circle())
            }
            .glass(.light, in: Circle(), interactive: true)
            .accessibilityLabel("Закрыть")
            Spacer()
            if tab == .gallery {
                Menu {
                    ForEach(albums) { a in
                        Button {
                            haptic()
                            album = a
                            Task { await load(a) }
                        } label: {
                            if album?.id == a.id { Label(a.title, systemImage: "checkmark") } else { Text(a.title) }
                        }
                    }
                    if status == .limited {
                        Divider()
                        Button { presentLimited() } label: { Label("Открыть доступ к другим фото", systemImage: "plus.circle") }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(album?.title ?? "Недавние").font(Typo.chat(16.5, .semibold)).lineLimit(1)
                        Image(systemName: "chevron.down").font(.system(size: 12, weight: .bold))
                    }
                    .foregroundStyle(CPal.text)
                }
            } else {
                Text("Файл").font(Typo.chat(16.5, .semibold)).foregroundStyle(CPal.text)
            }
            Spacer()
            if !picked.isEmpty {
                // как в Telegram: тап по счётчику — выбранное так, как уйдёт в чат
                Button {
                    haptic()
                    openPicked()
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "checkmark").font(.system(size: 11, weight: .heavy))
                        Text("\(picked.count)").font(Typo.chat(14, .bold)).monospacedDigit()
                    }
                    .foregroundStyle(Pal.onAcc)
                    .padding(.horizontal, 9).frame(height: 28)
                    .background(Capsule().fill(Pal.acc))
                }
                .buttonStyle(PressStyle())
                .transition(.scale.combined(with: .opacity))
                .accessibilityLabel("Выбрано \(picked.count). Посмотреть")
            } else {
                Color.clear.frame(width: 36, height: 36)
            }
        }
        .padding(.horizontal, 14).padding(.top, 6).padding(.bottom, 10)
        .animation(Springs.bounce, value: picked.count)
    }

    // MARK: галерея

    @ViewBuilder private var gallery: some View {
        switch status {
        case .authorized, .limited:
            GeometryReader { geo in
                let side = (geo.size.width - 4) / 3
                ScrollView {
                    LazyVGrid(columns: Array(repeating: GridItem(.fixed(side), spacing: 2), count: 3), spacing: 2) {
                        cameraCell(side)
                        ForEach(Array(items.enumerated()), id: \.element.id) { i, item in cell(item, index: i, side: side) }
                    }
                    .coordinateSpace(name: "grid")
                    .simultaneousGesture(swipeSelect(side: side))
                    .padding(.bottom, 110)
                }
                .scrollDismissesKeyboard(.interactively)
            }
        case .notDetermined:
            ProgressView().tint(CPal.text2).frame(maxWidth: .infinity, maxHeight: .infinity)
        default:
            VStack(spacing: 12) {
                Image(systemName: "photo.on.rectangle").font(.system(size: 34)).foregroundStyle(CPal.text3)
                Text("Нет доступа к фото").font(Typo.chat(16, .semibold)).foregroundStyle(CPal.text)
                Text("Разрешите доступ в Настройках или выберите фото системным окном.").font(Typo.chat(14)).foregroundStyle(CPal.text2)
                    .multilineTextAlignment(.center).padding(.horizontal, 30)
                HStack(spacing: 10) {
                    Button("Настройки") { PermissionsModel.openSettings() }
                        .font(Typo.chat(15, .semibold)).foregroundStyle(Pal.acc)
                        .padding(.horizontal, 16).frame(height: 40).glassCapsule(interactive: true)
                    Button("Выбрать фото") { onSystemPicker() }
                        .font(Typo.chat(15, .semibold)).foregroundStyle(Pal.onAcc)
                        .padding(.horizontal, 16).frame(height: 40).background(Capsule().fill(Pal.acc))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// Первая клетка — камера, как в Telegram: снять фото или видео прямо в приложении.
    private func cameraCell(_ side: CGFloat) -> some View {
        Button {
            haptic()
            if UIImagePickerController.isSourceTypeAvailable(.camera) { camera = true }
            else { store.show("Камера недоступна на этом устройстве", ok: false) }
        } label: {
            ZStack {
                Rectangle().fill(Color.black.opacity(0.82))
                VStack(spacing: 6) {
                    Image(systemName: "camera.fill").font(.system(size: 24, weight: .medium))
                    Text("Камера").font(Typo.chat(12, .semibold))
                }
                .foregroundStyle(.white)
            }
            .frame(width: side, height: side)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel("Снять фото или видео")
    }

    private func cell(_ item: GalleryItem, index: Int, side: CGFloat) -> some View {
        let n = picked.firstIndex(of: item.id).map { $0 + 1 }
        let changed = edited[item.id] != nil || !(videoEdits[item.id]?.isEmpty ?? true)
        return ZStack {
            thumb(item, side: side)
                .frame(width: side, height: side)
                .clipped()
                .allowsHitTesting(false)
            if n != nil { Color.white.opacity(0.14).allowsHitTesting(false) }
        }
        .frame(width: side, height: side)
        .contentShape(Rectangle())
        // тап по самому кадру — предпросмотр на весь экран (выбор — только кружочком)
        .onTapGesture {
            haptic()
            preview = PreviewTarget(items: items, start: index, onlyPicked: false)
        }
        .overlay(alignment: .topTrailing) {
            Button { toggle(item.id) } label: {
                ZStack {
                    if let n {
                        Circle().fill(Pal.acc)
                        Circle().stroke(Color.white, lineWidth: 1.6)
                        Text("\(n)").font(Typo.chat(13, .bold)).foregroundStyle(Pal.onAcc)
                    } else {
                        Circle().fill(Color.black.opacity(0.2))
                        Circle().stroke(Color.white, lineWidth: 1.6)
                    }
                }
                .frame(width: 24, height: 24)
                .padding(10)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .animation(Springs.bounce, value: n)
            .accessibilityLabel(n == nil ? "Выбрать" : "Снять выбор")
        }
        .overlay(alignment: .bottomLeading) {
            HStack(spacing: 4) {
                if changed { Image(systemName: "slider.horizontal.3").font(.system(size: 10, weight: .bold)) }
                if item.isVideo { Text(durationText(item.duration)).font(Typo.chat(11, .semibold)) }
            }
            .foregroundStyle(.white)
            .padding(.horizontal, changed || item.isVideo ? 5 : 0).padding(.vertical, 2)
            .background(Capsule().fill(Color.black.opacity(changed || item.isVideo ? 0.45 : 0)))
            .padding(6)
            .allowsHitTesting(false)
        }
    }

    @ViewBuilder private func thumb(_ item: GalleryItem, side: CGFloat) -> some View {
        switch item {
        case .asset(let a): AssetThumb(asset: a, manager: manager, override: edited[a.localIdentifier])
        case .shot(let s):
            ZStack {
                Rectangle().fill(CPal.input)
                if let img = edited[s.id] ?? s.thumb { Image(uiImage: img).resizable().scaledToFill() }
            }
        }
    }

    private func toggle(_ id: String) {
        haptic()
        withAnimation(Springs.bounce) {
            if let i = picked.firstIndex(of: id) { picked.remove(at: i) }
            else if picked.count < 10 { picked.append(id) }
            else { store.show("Можно выбрать до 10 файлов", ok: false) }
        }
    }

    /// Выбор проведением пальца по сетке (как в Telegram): начали вбок — отмечаем всё от первой клетки до текущей.
    private func swipeSelect(side: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 14, coordinateSpace: .named("grid"))
            .onChanged { v in
                let list = items
                func index(_ p: CGPoint) -> Int? {
                    let col = Int(p.x / (side + 2)), row = Int(p.y / (side + 2))
                    guard col >= 0, col < 3, row >= 0 else { return nil }
                    let i = row * 3 + col - 1 // клетка 0 — камера
                    return i >= 0 && i < list.count ? i : nil
                }
                if dragStart == nil {
                    // только движение вбок: вертикальное — это прокрутка
                    guard abs(v.translation.width) > abs(v.translation.height) * 1.4, let s = index(v.startLocation) else { return }
                    dragStart = s
                    dragBase = picked
                    dragAdd = !picked.contains(list[s].id)
                    haptic()
                }
                guard let s = dragStart, let c = index(v.location) else { return }
                var next = dragBase
                for i in min(s, c)...max(s, c) {
                    let id = list[i].id
                    if dragAdd { if !next.contains(id) && next.count < 10 { next.append(id) } }
                    else { next.removeAll { $0 == id } }
                }
                if next != picked {
                    haptic()
                    withAnimation(Springs.bounce) { picked = next }
                }
            }
            .onEnded { _ in dragStart = nil; dragBase = [] }
    }

    private func openPicked() {
        let list = items
        let chosen = picked.compactMap { id in list.first { $0.id == id } }
        guard !chosen.isEmpty else { return }
        preview = PreviewTarget(items: chosen, start: 0, onlyPicked: true)
    }

    // MARK: файл

    private var filesTab: some View {
        VStack(spacing: 0) {
            VStack(spacing: 0) {
                fileRow("photo.on.rectangle", "Выбрать из Галереи") { onSystemPicker() }
                Rectangle().fill(CPal.separator).frame(height: 0.5).padding(.leading, 52)
                fileRow("folder", "Выбрать из файлов") { onFiles() }
                if VNDocumentCameraViewController.isSupported {
                    Rectangle().fill(CPal.separator).frame(height: 0.5).padding(.leading, 52)
                    fileRow("doc.viewfinder", "Сканировать документ") { scanning = true }
                }
            }
            .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(CPal.elevated.opacity(0.8)))
            .padding(.horizontal, 14)
            let recent = recentFiles
            if recent.isEmpty { Spacer() } else {
                Text("Недавно отправленные").font(Typo.chat(13, .semibold)).foregroundStyle(CPal.text2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 28).padding(.top, 20).padding(.bottom, 8)
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(Array(recent.enumerated()), id: \.element) { i, a in
                            if i > 0 { Rectangle().fill(CPal.separator).frame(height: 0.5).padding(.leading, 52) }
                            fileRow("doc", a.name ?? "Файл") { onResend(a) }
                        }
                    }
                    .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(CPal.elevated.opacity(0.8)))
                    .padding(.horizontal, 14).padding(.bottom, 90)
                }
            }
        }
    }

    /// До восьми последних своих файлов из всех чатов, каждый по одному разу.
    private var recentFiles: [Attachment] {
        let sent = store.state.conversations.flatMap { c in
            c.messages.filter(\.isOut).flatMap { m in (m.attachments ?? []).filter { $0.kind == "file" && $0.mediaId != nil }.map { (m.at, $0) } }
        }
        .sorted { $0.0 > $1.0 }
        var seen = Set<String>()
        var out: [Attachment] = []
        for (_, a) in sent where seen.insert(a.name ?? a.url).inserted {
            out.append(a)
            if out.count == 8 { break }
        }
        return out
    }

    private func fileRow(_ icon: String, _ title: String, action: @escaping () -> Void) -> some View {
        Button { haptic(); action() } label: {
            HStack(spacing: 14) {
                Image(systemName: icon).font(.system(size: 18)).foregroundStyle(Pal.acc).frame(width: 24)
                Text(title).font(Typo.chat(16)).foregroundStyle(CPal.text).lineLimit(1).truncationMode(.middle)
                Spacer()
            }
            .padding(.horizontal, 14).frame(height: 50)
            .contentShape(Rectangle())
        }
        .buttonStyle(RowPressStyle())
    }

    // MARK: низ (плавает над сеткой)

    @ViewBuilder private var bottomBar: some View {
        if !picked.isEmpty && tab == .gallery {
            HStack(alignment: .bottom, spacing: 8) {
                TextField("", text: $caption, prompt: Text("Добавить подпись…").foregroundColor(CPal.text3), axis: .vertical)
                    .lineLimit(1...5)
                    .font(Typo.chat(16)).foregroundStyle(CPal.text)
                    .padding(.horizontal, 16).padding(.vertical, 11)
                    .frame(minHeight: 44)
                    .glass(.light, in: RoundedRectangle(cornerRadius: 22, style: .continuous), interactive: true)
                AttachSendButton(options: $options, busy: busy, count: picked.count) { Task { await send() } }
            }
            .padding(.horizontal, 14).padding(.bottom, 8)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        } else {
            HStack(spacing: 0) {
                ForEach(Tab.allCases, id: \.self) { t in
                    Button {
                        haptic()
                        switch t {
                        case .invoice: onInvoice()
                        case .paid: onPaid()
                        case .template: onTemplate()
                        default: withAnimation(Springs.ios) { tab = t }
                        }
                    } label: {
                        VStack(spacing: 3) {
                            Image(systemName: icon(t)).font(.system(size: 18, weight: .medium))
                            Text(t.rawValue).font(Typo.chat(10.5, .semibold))
                        }
                        .foregroundStyle(tab == t ? Pal.acc : CPal.text)
                        .frame(maxWidth: .infinity).frame(height: 54)
                        .background {
                            if tab == t { Capsule().fill(CPal.accentSoft).padding(.horizontal, 2).padding(.vertical, 4) }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(PressStyle())
                }
            }
            .padding(.horizontal, 6)
            .glass(.bar, in: Capsule(), interactive: true)
            .padding(.horizontal, 18).padding(.bottom, 8)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    private func icon(_ t: Tab) -> String {
        switch t {
        case .gallery: return "photo.fill.on.rectangle.fill"
        case .file: return "doc.fill"
        case .invoice: return "rublesign.circle.fill"
        case .paid: return "checkmark.circle.fill"
        case .template: return "bolt.fill"
        }
    }

    // MARK: данные

    private func prepare() async {
        if status == .notDetermined {
            status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        }
        guard status == .authorized || status == .limited else { return }
        albums = Self.fetchAlbums()
        let first = albums.first
        album = first
        await load(first)
    }

    /// Альбомы как в Telegram: Недавние, Избранное, Видео, Селфи, Скриншоты, Портреты, затем свои альбомы.
    private static func fetchAlbums() -> [GalleryAlbum] {
        var out: [GalleryAlbum] = []
        let smart: [(PHAssetCollectionSubtype, String)] = [
            (.smartAlbumUserLibrary, "Недавние"), (.smartAlbumFavorites, "Избранное"), (.smartAlbumVideos, "Видео"),
            (.smartAlbumSelfPortraits, "Селфи"), (.smartAlbumScreenshots, "Снимки экрана"), (.smartAlbumDepthEffect, "Портреты"),
            (.smartAlbumLivePhotos, "Live Photos"),
        ]
        for (sub, title) in smart {
            let r = PHAssetCollection.fetchAssetCollections(with: .smartAlbum, subtype: sub, options: nil)
            if let c = r.firstObject {
                // пустые альбомы не показываем (кроме «Недавних»)
                if sub != .smartAlbumUserLibrary && PHAsset.fetchAssets(in: c, options: nil).count == 0 { continue }
                out.append(GalleryAlbum(id: c.localIdentifier, title: title, collection: c))
            }
        }
        if out.first?.title != "Недавние" { out.insert(GalleryAlbum(id: "all", title: "Недавние", collection: nil), at: 0) }
        let user = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .albumRegular, options: nil)
        user.enumerateObjects { c, _, _ in
            if PHAsset.fetchAssets(in: c, options: nil).count > 0 {
                out.append(GalleryAlbum(id: c.localIdentifier, title: c.localizedTitle ?? "Альбом", collection: c))
            }
        }
        return out
    }

    private func load(_ a: GalleryAlbum?) async {
        let opts = PHFetchOptions()
        opts.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        opts.predicate = NSPredicate(format: "mediaType == %d OR mediaType == %d", PHAssetMediaType.image.rawValue, PHAssetMediaType.video.rawValue)
        opts.fetchLimit = 600
        let r: PHFetchResult<PHAsset> = a?.collection.map { PHAsset.fetchAssets(in: $0, options: opts) } ?? PHAsset.fetchAssets(with: opts)
        var list: [PHAsset] = []
        r.enumerateObjects { x, _, _ in list.append(x) }
        withAnimation(Springs.ios) { assets = list }
    }

    private func presentLimited() {
        guard let root = UIApplication.shared.connectedScenes.compactMap({ ($0 as? UIWindowScene)?.keyWindow?.rootViewController }).first else { return }
        var top = root
        while let p = top.presentedViewController { top = p }
        PHPhotoLibrary.shared().presentLimitedLibraryPicker(from: top) { _ in Task { await load(album) } }
    }

    /// Выбранные файлы → готовые к отправке части. «Без сжатия» — оригиналы; иначе фото ужимаются, видео — с правками.
    private func send() async {
        busy = true
        defer { busy = false }
        let list = items
        let chosen = picked.compactMap { id in list.first { $0.id == id } }
        var parts: [PendingMedia.AlbumPart] = []
        let stamp = Int(Date().timeIntervalSince1970)
        var lost = 0
        for (n, item) in chosen.enumerated() {
            if item.isVideo {
                let url: URL?
                switch item {
                case .asset(let a): url = await videoFile(a)
                case .shot(let s): url = s.url
                }
                guard let url else { lost += 1; continue }
                let preview = await MediaPrep.frame(url)
                let ext = url.pathExtension.lowercased()
                var edit = videoEdits[item.id] ?? VideoEdit()
                if options.hq && edit.shortSide == nil { edit.shortSide = 1080 }
                parts.append(.init(url: url, name: "video-\(stamp)-\(n).\(ext.isEmpty ? "mov" : ext)",
                                   mime: ext == "mp4" ? "video/mp4" : "video/quicktime", video: true, preview: preview,
                                   edit: options.asFiles || edit.isEmpty ? nil : edit))
            } else {
                // без сжатия и без правок — сам оригинал (HEIC/JPEG/PNG) файлом
                if options.asFiles, edited[item.id] == nil, case .asset(let a) = item, let raw = await imageRaw(a) {
                    let url = FileManager.default.temporaryDirectory.appendingPathComponent("send-\(String(UUID().uuidString.prefix(8))).\(raw.ext)")
                    if (try? raw.data.write(to: url)) != nil {
                        parts.append(.init(url: url, name: "photo-\(stamp)-\(n).\(raw.ext)", mime: raw.mime, video: false, preview: UIImage(data: raw.data)))
                    }
                    continue
                }
                var data: Data?
                if let e = edited[item.id] { data = e.jpegData(compressionQuality: 0.95) }
                else if case .asset(let a) = item { data = await imageRaw(a)?.data }
                else if case .shot(let s) = item { data = try? Data(contentsOf: s.url) }
                if let data, let prepared = await MediaPrep.photo(data, hq: options.hq || options.asFiles) {
                    let url = FileManager.default.temporaryDirectory.appendingPathComponent("send-\(String(UUID().uuidString.prefix(8))).jpg")
                    if (try? prepared.jpeg.write(to: url)) != nil {
                        parts.append(.init(url: url, name: "photo-\(stamp)-\(n).jpg", mime: "image/jpeg", video: false, preview: prepared.preview))
                    }
                }
            }
        }
        // молча не теряем: скажем, что видео не открылось (нет в iCloud, нет связи)
        if lost > 0 { store.show(lost == 1 ? "Одно видео не открылось — проверь, что оно скачано из iCloud" : "\(lost) видео не открылись — проверь, что они скачаны из iCloud", ok: false) }
        guard !parts.isEmpty else { return }
        haptic(.medium)
        onSend(parts, caption.trimmingCharacters(in: .whitespacesAndNewlines), options)
        dismiss()
    }

    private func imageRaw(_ a: PHAsset) async -> (data: Data, ext: String, mime: String)? {
        await withCheckedContinuation { c in
            let o = PHImageRequestOptions()
            o.isNetworkAccessAllowed = true
            o.deliveryMode = .highQualityFormat
            o.version = .current
            PHImageManager.default().requestImageDataAndOrientation(for: a, options: o) { d, uti, _, _ in
                guard let d else { c.resume(returning: nil); return }
                let type = uti.flatMap { UTType($0) }
                c.resume(returning: (d, type?.preferredFilenameExtension ?? "jpg", type?.preferredMIMEType ?? "image/jpeg"))
            }
        }
    }

    /// Видео из галереи файлом. Замедленное и отредактированное iOS отдаёт не файлом, а композицией (AVComposition) —
    /// раньше такие молча пропускались («часть видео не отправляется»); теперь их собирает в mp4 сама Фотоплёнка.
    private func videoFile(_ a: PHAsset) async -> URL? {
        if let u = await plainVideo(a) { return u }
        return await exportedVideo(a)
    }

    private func plainVideo(_ a: PHAsset) async -> URL? {
        await withCheckedContinuation { c in
            let o = PHVideoRequestOptions()
            o.isNetworkAccessAllowed = true
            o.version = .current
            o.deliveryMode = .highQualityFormat
            PHImageManager.default().requestAVAsset(forVideo: a, options: o) { av, _, _ in
                guard let u = (av as? AVURLAsset)?.url else { c.resume(returning: nil); return }
                let dest = FileManager.default.temporaryDirectory.appendingPathComponent("pick-\(String(UUID().uuidString.prefix(8))).\(u.pathExtension.isEmpty ? "mov" : u.pathExtension)")
                do { try FileManager.default.copyItem(at: u, to: dest); c.resume(returning: dest) } catch { c.resume(returning: nil) }
            }
        }
    }

    private func exportedVideo(_ a: PHAsset) async -> URL? {
        await withCheckedContinuation { c in
            let o = PHVideoRequestOptions()
            o.isNetworkAccessAllowed = true
            o.version = .current
            o.deliveryMode = .highQualityFormat
            PHImageManager.default().requestExportSession(forVideo: a, options: o, exportPreset: AVAssetExportPresetHighestQuality) { session, _ in
                guard let session else { c.resume(returning: nil); return }
                let dest = FileManager.default.temporaryDirectory.appendingPathComponent("pick-\(String(UUID().uuidString.prefix(8))).mp4")
                session.outputURL = dest
                session.outputFileType = .mp4
                session.shouldOptimizeForNetworkUse = true
                session.exportAsynchronously {
                    if session.status == .completed { c.resume(returning: dest) } else {
                        try? FileManager.default.removeItem(at: dest)
                        c.resume(returning: nil)
                    }
                }
            }
        }
    }
}

/// Кнопка «Отправить» с меню, как долгое нажатие в Telegram: без сжатия, высокое качество, без группировки.
struct AttachSendButton: View {
    @Binding var options: AttachOptions
    let busy: Bool
    let count: Int
    let action: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Menu {
                Button {
                    options.asFiles = true
                    action()
                } label: { Label("Отправить без сжатия (файлом)", systemImage: "doc") }
                Toggle(isOn: $options.hq) { Label("Высокое качество", systemImage: "sparkles") }
                if count > 1 {
                    Toggle(isOn: Binding(get: { !options.grouped }, set: { options.grouped = !$0 })) {
                        Label("Без группировки", systemImage: "square.stack.3d.down.right")
                    }
                }
            } label: {
                Image(systemName: options.hq || !options.grouped ? "slider.horizontal.3" : "ellipsis")
                    .font(.system(size: 16, weight: .semibold)).foregroundStyle(options.hq || !options.grouped ? Pal.acc : CPal.text)
                    .frame(width: 44, height: 44).contentShape(Circle())
            }
            .glass(.light, in: Circle(), interactive: true)
            .accessibilityLabel("Как отправить")
            Button(action: action) {
                ZStack {
                    if busy { ProgressView().tint(Pal.onAcc) } else {
                        Image(systemName: "arrow.up").font(.system(size: 18, weight: .bold)).foregroundStyle(Pal.onAcc)
                    }
                }
                .frame(width: 44, height: 44)
                .background(Circle().fill(Pal.acc))
            }
            .buttonStyle(PressStyle())
            .disabled(busy)
            .accessibilityLabel("Отправить")
        }
    }
}

/// Камера в приложении (первая клетка сетки): фото или видео до 10 минут.
struct CameraCapture: UIViewControllerRepresentable {
    let onDone: (LocalShot?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onDone: onDone) }

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let vc = UIImagePickerController()
        vc.sourceType = .camera
        vc.mediaTypes = [UTType.image.identifier, UTType.movie.identifier]
        vc.videoQuality = .typeHigh
        vc.videoMaximumDuration = 600
        vc.delegate = context.coordinator
        return vc
    }

    func updateUIViewController(_ vc: UIImagePickerController, context: Context) {}

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let onDone: (LocalShot?) -> Void
        init(onDone: @escaping (LocalShot?) -> Void) { self.onDone = onDone }

        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            let id = "shot-" + UUID().uuidString
            if let movie = info[.mediaURL] as? URL {
                let dest = FileManager.default.temporaryDirectory.appendingPathComponent("pick-\(String(UUID().uuidString.prefix(8))).\(movie.pathExtension.isEmpty ? "mov" : movie.pathExtension)")
                guard (try? FileManager.default.copyItem(at: movie, to: dest)) != nil else { onDone(nil); return }
                let asset = AVURLAsset(url: dest)
                let gen = AVAssetImageGenerator(asset: asset)
                gen.appliesPreferredTrackTransform = true
                gen.maximumSize = CGSize(width: 480, height: 480)
                let thumb = (try? gen.copyCGImage(at: .zero, actualTime: nil)).map { UIImage(cgImage: $0) }
                let seconds = CMTimeGetSeconds(asset.duration)
                onDone(LocalShot(id: id, url: dest, video: true, thumb: thumb, duration: seconds.isFinite ? seconds : 0))
            } else if let image = info[.originalImage] as? UIImage, let data = image.jpegData(compressionQuality: 0.95) {
                let dest = FileManager.default.temporaryDirectory.appendingPathComponent("shot-\(String(UUID().uuidString.prefix(8))).jpg")
                guard (try? data.write(to: dest)) != nil else { onDone(nil); return }
                onDone(LocalShot(id: id, url: dest, video: false, thumb: MediaPrep.downsample(data, maxPixel: 480), duration: 0))
            } else {
                onDone(nil)
            }
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { onDone(nil) }
    }
}

/// Миниатюра из галереи (или отредактированная версия).
struct AssetThumb: View {
    let asset: PHAsset
    let manager: PHCachingImageManager
    var override: UIImage?
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            Rectangle().fill(CPal.input)
            if let img = override ?? image {
                Image(uiImage: img).resizable().scaledToFill()
            }
        }
        .task(id: asset.localIdentifier) {
            let o = PHImageRequestOptions()
            o.deliveryMode = .opportunistic
            o.isNetworkAccessAllowed = true
            o.resizeMode = .fast
            manager.requestImage(for: asset, targetSize: CGSize(width: 360, height: 360), contentMode: .aspectFill, options: o) { img, _ in
                if let img { DispatchQueue.main.async { image = img } }
            }
        }
    }
}

/// Сканер документов (VisionKit) → PDF во временной папке.
struct DocumentScanner: UIViewControllerRepresentable {
    let onDone: (URL?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onDone: onDone) }

    func makeUIViewController(context: Context) -> VNDocumentCameraViewController {
        let vc = VNDocumentCameraViewController()
        vc.delegate = context.coordinator
        return vc
    }

    func updateUIViewController(_ vc: VNDocumentCameraViewController, context: Context) {}

    final class Coordinator: NSObject, VNDocumentCameraViewControllerDelegate {
        let onDone: (URL?) -> Void
        init(onDone: @escaping (URL?) -> Void) { self.onDone = onDone }

        func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFinishWith scan: VNDocumentCameraScan) {
            let pdf = PDFDocument()
            for i in 0..<scan.pageCount {
                if let page = PDFPage(image: scan.imageOfPage(at: i)) { pdf.insert(page, at: pdf.pageCount) }
            }
            let f = DateFormatter()
            f.dateFormat = "dd_MM"
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("Скан_документа_\(f.string(from: Date())).pdf")
            onDone(pdf.write(to: url) ? url : nil)
        }

        func documentCameraViewControllerDidCancel(_ controller: VNDocumentCameraViewController) { onDone(nil) }
        func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFailWithError error: Error) { onDone(nil) }
    }
}
