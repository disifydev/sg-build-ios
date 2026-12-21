import SwiftUI
import UIKit
import CoreImage
import CoreImage.CIFilterBuiltins

/// Встроенный редактор фото (эталон PhotoEditor.tsx): Кисть · Обвести · Замазать · Ластик,
/// 6 цветов, 3 толщины, «Отменить», «Очистить», «Готово». Рисуем в координатах картинки, экспорт — в UIImage.
struct PhotoEditorView: View {
    let image: UIImage
    let onDone: (UIImage?) -> Void

    enum Tool: String, CaseIterable { case brush = "Кисть", oval = "Обвести", blur = "Замазать", eraser = "Ластик"
        var icon: String {
            switch self {
            case .brush: return "scribble"
            case .oval: return "circle.dashed"
            case .blur: return "checkerboard.rectangle"
            case .eraser: return "eraser"
            }
        }
    }

    struct Stroke: Identifiable {
        let id = UUID()
        var tool: Tool
        var color: Color
        var width: CGFloat          // в долях ширины картинки
        var points: [CGPoint]       // нормализованные 0…1
    }

    static let colors: [Color] = [.white, Color(red: 1, green: 0.23, blue: 0.19), Color(red: 1, green: 0.8, blue: 0),
                                  Color(red: 0.2, green: 0.78, blue: 0.35), Color(red: 0, green: 0.48, blue: 1), .black]
    static let widths: [CGFloat] = [0.008, 0.016, 0.03]

    @State private var tool: Tool = .brush
    @State private var color: Color = PhotoEditorView.colors[1]
    @State private var widthIdx = 1
    @State private var strokes: [Stroke] = []
    @State private var current: Stroke?
    @State private var pixelated: UIImage?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 0) {
                topBar
                GeometryReader { geo in
                    let fit = fitRect(in: geo.size)
                    ZStack(alignment: .topLeading) {
                        canvas(size: fit.size)
                            .frame(width: fit.width, height: fit.height)
                            .offset(x: fit.minX, y: fit.minY)
                    }
                    .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                        let p = CGPoint(x: (v.location.x - fit.minX) / fit.width, y: (v.location.y - fit.minY) / fit.height)
                        if current == nil {
                            current = Stroke(tool: tool, color: color, width: Self.widths[widthIdx], points: [p])
                        } else {
                            current?.points.append(p)
                        }
                    }.onEnded { _ in
                        if let c = current, c.points.count > 0 { strokes.append(c) }
                        current = nil
                    })
                }
                .padding(.vertical, 8)
                bottomBar
            }
        }
        .preferredColorScheme(.dark)
        .task { pixelated = Self.pixelate(image) }
    }

    // MARK: холст

    private func canvas(size: CGSize) -> some View {
        ZStack {
            Image(uiImage: image).resizable().scaledToFill()
            Canvas { ctx, sz in
                for s in strokes + (current.map { [$0] } ?? []) { draw(s, in: &ctx, size: sz) }
            }
        }
        .frame(width: size.width, height: size.height)
        .clipped()
    }

    private func draw(_ s: Stroke, in ctx: inout GraphicsContext, size: CGSize) {
        let pts = s.points.map { CGPoint(x: $0.x * size.width, y: $0.y * size.height) }
        let lw = max(2, s.width * size.width)
        switch s.tool {
        case .brush:
            ctx.stroke(path(pts), with: .color(s.color), style: StrokeStyle(lineWidth: lw, lineCap: .round, lineJoin: .round))
        case .oval:
            guard let a = pts.first, let b = pts.last else { return }
            let r = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))
            ctx.stroke(Path(ellipseIn: r), with: .color(s.color), style: StrokeStyle(lineWidth: lw, lineCap: .round))
        case .blur:
            guard let px = pixelated else { return }
            var c = ctx
            c.clip(to: path(pts).strokedPath(StrokeStyle(lineWidth: lw * 3.2, lineCap: .round, lineJoin: .round)))
            c.draw(Image(uiImage: px).resizable(), in: CGRect(origin: .zero, size: size))
        case .eraser:
            // ластик стирает всё нарисованное под собой, оставляя исходное фото
            var c = ctx
            c.clip(to: path(pts).strokedPath(StrokeStyle(lineWidth: lw * 2.4, lineCap: .round, lineJoin: .round)))
            c.draw(Image(uiImage: image).resizable(), in: CGRect(origin: .zero, size: size))
        }
    }

    private func path(_ pts: [CGPoint]) -> Path {
        var p = Path()
        guard let f = pts.first else { return p }
        p.move(to: f)
        if pts.count == 1 { p.addLine(to: CGPoint(x: f.x + 0.1, y: f.y)) }
        for q in pts.dropFirst() { p.addLine(to: q) }
        return p
    }

    private func fitRect(in box: CGSize) -> CGRect {
        let iw = max(1, image.size.width), ih = max(1, image.size.height)
        let k = min(box.width / iw, box.height / ih)
        let w = iw * k, h = ih * k
        return CGRect(x: (box.width - w) / 2, y: (box.height - h) / 2, width: w, height: h)
    }

    // MARK: панели

    private var topBar: some View {
        HStack(spacing: 10) {
            Button("Отмена") { onDone(nil) }
                .font(Typo.chat(16, .medium)).foregroundStyle(.white)
                .padding(.horizontal, 14).frame(height: 40).glassCapsule(interactive: true)
            Spacer()
            Button { haptic(); _ = strokes.popLast() } label: {
                Image(systemName: "arrow.uturn.backward").font(.system(size: 16, weight: .semibold)).foregroundStyle(.white)
                    .frame(width: 40, height: 40)
            }
            .glass(.light, in: Circle(), interactive: true)
            .disabled(strokes.isEmpty).opacity(strokes.isEmpty ? 0.45 : 1)
            .accessibilityLabel("Отменить")
            Button("Очистить") { haptic(); strokes.removeAll() }
                .font(Typo.chat(15, .medium)).foregroundStyle(.white)
                .padding(.horizontal, 12).frame(height: 40).glassCapsule(interactive: true)
                .disabled(strokes.isEmpty).opacity(strokes.isEmpty ? 0.45 : 1)
            Button("Готово") { haptic(); onDone(strokes.isEmpty ? image : render()) }
                .font(Typo.chat(16, .semibold)).foregroundStyle(.white)
                .padding(.horizontal, 16).frame(height: 40)
                .background(Capsule().fill(Pal.acc))
        }
        .padding(.horizontal, 14).padding(.top, 6)
    }

    private var bottomBar: some View {
        VStack(spacing: 12) {
            if tool == .brush || tool == .oval {
                HStack(spacing: 14) {
                    ForEach(Array(Self.colors.enumerated()), id: \.offset) { _, c in
                        Button { haptic(); color = c } label: {
                            Circle().fill(c).frame(width: 26, height: 26)
                                .overlay(Circle().stroke(.white.opacity(0.35), lineWidth: 1))
                                .padding(3)
                                .overlay(Circle().stroke(.white, lineWidth: color == c ? 2.5 : 0))
                        }
                        .accessibilityLabel("Цвет")
                    }
                }
            }
            HStack(spacing: 18) {
                ForEach(0..<Self.widths.count, id: \.self) { i in
                    Button { haptic(); widthIdx = i } label: {
                        Circle().fill(.white).frame(width: 6 + CGFloat(i) * 6, height: 6 + CGFloat(i) * 6)
                            .frame(width: 36, height: 36)
                            .background(Circle().fill(.white.opacity(widthIdx == i ? 0.22 : 0)))
                    }
                    .accessibilityLabel(["Тонкая", "Средняя", "Толстая"][i])
                }
            }
            HStack(spacing: 4) {
                ForEach(Tool.allCases, id: \.self) { t in
                    Button { haptic(); withAnimation(Springs.snappy) { tool = t } } label: {
                        VStack(spacing: 3) {
                            Image(systemName: t.icon).font(.system(size: 18, weight: .semibold))
                            Text(t.rawValue).font(Typo.chat(11.5, .medium))
                        }
                        .foregroundStyle(tool == t ? Pal.ink : .white)
                        .frame(maxWidth: .infinity).frame(height: 52)
                        .background(Capsule().fill(tool == t ? Color.white : .clear))
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(4)
            .glassCapsule()
            .padding(.horizontal, 14)
        }
        .padding(.bottom, 8)
    }

    // MARK: экспорт

    private func render() -> UIImage {
        let size = image.size
        let fmt = UIGraphicsImageRendererFormat()
        fmt.scale = 1
        let img = UIGraphicsImageRenderer(size: size, format: fmt).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
        let r = ImageRenderer(content: Canvas { ctx, sz in
            for s in strokes { draw(s, in: &ctx, size: sz) }
        }.frame(width: size.width, height: size.height))
        r.scale = 1
        guard let overlay = r.uiImage else { return img }
        return UIGraphicsImageRenderer(size: size, format: fmt).image { _ in
            img.draw(in: CGRect(origin: .zero, size: size))
            overlay.draw(in: CGRect(origin: .zero, size: size))
        }
    }

    static func pixelate(_ src: UIImage) -> UIImage? {
        let k = 900 / max(src.size.width, src.size.height, 1)
        let small = CGSize(width: src.size.width * min(1, k), height: src.size.height * min(1, k))
        let fmt = UIGraphicsImageRendererFormat(); fmt.scale = 1
        let down = UIGraphicsImageRenderer(size: small, format: fmt).image { _ in src.draw(in: CGRect(origin: .zero, size: small)) }
        guard let ci = CIImage(image: down) else { return nil }
        let f = CIFilter.pixellate()
        f.inputImage = ci.clampedToExtent()
        f.scale = Float(max(small.width, small.height) / 28)
        f.center = .zero
        let ctx = CIContext()
        guard let out = f.outputImage?.cropped(to: ci.extent), let cg = ctx.createCGImage(out, from: ci.extent) else { return nil }
        return UIImage(cgImage: cg)
    }
}
