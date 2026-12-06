import UIKit

/// Skins live in Documents/Skins/<name>. Anything missing from a skin falls back to the built-in art.
enum Skin {
    static var directory: URL {
        let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Skins", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func list() -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return names.filter { !$0.hasPrefix(".") }.sorted()
    }

    private static var activeCache: (name: String, url: URL?)?

    /// Folder of the active skin. Archives often wrap everything in extra folders, and skin.ini may be spelled in any case.
    static var activeURL: URL? {
        let name = Settings.shared.string("skinPath")
        guard !name.isEmpty else { return nil }
        if let activeCache, activeCache.name == name { return activeCache.url }
        let top = directory.appendingPathComponent(name, isDirectory: true)
        var result: URL?
        if FileManager.default.fileExists(atPath: top.path) {
            result = findRoot(top, depth: 0) ?? top
        }
        activeCache = (name, result)
        return result
    }

    private static func findRoot(_ folder: URL, depth: Int) -> URL? {
        let fm = FileManager.default
        let items = (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
        if items.contains(where: { $0.lastPathComponent.lowercased() == "skin.ini" }) { return folder }
        guard depth < 3 else { return nil }
        for item in items where (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
            if item.lastPathComponent == "__MACOSX" { continue }
            if let found = findRoot(item, depth: depth + 1) { return found }
        }
        return nil
    }

    /// Every file under `folder`, keyed by lower-cased relative path with "/" separators, so lookups ignore case.
    private static var indexes: [String: [String: URL]] = [:]

    static func index(of folder: URL, fresh: Bool = false) -> [String: URL] {
        if !fresh, let known = indexes[folder.path] { return known }
        var result: [String: URL] = [:]
        let base = folder.standardizedFileURL.path + "/"
        if let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil) {
            for case let url as URL in walker {
                let path = url.standardizedFileURL.path
                guard path.hasPrefix(base) else { continue }
                result[String(path.dropFirst(base.count)).lowercased()] = url
            }
        }
        if !fresh { indexes[folder.path] = result }
        return result
    }

    /// Finds `name` plus one of the extensions, ignoring case and a leading "./" or backslashes.
    static func find(_ name: String, extensions: [String], in folder: URL) -> URL? {
        let table = index(of: folder)
        let clean = name.replacingOccurrences(of: "\\", with: "/").lowercased()
        for ext in extensions {
            if let url = table[clean + ext] { return url }
        }
        return nil
    }

    static func importArchive(_ archive: URL) throws -> String {
        let name = archive.deletingPathExtension().lastPathComponent
        let target = directory.appendingPathComponent(name, isDirectory: true)
        try? FileManager.default.removeItem(at: target)   // re-importing replaces the old copy
        try Zip.extract(archive, to: target, lenient: true)
        invalidate()
        return name
    }

    static func delete(_ name: String) {
        try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
        if Settings.shared.string("skinPath") == name { Settings.shared.set("", "skinPath") }
    }

    // MARK: skin.ini

    /// Values read from the active skin's skin.ini. Anything the file leaves out keeps its default.
    struct Config {
        var found = false
        var name = "", author = "", version = ""
        /// Combo1 ... Combo8, in numeric order.
        var comboColors: [UIColor] = []
        var hitCirclePrefix = "default"
        var hitCircleOverlap: CGFloat = 0
        var scorePrefix = "score"
        var scoreOverlap: CGFloat = 0
        /// ComboPrefix / ComboOverlap; when the skin does not set them the score font is used for the combo too.
        var comboPrefix: String?
        var comboOverlap: CGFloat?
        var sliderBorder: UIColor?
        var sliderTrack: UIColor?
        /// HitCircleOverlayAboveNumber (osu! spells the key "...AboveNumer" in older skins; both are read). Nil = not set.
        var overlayAboveNumber: Bool?

        var comboFont: String { comboPrefix ?? scorePrefix }
        var comboFontOverlap: CGFloat { comboOverlap ?? scoreOverlap }
    }

    private static var cached: (name: String, config: Config)?

    static var config: Config {
        let name = Settings.shared.string("skinPath")
        if let cached, cached.name == name { return cached.config }
        var config = Config()
        if let root = activeURL, let url = find("skin", extensions: [".ini"], in: root),
           let data = try? Data(contentsOf: url),
           let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .utf16)
                ?? String(data: data, encoding: .isoLatin1) {
            config = parse(text)
        }
        cached = (name, config)
        return config
    }

    /// Reads skin.ini text: [Section] headers, "Key: Value" lines, // comments, any letter case, and a BOM.
    /// Only [General], [Colours] and [Fonts] matter here; [Mania] and the rest are skipped.
    static func parse(_ text: String) -> Config {
        var config = Config()
        config.found = true
        var section = ""
        var combos: [(Int, UIColor)] = []

        func rgb(_ value: String) -> UIColor? {
            let parts = value.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
            guard parts.count >= 3 else { return nil }
            func unit(_ v: Double) -> CGFloat { CGFloat(max(0, min(255, v)) / 255) }
            return UIColor(red: unit(parts[0]), green: unit(parts[1]), blue: unit(parts[2]), alpha: 1)
        }
        func flag(_ value: String) -> Bool { value == "1" || value.lowercased() == "true" }
        func number(_ value: String) -> CGFloat? { Double(value).map { CGFloat($0) } }
        func path(_ value: String) -> String { value.replacingOccurrences(of: "\\", with: "/") }

        for raw in text.replacingOccurrences(of: "\u{FEFF}", with: "").components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty || line.hasPrefix("//") { continue }
            if line.hasPrefix("["), let close = line.firstIndex(of: "]") {
                section = line[line.index(after: line.startIndex)..<close].trimmingCharacters(in: .whitespaces).lowercased()
                continue
            }
            guard ["", "general", "colours", "colors", "fonts"].contains(section),
                  let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            var value = String(line[line.index(after: colon)...])
            if let comment = value.range(of: "//") { value = String(value[..<comment.lowerBound]) }
            value = value.trimmingCharacters(in: .whitespaces)

            switch key {
            case "name": config.name = value
            case "author": config.author = value
            case "version": config.version = value
            case "sliderborder": config.sliderBorder = rgb(value)
            case "slidertrackoverride": config.sliderTrack = rgb(value)
            case "hitcircleprefix": config.hitCirclePrefix = path(value)
            case "hitcircleoverlap": config.hitCircleOverlap = number(value) ?? 0
            case "scoreprefix": config.scorePrefix = path(value)
            case "scoreoverlap": config.scoreOverlap = number(value) ?? 0
            case "comboprefix": config.comboPrefix = path(value)
            case "combooverlap": config.comboOverlap = number(value)
            case "hitcircleoverlayabovenumber", "hitcircleoverlayabovenumer": config.overlayAboveNumber = flag(value)
            default:
                if key.hasPrefix("combo"), let index = Int(String(key.dropFirst(5))), let color = rgb(value) {
                    combos.append((index, color))
                }
            }
        }
        config.comboColors = combos.sorted { $0.0 < $1.0 }.map { $0.1 }
        return config
    }

    static func invalidate() {
        cached = nil
        activeCache = nil
        indexes.removeAll()
        Assets.resetCache()
        Sounds.shared.reset()
    }
}
