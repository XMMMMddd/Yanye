import AppKit
import CoreText
import SwiftUI

@MainActor
final class SourceTypography: ObservableObject {
    struct FontOption: Identifiable, Hashable {
        let id: String
        let title: String
        let badge: String?
        let isMonospaced: Bool
    }

    static let shared = SourceTypography()
    static let defaultSize = 16
    static let defaultFontName = "Menlo"
    static let defaultJustified = false
    static let defaultFoldsCitations = true
    static let defaultRendersProseSymbols = true
    static let systemMonospacedID = "__SystemMonospaced__"
    static let limits = 10...32
    private static let sizeKey = "EditorFontSize"
    private static let fontKey = "EditorFontName"
    private static let justifiedKey = "EditorJustifiedAlignment"
    private static let foldsCitationsKey = "EditorFoldsCitations"
    private static let rendersProseSymbolsKey = "EditorRendersProseSymbols"
    private static var fontsRegistered = false

    private static let preferredFamilies: [(family: String, badge: String?)] = [
        ("Allo", "内置"),
        ("Maple Mono NF CN", "等宽 · 中文"),
        ("LXGW WenKai Mono", "楷体等宽"),
        ("LXGW WenKai", "楷体"),
        ("JetBrains Mono", "等宽"),
        ("Fira Code", "等宽"),
        ("Cascadia Mono", "等宽"),
        ("Iosevka", "等宽"),
        ("Hack", "等宽"),
        ("Source Code Pro", "等宽"),
        ("IBM Plex Mono", "等宽"),
        ("Monaco", "系统等宽"),
        ("Courier New", "等宽"),
        ("PingFang SC", "黑体"),
        ("Songti SC", "宋体"),
        ("Hiragino Sans GB", "冬青黑体"),
    ]

    @Published private(set) var size: Int
    @Published private(set) var fontName: String
    @Published private(set) var isJustified: Bool
    @Published private(set) var foldsCitations: Bool
    @Published private(set) var rendersProseSymbols: Bool

    var isDefault: Bool {
        fontName == Self.defaultFontName && size == Self.defaultSize
            && isJustified == Self.defaultJustified && foldsCitations == Self.defaultFoldsCitations
            && rendersProseSymbols == Self.defaultRendersProseSymbols
    }

    private init() {
        Self.registerBundledFonts()
        let savedSize = UserDefaults.standard.object(forKey: Self.sizeKey) as? Int ?? Self.defaultSize
        self.size = min(max(savedSize, Self.limits.lowerBound), Self.limits.upperBound)
        let savedFont = UserDefaults.standard.string(forKey: Self.fontKey) ?? Self.defaultFontName
        self.fontName = savedFont.isEmpty ? Self.defaultFontName : savedFont
        self.isJustified = UserDefaults.standard.object(forKey: Self.justifiedKey) as? Bool ?? Self.defaultJustified
        self.foldsCitations = UserDefaults.standard.object(forKey: Self.foldsCitationsKey) as? Bool ?? Self.defaultFoldsCitations
        self.rendersProseSymbols = UserDefaults.standard.object(forKey: Self.rendersProseSymbolsKey) as? Bool ?? Self.defaultRendersProseSymbols
    }

    static func registerBundledFonts() {
        guard !fontsRegistered else { return }
        fontsRegistered = true
        guard let fontsRoot = Bundle.main.url(forResource: "Fonts", withExtension: nil),
              let enumerator = FileManager.default.enumerator(
                  at: fontsRoot,
                  includingPropertiesForKeys: [.isRegularFileKey],
                  options: [.skipsHiddenFiles]
              ) else { return }
        for case let fileURL as URL in enumerator {
            let ext = fileURL.pathExtension.lowercased()
            if ext == "otf" || ext == "ttf" || ext == "ttc" {
                CTFontManagerRegisterFontsForURL(fileURL as CFURL, .process, nil)
            }
        }
    }

    func setSize(_ value: Int) {
        let clamped = min(max(value, Self.limits.lowerBound), Self.limits.upperBound)
        guard size != clamped else { return }
        size = clamped
        UserDefaults.standard.set(clamped, forKey: Self.sizeKey)
    }

    func setFontName(_ value: String) {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let next = trimmed.isEmpty ? Self.defaultFontName : trimmed
        guard fontName != next else { return }
        fontName = next
        UserDefaults.standard.set(next, forKey: Self.fontKey)
    }

    func setJustified(_ value: Bool) {
        guard isJustified != value else { return }
        isJustified = value
        UserDefaults.standard.set(value, forKey: Self.justifiedKey)
    }

    func setFoldsCitations(_ value: Bool) {
        guard foldsCitations != value else { return }
        foldsCitations = value
        UserDefaults.standard.set(value, forKey: Self.foldsCitationsKey)
    }

    func setRendersProseSymbols(_ value: Bool) {
        guard rendersProseSymbols != value else { return }
        rendersProseSymbols = value
        UserDefaults.standard.set(value, forKey: Self.rendersProseSymbolsKey)
    }

    func reset() {
        setSize(Self.defaultSize)
        setFontName(Self.defaultFontName)
        setJustified(Self.defaultJustified)
        setFoldsCitations(Self.defaultFoldsCitations)
        setRendersProseSymbols(Self.defaultRendersProseSymbols)
    }

    static func displayName(for fontName: String) -> String {
        if fontName == systemMonospacedID || fontName == "SF Mono" {
            return "SF Mono"
        }
        return fontName
    }

    static func font(named name: String, size points: CGFloat) -> NSFont {
        registerBundledFonts()
        if name == systemMonospacedID || name == "SF Mono" {
            return .monospacedSystemFont(ofSize: points, weight: .regular)
        }
        if let direct = NSFont(name: name, size: points) {
            return direct
        }
        if let familyFont = NSFontManager.shared.font(withFamily: name, traits: [], weight: 5, size: points) {
            return familyFont
        }
        return NSFont(name: defaultFontName, size: points) ?? .monospacedSystemFont(ofSize: points, weight: .regular)
    }

    static func isMonospacedFamily(_ name: String) -> Bool {
        if name == systemMonospacedID || name == "SF Mono" || name == "Menlo" || name == "Monaco" {
            return true
        }
        return font(named: name, size: 14).isFixedPitch
    }

    func recommendedFonts() -> [FontOption] {
        Self.registerBundledFonts()
        let available = Set(NSFontManager.shared.availableFontFamilies)
        var options: [FontOption] = [
            FontOption(id: Self.defaultFontName, title: "Menlo", badge: "默认", isMonospaced: true),
            FontOption(id: Self.systemMonospacedID, title: "SF Mono", badge: "系统等宽", isMonospaced: true),
        ]
        for item in Self.preferredFamilies where available.contains(item.family) {
            options.append(FontOption(
                id: item.family,
                title: item.family,
                badge: item.badge,
                isMonospaced: Self.isMonospacedFamily(item.family)
            ))
        }
        if !options.contains(where: { $0.id == fontName }) {
            options.append(FontOption(
                id: fontName,
                title: Self.displayName(for: fontName),
                badge: "当前",
                isMonospaced: Self.isMonospacedFamily(fontName)
            ))
        }
        return options
    }

    func allSystemFontFamilies() -> [String] {
        Self.registerBundledFonts()
        return NSFontManager.shared.availableFontFamilies
            .filter { !$0.hasPrefix(".") }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }
}
