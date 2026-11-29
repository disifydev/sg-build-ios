import SwiftUI
import PDFKit
import UniformTypeIdentifiers
import UIKit

extension Attachment: Identifiable {
    var id: String { url }
}

/// PDF внутри приложения в стиле Sguardo (эталон DocumentViewer.tsx): листание, масштаб щипком и двойным тапом,
/// счётчик страниц, «Поделиться» и «Сохранить» (в Файлы). Без выкидывания в системный просмотр.
struct DocumentViewer: View {
    let attachment: Attachment
    @Environment(\.dismiss) private var dismiss
    @State private var doc: PDFDocument?
    @State private var fileURL: URL?
    @State private var failed = false
    @State private var page = 1
    @State private var pages = 0
    @State private var share = false
    @State private var save = false

    var body: some View {
        ZStack(alignment: .top) {
            CPal.chatBg.ignoresSafeArea()
            if let doc {
                PDFKitView(document: doc, page: $page)
                    .ignoresSafeArea(edges: .bottom)
            } else if failed {
                VStack(spacing: 10) {
                    Image(systemName: "doc.badge.exclamationmark").font(.system(size: 34)).foregroundStyle(CPal.text3)
                    Text("Не удалось открыть документ").font(Typo.chat(15, .medium)).foregroundStyle(CPal.text2)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ProgressView().tint(CPal.text2).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            // шапка: три капсулы, как в чате
            ZStack {
                HStack {
                    Button { dismiss() } label: {
                        Image(systemName: "xmark").font(.system(size: 16, weight: .semibold)).foregroundStyle(CPal.text)
                            .frame(width: 44, height: 44).contentShape(Circle())
                    }
                    .glass(.light, in: Circle(), interactive: true)
                    .accessibilityLabel("Закрыть документ")
                    Spacer()
                    Button { share = true } label: {
                        Image(systemName: "square.and.arrow.up").font(.system(size: 16, weight: .semibold)).foregroundStyle(CPal.text)
                            .frame(width: 44, height: 44).contentShape(Circle())
                    }
                    .glass(.light, in: Circle(), interactive: true)
                    .disabled(fileURL == nil)
                    .accessibilityLabel("Поделиться документом")
                }
                VStack(spacing: 1) {
                    Text(attachment.name ?? "Документ").font(Typo.chat(14.5, .semibold)).foregroundStyle(CPal.text).lineLimit(1)
                    if pages > 0 {
                        Text("Страница \(page) из \(pages)").font(Typo.chat(11.5)).foregroundStyle(CPal.text2).monospacedDigit()
                    }
                }
                .padding(.horizontal, 16).frame(maxWidth: 220).frame(height: 44)
                .glassCapsule()
                .padding(.horizontal, 60)
            }
            .padding(.horizontal, 14).padding(.top, 6)
        }
        .overlay(alignment: .bottom) {
            if fileURL != nil {
                Button { save = true } label: {
                    Label("Сохранить в Файлы", systemImage: "arrow.down.doc")
                        .font(Typo.chat(15, .semibold)).foregroundStyle(Pal.acc)
                        .padding(.horizontal, 18).frame(height: 44)
                        .contentShape(Capsule())
                }
                .glassCapsule(interactive: true)
                .padding(.bottom, 12)
            }
        }
        .sheet(isPresented: $share) { if let fileURL { ShareSheet(items: [fileURL]) } }
        .fileExporter(isPresented: $save, item: fileURL.map { PDFExport(url: $0) }, contentTypes: [.pdf],
                      defaultFilename: attachment.name ?? "Документ.pdf") { _ in }
        .task { await load() }
    }

    private func load() async {
        guard let url = API.media(attachment.url) else { failed = true; return }
        do {
            let data = try await API.download(url)
            guard let d = PDFDocument(data: data) else { failed = true; return }
            let name = (attachment.name ?? "document.pdf").replacingOccurrences(of: "/", with: "_")
            let dest = FileManager.default.temporaryDirectory.appendingPathComponent(String(UUID().uuidString.prefix(6)) + "-" + (name.hasSuffix(".pdf") ? name : name + ".pdf"))
            try? data.write(to: dest)
            fileURL = dest
            pages = d.pageCount
            withAnimation(.easeOut(duration: 0.2)) { doc = d }
        } catch {
            failed = true
        }
    }
}

/// Файл для «Сохранить в Файлы».
struct PDFExport: Transferable {
    let url: URL
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .pdf) { SentTransferredFile($0.url) }
    }
}

/// PDFView: непрерывная лента страниц, авто-масштаб по ширине, щипок и двойной тап — зум.
struct PDFKitView: UIViewRepresentable {
    let document: PDFDocument
    @Binding var page: Int

    func makeCoordinator() -> Coordinator { Coordinator(page: $page) }

    func makeUIView(context: Context) -> PDFView {
        let v = PDFView()
        v.document = document
        v.autoScales = true
        v.displayMode = .singlePageContinuous
        v.displayDirection = .vertical
        v.backgroundColor = .clear
        v.pageShadowsEnabled = true
        v.minScaleFactor = v.scaleFactorForSizeToFit * 0.9
        v.maxScaleFactor = 5
        // поля под шапку и кнопку «Сохранить»
        v.documentView?.superview?.layoutMargins = UIEdgeInsets(top: 70, left: 0, bottom: 70, right: 0)
        if let sv = v.subviews.compactMap({ $0 as? UIScrollView }).first {
            sv.contentInset = UIEdgeInsets(top: 64, left: 0, bottom: 72, right: 0)
        }
        NotificationCenter.default.addObserver(context.coordinator, selector: #selector(Coordinator.changed(_:)), name: .PDFViewPageChanged, object: v)
        return v
    }

    func updateUIView(_ v: PDFView, context: Context) {}

    final class Coordinator: NSObject {
        var page: Binding<Int>
        init(page: Binding<Int>) { self.page = page }
        @objc func changed(_ n: Notification) {
            guard let v = n.object as? PDFView, let p = v.currentPage, let d = v.document else { return }
            page.wrappedValue = d.index(for: p) + 1
        }
    }
}
