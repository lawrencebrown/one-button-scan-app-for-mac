import Foundation

/// A named set of scan settings. The active profile is used for button presses
/// and for Scan Now.
struct Profile: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    var resolution = 300                 // 200, 300 or 600 dpi
    var colour: ColourMode = .colour
    var doubleSided = true
    var skipBlankPages = true
    var trimBottom = true
    var rotate = 180                     // clockwise; this scanner delivers pages upside down
    var jpegQuality = 85
    var folder: String = "~/Documents/Scans"
    var searchable = true                // OCR text layer
    var autoName = true                  // name from the page's date and heading
    var revealInFinder = false

    init(name: String, resolution: Int = 300, colour: ColourMode = .colour, jpegQuality: Int = 85) {
        self.name = name
        self.resolution = resolution
        self.colour = colour
        self.jpegQuality = jpegQuality
    }

    /// Missing keys take their defaults, so profiles saved by an older
    /// version still load after new settings are added.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Profile(name: "")
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "Profile"
        resolution = try c.decodeIfPresent(Int.self, forKey: .resolution) ?? d.resolution
        colour = try c.decodeIfPresent(ColourMode.self, forKey: .colour) ?? d.colour
        doubleSided = try c.decodeIfPresent(Bool.self, forKey: .doubleSided) ?? d.doubleSided
        skipBlankPages = try c.decodeIfPresent(Bool.self, forKey: .skipBlankPages) ?? d.skipBlankPages
        trimBottom = try c.decodeIfPresent(Bool.self, forKey: .trimBottom) ?? d.trimBottom
        rotate = try c.decodeIfPresent(Int.self, forKey: .rotate) ?? d.rotate
        jpegQuality = try c.decodeIfPresent(Int.self, forKey: .jpegQuality) ?? d.jpegQuality
        folder = try c.decodeIfPresent(String.self, forKey: .folder) ?? d.folder
        searchable = try c.decodeIfPresent(Bool.self, forKey: .searchable) ?? d.searchable
        autoName = try c.decodeIfPresent(Bool.self, forKey: .autoName) ?? d.autoName
        revealInFinder = try c.decodeIfPresent(Bool.self, forKey: .revealInFinder) ?? d.revealInFinder
    }

    var folderURL: URL { URL(fileURLWithPath: (folder as NSString).expandingTildeInPath, isDirectory: true) }

    static let defaults: [Profile] = [
        Profile(name: "Documents"),
        Profile(name: "Black & white", resolution: 200, colour: .blackAndWhite),
        Profile(name: "High quality", resolution: 600, jpegQuality: 92),
    ]
}

struct ScanRecord: Codable, Identifiable, Hashable {
    var id = UUID()
    var path: String
    var date: Date
    var pages: Int
    var profileName: String
    var url: URL { URL(fileURLWithPath: path) }
}

enum Storage {
    static var folder: URL {
        let u = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ScanDesk", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    static func load<T: Decodable>(_ type: T.Type, _ name: String) -> T? {
        guard let d = try? Data(contentsOf: folder.appendingPathComponent(name)) else { return nil }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return try? dec.decode(type, from: d)
    }

    static func save<T: Encodable>(_ value: T, _ name: String) {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        if let d = try? enc.encode(value) { try? d.write(to: folder.appendingPathComponent(name), options: .atomic) }
    }
}
