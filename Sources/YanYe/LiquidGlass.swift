import AppKit
import SwiftUI

enum LiquidGlassStyle {
    static func borderGradient(dark: Bool) -> LinearGradient {
        LinearGradient(
            colors: [
                Color.white.opacity(dark ? 0.18 : 0.72),
                Color.white.opacity(dark ? 0.04 : 0.16)
            ],
            startPoint: .top,
            endPoint: .bottom
        )
    }

    static func nsBorderColor(for appearance: NSAppearance) -> CGColor {
        let dark = appearance.bestMatch(from: [.aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua]) == .darkAqua
            || appearance.bestMatch(from: [.aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua]) == .accessibilityHighContrastDarkAqua
        return NSColor.white.withAlphaComponent(dark ? 0.14 : 0.55).cgColor
    }
}

struct LiquidGlassContainerView<Content: View>: View {
    let spacing: CGFloat
    @ViewBuilder let content: () -> Content

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    init(spacing: CGFloat = 8, @ViewBuilder content: @escaping () -> Content) {
        self.spacing = spacing
        self.content = content
    }

    var body: some View {
        if !reduceTransparency, #available(macOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) {
                content()
            }
        } else {
            content()
        }
    }
}

private struct LiquidGlassSurfaceModifier<S: InsettableShape>: ViewModifier {
    let shape: S
    let tint: Color?
    let interactive: Bool
    let fallbackFill: Color

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        let dark = colorScheme == .dark
        if #available(macOS 26.0, *) {
            if reduceTransparency {
                content
                    .background {
                        shape.fill(fallbackFill)
                            .overlay(shape.strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.5))
                    }
            } else {
                let base: Glass = tint.map { .regular.tint($0) } ?? .regular
                let glass: Glass = interactive ? base.interactive() : base
                content
                    .background {
                        shape.fill(Color.primary.opacity(dark ? 0.05 : 0.03))
                            .overlay(shape.strokeBorder(LiquidGlassStyle.borderGradient(dark: dark), lineWidth: 0.5))
                    }
                    .glassEffect(glass, in: shape)
            }
        } else {
            if reduceTransparency {
                content
                    .background {
                        shape.fill(fallbackFill)
                            .overlay(shape.strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.5))
                    }
            } else {
                content
                    .background {
                        shape.fill(.ultraThinMaterial)
                            .overlay {
                                if let tint {
                                    shape.fill(tint.opacity(dark ? 0.20 : 0.14))
                                }
                            }
                            .overlay(shape.strokeBorder(LiquidGlassStyle.borderGradient(dark: dark), lineWidth: 0.5))
                            .shadow(color: Color.black.opacity(dark ? 0.28 : 0.08), radius: 4, y: 1)
                    }
            }
        }
    }
}

private struct ProminentGlassButtonModifier: ViewModifier {
    let tint: Color
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        if !reduceTransparency, #available(macOS 26.0, *) {
            content
                .buttonStyle(.glassProminent)
                .tint(tint)
        } else {
            content
                .buttonStyle(.borderedProminent)
                .tint(tint)
        }
    }
}

private struct SoftTopScrollEdgeModifier: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content.scrollEdgeEffectStyle(.soft, for: .top)
        } else {
            content
        }
    }
}

extension View {
    func yanyeGlassSurface<S: InsettableShape>(
        in shape: S,
        tint: Color? = nil,
        interactive: Bool = false,
        fallbackFill: Color = Color(nsColor: PaperPalette.floating)
    ) -> some View {
        modifier(LiquidGlassSurfaceModifier(shape: shape, tint: tint, interactive: interactive, fallbackFill: fallbackFill))
    }

    func yanyeProminentGlassButton(tint: Color = Color(nsColor: PaperPalette.accent)) -> some View {
        modifier(ProminentGlassButtonModifier(tint: tint))
    }

    func yanyeSoftTopScrollEdge() -> some View {
        modifier(SoftTopScrollEdgeModifier())
    }
}

/// AppKit container that uses native `NSGlassEffectView` on macOS 26+,
/// `NSVisualEffectView` on macOS 14–15, and an opaque `PaperPalette.floating`
/// fallback when Reduce Transparency is enabled.
@MainActor
final class LiquidGlassSurfaceView: NSView {
    enum Blending {
        case withinWindow
        case behindWindow
    }

    let contentContainer = NSView()
    private let cornerRadius: CGFloat
    private let blending: Blending
    private let glassTintAlpha: CGFloat
    private var glassView: NSView?
    private var effectView: NSVisualEffectView?
    private var optionObserver: NSObjectProtocol?

    init(cornerRadius: CGFloat = 9, blending: Blending = .withinWindow, glassTintAlpha: CGFloat = 0.24) {
        self.cornerRadius = cornerRadius
        self.blending = blending
        self.glassTintAlpha = glassTintAlpha
        super.init(frame: .zero)
        wantsLayer = true
        setupSurface()
        optionObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshSurfaceMode() }
        }
    }

    deinit {
        if let optionObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(optionObserver)
        }
    }

    required init?(coder: NSCoder) { fatalError("Use init(cornerRadius:blending:glassTintAlpha:)") }

    override func makeBackingLayer() -> CALayer {
        let layer = super.makeBackingLayer()
        layer.cornerRadius = cornerRadius
        layer.masksToBounds = true
        return layer
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.cornerRadius = cornerRadius
            if NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency {
                layer?.backgroundColor = PaperPalette.floating.cgColor
                layer?.borderWidth = 1
                layer?.borderColor = NSColor.separatorColor.cgColor
            } else {
                layer?.backgroundColor = NSColor.clear.cgColor
                if #available(macOS 26.0, *) {
                    layer?.borderWidth = 0
                    layer?.borderColor = nil
                    if let glass = glassView as? NSGlassEffectView {
                        glass.tintColor = PaperPalette.floating.withAlphaComponent(glassTintAlpha)
                    }
                } else {
                    layer?.borderWidth = 0.5
                    layer?.borderColor = LiquidGlassStyle.nsBorderColor(for: effectiveAppearance)
                }
            }
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    private func refreshSurfaceMode() {
        glassView?.removeFromSuperview()
        glassView = nil
        effectView?.removeFromSuperview()
        effectView = nil
        contentContainer.removeFromSuperview()
        setupSurface()
        needsDisplay = true
    }

    private func setupSurface() {
        let reduceTransparency = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        if !reduceTransparency, #available(macOS 26.0, *) {
            let glass = NSGlassEffectView()
            glass.translatesAutoresizingMaskIntoConstraints = false
            glass.style = .regular
            glass.cornerRadius = cornerRadius
            glass.tintColor = PaperPalette.floating.withAlphaComponent(glassTintAlpha)
            glass.contentView = contentContainer
            addSubview(glass)
            NSLayoutConstraint.activate([
                glass.leadingAnchor.constraint(equalTo: leadingAnchor),
                glass.trailingAnchor.constraint(equalTo: trailingAnchor),
                glass.topAnchor.constraint(equalTo: topAnchor),
                glass.bottomAnchor.constraint(equalTo: bottomAnchor)
            ])
            glassView = glass
        } else if !reduceTransparency {
            let effect = NSVisualEffectView()
            effect.translatesAutoresizingMaskIntoConstraints = false
            effect.material = .popover
            effect.blendingMode = blending == .behindWindow ? .behindWindow : .withinWindow
            effect.state = .active
            effect.wantsLayer = true
            effect.layer?.cornerRadius = cornerRadius
            effect.layer?.masksToBounds = true
            addSubview(effect)
            contentContainer.translatesAutoresizingMaskIntoConstraints = false
            effect.addSubview(contentContainer)
            NSLayoutConstraint.activate([
                effect.leadingAnchor.constraint(equalTo: leadingAnchor),
                effect.trailingAnchor.constraint(equalTo: trailingAnchor),
                effect.topAnchor.constraint(equalTo: topAnchor),
                effect.bottomAnchor.constraint(equalTo: bottomAnchor),
                contentContainer.leadingAnchor.constraint(equalTo: effect.leadingAnchor),
                contentContainer.trailingAnchor.constraint(equalTo: effect.trailingAnchor),
                contentContainer.topAnchor.constraint(equalTo: effect.topAnchor),
                contentContainer.bottomAnchor.constraint(equalTo: effect.bottomAnchor)
            ])
            effectView = effect
        } else {
            contentContainer.translatesAutoresizingMaskIntoConstraints = false
            addSubview(contentContainer)
            NSLayoutConstraint.activate([
                contentContainer.leadingAnchor.constraint(equalTo: leadingAnchor),
                contentContainer.trailingAnchor.constraint(equalTo: trailingAnchor),
                contentContainer.topAnchor.constraint(equalTo: topAnchor),
                contentContainer.bottomAnchor.constraint(equalTo: bottomAnchor)
            ])
        }
    }
}
