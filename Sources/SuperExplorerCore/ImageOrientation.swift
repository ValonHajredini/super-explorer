import Foundation

/// **A picture's turn, as the file stores it (X18).** EXIF / TIFF orientation 1…8 says how the stored pixels must be turned and mirrored to
/// be shown upright; Rotate Left / Right in the viewer changes that one number instead of re-encoding the picture (JPEG, HEIC, TIFF and PNG
/// can all hold it), so Finder, Photos and Preview see the turn and no pixel is touched. The maths is a small group: each orientation is a
/// 2 × 2 matrix of the stored picture's axes (x right, y down); a quarter turn clockwise is one more matrix on the left.
public enum ImageOrientation {
    /// The orientation of an unturned picture.
    public static let normal = 1

    /// 1…8 only; anything else (a missing or garbled tag) is "normal".
    public static func sanitized(_ value: Int?) -> Int {
        guard let value, (1...8).contains(value) else { return normal }
        return value
    }

    /// The matrix (a, b, c, d) of each orientation: a stored point (x, y) is shown at (a·x + b·y, c·x + d·y).
    private static let matrices: [Int: [Int]] = [
        1: [1, 0, 0, 1],  // as stored
        2: [-1, 0, 0, 1],  // mirrored left to right
        3: [-1, 0, 0, -1],  // upside down
        4: [1, 0, 0, -1],  // mirrored top to bottom
        5: [0, 1, 1, 0],  // mirrored along the main diagonal
        6: [0, -1, 1, 0],  // turned a quarter clockwise
        7: [0, -1, -1, 0],  // mirrored along the other diagonal
        8: [0, 1, -1, 0],  // turned a quarter counter-clockwise
    ]

    /// A quarter turn clockwise on the screen (y down): (x, y) → (−y, x).
    private static let clockwise = [0, -1, 1, 0]

    private static func multiply(_ l: [Int], _ r: [Int]) -> [Int] {
        [l[0] * r[0] + l[1] * r[2], l[0] * r[1] + l[1] * r[3], l[2] * r[0] + l[3] * r[2], l[2] * r[1] + l[3] * r[3]]
    }

    /// The orientation a picture of orientation `orientation` has once it is turned `quarterTurns` quarter turns clockwise on the screen
    /// (negative = counter-clockwise, any multiple of four is no turn). Rotate Right is +1, Rotate Left is −1.
    public static func rotated(_ orientation: Int, quarterTurns: Int) -> Int {
        let turns = ((quarterTurns % 4) + 4) % 4
        var matrix = matrices[sanitized(orientation)] ?? matrices[1]!
        for _ in 0..<turns { matrix = multiply(clockwise, matrix) }
        return matrices.first { $0.value == matrix }?.key ?? normal
    }

    /// Whether the picture is shown with its width and height swapped (5…8).
    public static func swapsAxes(_ orientation: Int) -> Bool { (5...8).contains(sanitized(orientation)) }

    /// The turn on the screen, in quarter turns clockwise (0…3), of an orientation without a mirror (1, 3, 6, 8); `nil` for a mirrored one.
    public static func quarterTurns(of orientation: Int) -> Int? {
        switch sanitized(orientation) {
        case 1: 0
        case 6: 1
        case 3: 2
        case 8: 3
        default: nil
        }
    }

    // MARK: which files can hold a turn

    /// The picture formats whose files can store the turn without re-encoding. Measured on this macOS with
    /// `CGImageDestinationCopyImageSource` + `kCGImageDestinationOrientation`: JPEG, HEIC / HEIF, TIFF and PNG rewrite their metadata and
    /// copy the picture data as it is; GIF, BMP, AVIF and the rest refuse ("not supported for lossless metadata modification").
    /// Camera RAW, WebP, JPEG XL, SVG and PSD are left alone on purpose: ImageIO either cannot write them or would change more than a tag.
    public static let storableTypes: Set<String> = ["public.jpeg", "public.heic", "public.heif", "public.tiff", "public.png"]

    /// Whether a file whose ImageIO type identifier is `typeIdentifier` (`CGImageSourceGetType`) can store the turn in its metadata.
    public static func canStore(typeIdentifier: String?) -> Bool {
        guard let typeIdentifier else { return false }
        return storableTypes.contains(typeIdentifier)
    }

    // MARK: words

    /// What the viewer says when a picture can only be turned on the screen.
    public static func screenOnlyMessage(kind: String) -> String {
        String(localized: "This \(kind) can’t store a turn, so it is only turned here. The file itself is not changed.")
    }

    /// The Edit menu's wording for the turn ("Undo Rotate Left").
    public static func actionName(quarterTurns: Int) -> String {
        ((quarterTurns % 4) + 4) % 4 == 1 ? String(localized: "Rotate Right") : String(localized: "Rotate Left")
    }
}
