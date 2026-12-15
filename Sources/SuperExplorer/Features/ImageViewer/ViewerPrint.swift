import AppKit

/// File ▸ Print… for a picture (X18): the picture fitted to the page, centred, on the paper's own orientation for its shape — a wide
/// picture on a landscape page, a tall one on a portrait page, as Preview does — through the system's print panel (`NSPrintOperation`).
/// Under e2e the operation is built and described (`ViewerPrint.describe`) but never run: no panel, no printer, no spool.
enum ViewerPrint {
    /// The operation for `image`: a view of exactly the size the picture takes on the page.
    static func operation(for image: NSImage, title: String, printInfo base: NSPrintInfo = .shared) -> NSPrintOperation {
        let info = (base.copy() as? NSPrintInfo) ?? NSPrintInfo()
        info.isHorizontallyCentered = true
        info.isVerticallyCentered = true
        info.horizontalPagination = .fit
        info.verticalPagination = .fit
        info.scalingFactor = 1
        info.orientation = image.size.width > image.size.height ? .landscape : .portrait
        let page = pageSize(of: info)
        let view = PrintPictureView(image: image, frame: NSRect(origin: .zero, size: fitted(image.size, in: page)))
        let operation = NSPrintOperation(view: view, printInfo: info)
        operation.jobTitle = title
        operation.showsPrintPanel = true
        operation.showsProgressPanel = true
        return operation
    }

    /// The printable area of a page: the paper minus the margins the print info keeps.
    static func pageSize(of info: NSPrintInfo) -> NSSize {
        let paper = info.paperSize
        return NSSize(
            width: max(1, paper.width - info.leftMargin - info.rightMargin), height: max(1, paper.height - info.topMargin - info.bottomMargin))
    }

    /// The size `picture` takes when it is scaled to fit `page` (smaller pictures are scaled up too: a print is not a screen).
    static func fitted(_ picture: NSSize, in page: NSSize) -> NSSize {
        guard picture.width > 0, picture.height > 0 else { return page }
        let scale = min(page.width / picture.width, page.height / picture.height)
        return NSSize(width: (picture.width * scale).rounded(.down), height: (picture.height * scale).rounded(.down))
    }

    /// What the test state says about an operation that was built: the page, the picture on it and how it would be drawn.
    static func describe(_ operation: NSPrintOperation, path: String) -> [String: Any] {
        let info = operation.printInfo
        let page = pageSize(of: info)
        let view = operation.view
        return [
            "path": path, "title": operation.jobTitle ?? "",
            "page": ["width": Double(page.width), "height": Double(page.height)],
            "picture": ["width": Double(view?.frame.width ?? 0), "height": Double(view?.frame.height ?? 0)],
            "orientation": info.orientation == .landscape ? "landscape" : "portrait",
            "centered": info.isHorizontallyCentered && info.isVerticallyCentered,
            "drawnBytes": view.map { $0.dataWithPDF(inside: $0.bounds).count } ?? 0,
        ]
    }
}

/// The picture on the page: it draws itself over its whole frame, which is already the fitted size.
final class PrintPictureView: NSView {
    private let image: NSImage

    init(image: NSImage, frame: NSRect) {
        self.image = image
        super.init(frame: frame)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    override func draw(_ dirtyRect: NSRect) {
        image.draw(in: bounds, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: [.interpolation: NSImageInterpolation.high.rawValue])
    }

    override func knowsPageRange(_ range: NSRangePointer) -> Bool {
        range.pointee = NSRange(location: 1, length: 1)
        return true
    }

    override func rectForPage(_ page: Int) -> NSRect { bounds }
}
