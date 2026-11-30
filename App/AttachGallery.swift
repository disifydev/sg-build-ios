import SwiftUI
import Photos
import PhotosUI
import AVFoundation
import VisionKit
import PDFKit

/// Лист вложений как в эталоне (AttachmentSheet.tsx): «Недавние ▾», сетка 3 в ряд с номерами выбора 1, 2, 3,
/// «Правка» на выбранных фото, подпись «Добавить подпись…» и отправка; иначе — вкладки Галерея · Файл · Счёт · Шаблон.
struct AttachGallerySheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(Store.self) private var store
    /// готовые к отправке кадры (сжатые) и подпись
    let onSend: ([PendingMedia.AlbumPart], String) -> Void
    let onSystemPicker: () -> Void
    let onFiles: () -> Void
    let onScanned: (URL) -> Void
    let onInvoice: () -> Void
    let onTemplate: () -> Void

    enum Tab: String, CaseIterable { case gallery = "Галерея", file = "Файл", invoice = "Счёт", template = "Шаблон" }

    @State private var tab: Tab = .gallery
    @State private var status: PHAuthorizationStatus = PHPhotoLibrary.authorizationStatus(for: .readWrite)
    @State private var assets: [PHAsset] = []
    @State private var picked: [String] = []
    @State private var edited: [String: UIImage] = [:]
    @State private var caption = ""
    @State private var busy = false
    @State private var editingAsset: PHAsset?
    @State private var editTarget: EditTarget?
    @State private var scanning = false

    private static let sharedManager = PHCachingImageManager()
    private var manager: PHCachingImageManager { Self.sharedManager }

    var body: some View {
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
            bottomBar
        }
        .presentationDetents([.fraction(0.64), .large])
        .presentationDragIndicator(.hidden)
        .presentationCornerRadius(38)
        .presentationBackground(.regularMaterial)
        .task { await prepare() }
        .fullScreenCover(item: $editTarget) { t in
            PhotoEditorView(image: t.image) { result in
                if let a = editingAsset, let result {
                    edited[a.localIdentifier] = result
                    if !picked.contains(a.localIdentifier) { picked.append(a.localIdentifier) }
                }
                editTarget = nil
                editingAsset = nil
            }
        }
        .sheet(isPresented: $scanning) {
            DocumentScanner { url in
                scanning = false
                if let url { onScanned(url); dismiss() }
            }
            .ignoresSafeArea()
        }
    }

    struct EditTarget: Identifiable { let id = UUID(); let image: UIImage }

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
            Menu {
                Button { onSystemPicker() } label: { Label("Все фото и видео…", systemImage: "photo.on.rectangle.angled") }
                if status == .limited {
                    Button { presentLimited() } label: { Label("Открыть доступ к другим фото", systemImage: "plus.circle") }
                }
            } label: {
                HStack(spacing: 4) {
                    Text(tab == .file ? "Файл" : "Недавние").font(Typo.chat(16.5, .semibold))
                    Image(systemName: "chevron.down").font(.system(size: 12, weight: .bold))
                }
                .foregroundStyle(CPal.text)
            }
            Spacer()
            if !picked.isEmpty {
                Text("\(picked.count)").font(Typo.chat(14, .bold)).foregroundStyle(Pal.onAcc).monospacedDigit()
                    .frame(minWidth: 26, minHeight: 26).padding(.horizontal, 4)
                    .background(Capsule().fill(Pal.acc))
                    .transition(.scale.combined(with: .opacity))
                    .frame(width: 36)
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
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: 3), spacing: 2) {
                    ForEach(assets, id: \.localIdentifier) { a in cell(a) }
                }
                .padding(.bottom, 90)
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

    private func cell(_ a: PHAsset) -> some View {
        let n = picked.firstIndex(of: a.localIdentifier).map { $0 + 1 }
        return Color.clear
            .aspectRatio(1, contentMode: .fit)
            .overlay { AssetThumb(asset: a, manager: manager, override: edited[a.localIdentifier]).allowsHitTesting(false) }
            .clipped()
            .overlay { if n != nil { Color.white.opacity(0.12) } }
            .overlay(alignment: .topTrailing) {
                ZStack {
                    if let n {
                        Circle().fill(Pal.acc)
                        Text("\(n)").font(Typo.chat(13, .bold)).foregroundStyle(Pal.onAcc)
                    } else {
                        Circle().fill(Color.black.opacity(0.18))
                        Circle().stroke(Color.white, lineWidth: 1.6)
                    }
                }
                .frame(width: 24, height: 24)
                .padding(6)
                .animation(Springs.bounce, value: n)
            }
            .overlay(alignment: .bottomLeading) {
                if a.mediaType == .video {
                    Text(durationText(a.duration)).font(Typo.chat(11, .semibold)).foregroundStyle(.white)
                        .padding(.horizontal, 5).padding(.vertical, 2)
                        .background(Capsule().fill(Color.black.opacity(0.45)))
                        .padding(6)
                } else if n != nil {
                    Button {
                        haptic()
                        openEditor(a)
                    } label: {
                        Text(edited[a.localIdentifier] != nil ? "Изм." : "Правка").font(Typo.chat(11, .semibold)).foregroundStyle(.white)
                            .padding(.horizontal, 7).frame(height: 22)
                            .background(Capsule().fill(Color.black.opacity(0.5)))
                    }
                    .padding(6)
                    .accessibilityLabel("Редактировать фото")
                }
            }
            .contentShape(Rectangle())
            .onTapGesture {
                haptic()
                withAnimation(Springs.bounce) {
                    if let i = picked.firstIndex(of: a.localIdentifier) { picked.remove(at: i) }
                    else if picked.count < 10 { picked.append(a.localIdentifier) }
                }
            }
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
            Spacer()
        }
    }

    private func fileRow(_ icon: String, _ title: String, action: @escaping () -> Void) -> some View {
        Button { haptic(); action() } label: {
            HStack(spacing: 14) {
                Image(systemName: icon).font(.system(size: 18)).foregroundStyle(Pal.acc).frame(width: 24)
                Text(title).font(Typo.chat(16)).foregroundStyle(CPal.text)
                Spacer()
            }
            .padding(.horizontal, 14).frame(height: 50)
            .contentShape(Rectangle())
        }
        .buttonStyle(RowPressStyle())
    }

    // MARK: низ

    @ViewBuilder private var bottomBar: some View {
        if !picked.isEmpty && tab == .gallery {
            HStack(alignment: .bottom, spacing: 8) {
                TextField("", text: $caption, prompt: Text("Добавить подпись…").foregroundColor(CPal.text3), axis: .vertical)
                    .lineLimit(1...5)
                    .font(Typo.chat(16)).foregroundStyle(CPal.text)
                    .padding(.horizontal, 16).padding(.vertical, 11)
                    .frame(minHeight: 44)
                    .glass(.light, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                Button { Task { await send() } } label: {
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
            .padding(.horizontal, 14).padding(.bottom, 10)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        } else {
            HStack(spacing: 0) {
                ForEach(Tab.allCases, id: \.self) { t in
                    Button {
                        haptic()
                        switch t {
                        case .invoice: onInvoice()
                        case .template: onTemplate()
                        default: withAnimation(Springs.ios) { tab = t }
                        }
                    } label: {
                        VStack(spacing: 3) {
                            Image(systemName: icon(t)).font(.system(size: 18, weight: .medium))
                            Text(t.rawValue).font(Typo.chat(10.5, .semibold))
                        }
                        .foregroundStyle(tab == t ? Pal.acc : CPal.text2)
                        .frame(maxWidth: .infinity).frame(height: 54)
                        .background(Capsule().fill(tab == t ? CPal.accentSoft : .clear).padding(.horizontal, 4))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(PressStyle())
                }
            }
            .padding(.horizontal, 6)
            .glassCapsule()
            .padding(.horizontal, 14).padding(.bottom, 10)
        }
    }

    private func icon(_ t: Tab) -> String {
        switch t {
        case .gallery: return "photo.fill.on.rectangle.fill"
        case .file: return "doc.fill"
        case .invoice: return "rublesign.circle.fill"
        case .template: return "bolt.fill"
        }
    }

    // MARK: данные

    private func prepare() async {
        if status == .notDetermined {
            status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        }
        guard status == .authorized || status == .limited else { return }
        let opts = PHFetchOptions()
        opts.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        opts.predicate = NSPredicate(format: "mediaType == %d OR mediaType == %d", PHAssetMediaType.image.rawValue, PHAssetMediaType.video.rawValue)
        opts.fetchLimit = 300
        let r = PHAsset.fetchAssets(with: opts)
        var list: [PHAsset] = []
        r.enumerateObjects { a, _, _ in list.append(a) }
        assets = list
    }

    private func presentLimited() {
        guard let root = UIApplication.shared.connectedScenes.compactMap({ ($0 as? UIWindowScene)?.keyWindow?.rootViewController }).first else { return }
        var top = root
        while let p = top.presentedViewController { top = p }
        PHPhotoLibrary.shared().presentLimitedLibraryPicker(from: top) { _ in Task { await prepare() } }
    }

    private func openEditor(_ a: PHAsset) {
        if let e = edited[a.localIdentifier] { editingAsset = a; editTarget = EditTarget(image: e); return }
        let o = PHImageRequestOptions()
        o.isNetworkAccessAllowed = true
        o.deliveryMode = .highQualityFormat
        manager.requestImage(for: a, targetSize: CGSize(width: 2560, height: 2560), contentMode: .aspectFit, options: o) { img, info in
            let degraded = (info?[PHImageResultIsDegradedKey] as? Bool) ?? false
            guard let img, !degraded else { return }
            DispatchQueue.main.async { editingAsset = a; editTarget = EditTarget(image: img) }
        }
    }

    private func send() async {
        busy = true
        defer { busy = false }
        let chosen = picked.compactMap { id in assets.first { $0.localIdentifier == id } }
        var parts: [PendingMedia.AlbumPart] = []
        let stamp = Int(Date().timeIntervalSince1970)
        var lost = 0
        for (n, a) in chosen.enumerated() {
            if a.mediaType == .video {
                if let url = await videoFile(a) {
                    let preview = await MediaPrep.frame(url)
                    let ext = url.pathExtension.lowercased()
                    parts.append(.init(url: url, name: "video-\(stamp)-\(n).\(ext.isEmpty ? "mov" : ext)",
                                       mime: ext == "mp4" ? "video/mp4" : "video/quicktime", video: true, preview: preview))
                } else {
                    lost += 1
                }
            } else {
                var data: Data?
                if let e = edited[a.localIdentifier] { data = e.jpegData(compressionQuality: 0.92) } else { data = await imageData(a) }
                if let data, let prepared = await MediaPrep.photo(data) {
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
        onSend(parts, caption.trimmingCharacters(in: .whitespacesAndNewlines))
        dismiss()
    }

    private func imageData(_ a: PHAsset) async -> Data? {
        await withCheckedContinuation { c in
            let o = PHImageRequestOptions()
            o.isNetworkAccessAllowed = true
            o.deliveryMode = .highQualityFormat
            o.version = .current
            PHImageManager.default().requestImageDataAndOrientation(for: a, options: o) { d, _, _, _ in c.resume(returning: d) }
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
