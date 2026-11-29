import AppKit
import WebKit

/// Crea el PDF final (A4) a partir de partes: páginas generadas desde HTML y
/// PDFs anexados (camera reports de ZoeLog, etc.).
///
/// Cada parte HTML se renderiza en un WKWebView fuera de pantalla; se calcula
/// dónde cortar cada hoja sin partir un clip ni una fila, se captura cada
/// trozo con `createPDF` y se coloca en una hoja A4. Los PDFs anexados se
/// escalan para caber en la hoja.
@MainActor
final class PDFExporter: NSObject, WKNavigationDelegate {
    static let pageSize = CGSize(width: 595.2, height: 841.8)   // A4
    static let margin: CGFloat = 30
    /// Ancho de maquetación en px CSS; se escala para caber en la hoja.
    static let layoutWidth: CGFloat = 860

    private var loaded: CheckedContinuation<Void, Error>?

    /// Marca que llevan los PDF de DMReport, para no anexarlos nunca a un reporte.
    nonisolated static let ownCreator = "DMReport"

    static func export(parts: [PDFPart], to url: URL) async throws {
        let out = NSMutableData()
        var media = CGRect(origin: .zero, size: pageSize)
        guard let consumer = CGDataConsumer(data: out),
              let ctx = CGContext(consumer: consumer, mediaBox: &media,
                                  [kCGPDFContextCreator: ownCreator, kCGPDFContextTitle: "Reporte"] as CFDictionary)
        else { throw err("No se pudo crear el PDF.") }
        for part in parts {
            switch part {
            case .html(let html): try await PDFExporter().draw(html: html, into: ctx)
            case .pdf(let file): drawPDF(file, into: ctx)
            }
        }
        ctx.closePDF()
        try (out as Data).write(to: url, options: .atomic)
    }

    // MARK: PDF anexado

    private static func drawPDF(_ url: URL, into ctx: CGContext) {
        guard let doc = CGPDFDocument(url as CFURL), doc.numberOfPages > 0 else { return }
        for i in 1...doc.numberOfPages {
            guard let page = doc.page(at: i) else { continue }
            let box = page.getBoxRect(.cropBox)
            let rotated = page.rotationAngle % 180 != 0
            let w = rotated ? box.height : box.width, h = rotated ? box.width : box.height
            // Escala para caber en A4 con un margen pequeño, centrado.
            let avail = CGSize(width: pageSize.width - 24, height: pageSize.height - 24)
            let s = min(avail.width / w, avail.height / h, 1.2)
            ctx.beginPDFPage(nil)
            ctx.saveGState()
            ctx.translateBy(x: (pageSize.width - w * s) / 2, y: (pageSize.height - h * s) / 2)
            ctx.scaleBy(x: s, y: s)
            ctx.concatenate(page.getDrawingTransform(.cropBox, rect: CGRect(x: 0, y: 0, width: w, height: h), rotate: 0, preserveAspectRatio: true))
            ctx.drawPDFPage(page)
            ctx.restoreGState()
            ctx.endPDFPage()
        }
    }

    // MARK: HTML

    private func draw(html: String, into ctx: CGContext) async throws {
        let contentW = Self.pageSize.width - 2 * Self.margin
        let contentH = Self.pageSize.height - 2 * Self.margin
        let scale = contentW / Self.layoutWidth
        let pageH = (contentH / scale).rounded(.down)   // alto de hoja en px CSS

        // El HTML lleva datos de las tarjetas (nombres, metadatos, ALE): sin JavaScript de la
        // página y sin navegación. evaluateJavaScript (nuestro) sigue funcionando.
        let config = WKWebViewConfiguration()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        config.websiteDataStore = .nonPersistent()
        let web = WKWebView(frame: NSRect(x: 0, y: 0, width: Self.layoutWidth, height: pageH), configuration: config)
        web.navigationDelegate = self
        let pdfCSS = "body{padding:0 !important;max-width:none !important}section.day{margin-top:0 !important}"
        let html = html.replacingOccurrences(of: "</style>", with: pdfCSS + "</style>")

        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            loaded = c
            web.loadHTMLString(html, baseURL: nil)
        }
        try await Task.sleep(for: .milliseconds(250))

        // Bloques que no se deben partir (un título se mantiene junto a lo que le sigue).
        let js = """
        (() => {
          const r = e => { const b = e.getBoundingClientRect(); return [b.top + scrollY, b.bottom + scrollY]; };
          const blocks = [...document.querySelectorAll('.clip, tr, .stats, .meta, .notes, h1, h2, h3, h4, footer, .dayhead')].map(r);
          document.querySelectorAll('.keepnext, h3.sec').forEach(e => {
            const n = e.nextElementSibling; const a = r(e);
            if (n) { const first = n.matches('table') ? (n.querySelector('tbody tr') || n) : n; blocks.push([a[0], r(first)[1]]); } else blocks.push(a);
          });
          return { height: document.documentElement.scrollHeight, blocks };
        })()
        """
        guard let result = try await web.evaluateJavaScript(js) as? [String: Any],
              let height = (result["height"] as? NSNumber)?.doubleValue else {
            throw Self.err("No se pudo medir el reporte.")
        }
        let blocks = (result["blocks"] as? [[NSNumber]] ?? []).compactMap { $0.count == 2 ? ($0[0].doubleValue, $0[1].doubleValue) : nil }

        var slices: [(Double, Double)] = []
        var y = 0.0
        while y < height - 1 {
            var end = min(y + Double(pageH), height)
            if end < height {
                // Si un bloque cruza el corte, corta antes del bloque (si queda algo en la hoja).
                let crossing = blocks.filter { $0.0 < end && $0.1 > end && $0.0 > y + 40 }.map(\.0)
                if let top = crossing.min() { end = top }
            }
            if end <= y + 1 { end = min(y + Double(pageH), height) }
            slices.append((y, end))
            y = end
        }

        web.frame.size.height = CGFloat(height)
        for (top, bottom) in slices {
            let cfg = WKPDFConfiguration()
            cfg.rect = CGRect(x: 0, y: top, width: Double(Self.layoutWidth), height: bottom - top)
            let pdf = try await web.pdf(configuration: cfg)
            guard let provider = CGDataProvider(data: pdf as CFData), let doc = CGPDFDocument(provider),
                  let page = doc.page(at: 1) else { continue }
            let box = page.getBoxRect(.mediaBox)
            ctx.beginPDFPage(nil)
            ctx.saveGState()
            let s = contentW / box.width
            ctx.translateBy(x: Self.margin, y: Self.pageSize.height - Self.margin - box.height * s)
            ctx.scaleBy(x: s, y: s)
            ctx.translateBy(x: -box.minX, y: -box.minY)
            ctx.drawPDFPage(page)
            ctx.restoreGState()
            ctx.endPDFPage()
        }
    }

    private static func err(_ s: String) -> NSError {
        NSError(domain: "PDFExporter", code: 1, userInfo: [NSLocalizedDescriptionKey: s])
    }

    /// Solo se permite la carga inicial (loadHTMLString con baseURL nil → about:blank).
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
        let initial = navigationAction.request.url?.absoluteString == "about:blank" && navigationAction.navigationType == .other
        decisionHandler(initial ? .allow : .cancel)
    }

    nonisolated func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        Task { @MainActor in loaded?.resume(); loaded = nil }
    }

    nonisolated func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        Task { @MainActor in loaded?.resume(throwing: error); loaded = nil }
    }

    nonisolated func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        Task { @MainActor in loaded?.resume(throwing: error); loaded = nil }
    }
}
