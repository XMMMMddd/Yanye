import AppKit
import SwiftUI

enum PaperPalette {
    static let accent = color("415F99", "B4BEFE")
    static let chrome = color("F0F0F4", "242437")
    static let sidebar = color("F1F1F5", "202033")
    static let source = color("F6F5F7", "1E1E2E")
    static let desk = color("E5E6ED", "181825")
    static let ink = color("41445D", "CDD6F4")
    static let sidebarHeading = color("252838", "EBEEFA")
    static let command = color("2F5E9B", "89B4FA")
    static let math = color("8C4C38", "F9C99D")
    static let mathDelimiter = color("276B50", "A6E3A1")
    static let mathCommand = color("9E3365", "F38BA8")
    static let mathNumber = color("1F6E75", "94E2D5")
    static let bracketColors = [
        color("80520A", "F6D284"), color("68429E", "CFB0FF"), color("126A73", "8CDDE4"),
        color("A33356", "F5A3B9"), color("315B9B", "9CBFFB"), color("3D6E38", "AFE2A1")
    ]
    static let bracketMatchFill = color("DEE6F8", "383D5D")
    static let bracketMatchBorder = color("6478A1", "9CADED")
    static let comment = color("636781", "A6ADC8")
    static let commentTodo = color("B86B00", "F9E2AF")
    static let commentQuestion = color("6D44B8", "CBA6F7")
    static let cursor = color("41445D", "F5E0DC")
    static let selection = color("DADFED", "393A53")
    static let floating = color("FAF9FB", "29293D")
    static let activeRow = color("DEE3F1", "34354D")

    private static func color(_ light: String, _ dark: String) -> NSColor {
        NSColor(name: nil) { appearance in
            let match = appearance.bestMatch(from: [.aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua])
            let hex = match == .darkAqua || match == .accessibilityHighContrastDarkAqua ? dark : light
            let value = Int(hex, radix: 16) ?? 0
            return NSColor(srgbRed: CGFloat((value >> 16) & 255) / 255,
                           green: CGFloat((value >> 8) & 255) / 255,
                           blue: CGFloat(value & 255) / 255, alpha: 1)
        }
    }
}

struct PaneHeader<Content: View>: View {
    let translucent: Bool
    let content: Content

    init(translucent: Bool = false, @ViewBuilder content: () -> Content) {
        self.translucent = translucent
        self.content = content()
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) { content }
                .font(.system(.caption, weight: .medium))
                .buttonStyle(.borderless)
                .padding(.horizontal, 12)
                .frame(minHeight: 44)
                .frame(maxWidth: .infinity, alignment: .leading)
            Divider()
        }
        .background(translucent ? Color.clear : Color(nsColor: PaperPalette.chrome))
    }
}

struct PaneStatusBar<Content: View>: View {
    let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 8) { content }
                .font(.caption)
                .buttonStyle(.borderless)
                .padding(.horizontal, 12)
                .frame(minHeight: 28)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Color(nsColor: PaperPalette.chrome))
    }
}

struct PanelSearchField: View {
    let prompt: String
    @Binding var text: String
    var focus: FocusState<Bool>.Binding? = nil

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Group {
                if let focus {
                    TextField(prompt, text: $text).focused(focus)
                } else {
                    TextField(prompt, text: $text)
                }
            }
            .textFieldStyle(.plain)
            if !text.isEmpty {
                Button("清除搜索", systemImage: "xmark.circle.fill") { text = "" }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
            }
        }
        .font(.callout)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .yanyeGlassSurface(in: Capsule())
    }
}
