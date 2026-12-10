import AppKit
import SwiftUI

struct LiquidGlassContainerView<Content: View>: View {
    let spacing: CGFloat
    let content: Content

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    init(spacing: CGFloat = 8, @ViewBuilder content: () -> Content) {
        self.spacing = spacing
        self.content = content()
    }

    var body: some View {
        if !reduceTransparency, #available(macOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) {
                content
            }
        } else {
            content
        }
    }
}

private struct LiquidGlassSurfaceModifier<S: InsettableShape>: ViewModifier {
    let shape: S
    let interactive: Bool

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        if reduceTransparency {
            content.background {
                shape.fill(Color(nsColor: PaperPalette.floating))
                    .overlay(shape.strokeBorder(Color(nsColor: .separatorColor), lineWidth: 0.5))
            }
        } else if #available(macOS 26.0, *) {
            content.glassEffect(.regular.interactive(interactive), in: shape)
        } else {
            content.background {
                shape.fill(.regularMaterial)
                    .overlay(shape.strokeBorder(Color(nsColor: .separatorColor), lineWidth: 0.5))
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
        interactive: Bool = false
    ) -> some View {
        modifier(LiquidGlassSurfaceModifier(shape: shape, interactive: interactive))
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
    private var reduceTransparency: Bool
    private var glassView: NSView?
    private var effectView: NSVisualEffectView?
    private var optionObserver: NSObjectProtocol?

    init(cornerRadius: CGFloat = 9, blending: Blending = .withinWindow) {
        self.cornerRadius = cornerRadius
        self.blending = blending
        self.reduceTransparency = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        super.init(frame: .zero)
        wantsLayer = true
        contentContainer.wantsLayer = true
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

    required init?(coder: NSCoder) { fatalError("Use init(cornerRadius:blending:)") }

    override func makeBackingLayer() -> CALayer {
        let layer = super.makeBackingLayer()
        layer.cornerRadius = cornerRadius
        layer.masksToBounds = true
        return layer
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        updateSurfaceAppearance()
    }

    private func updateSurfaceAppearance() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.cornerRadius = cornerRadius
            if reduceTransparency {
                layer?.backgroundColor = PaperPalette.floating.cgColor
                layer?.borderWidth = 1
                layer?.borderColor = NSColor.separatorColor.cgColor
                contentContainer.layer?.backgroundColor = NSColor.clear.cgColor
            } else {
                layer?.backgroundColor = NSColor.clear.cgColor
                contentContainer.layer?.backgroundColor = NSColor.clear.cgColor
                if #available(macOS 26.0, *), let glass = glassView as? NSGlassEffectView {
                    layer?.borderWidth = 0
                    layer?.borderColor = nil
                    glass.tintColor = PaperPalette.floating.withAlphaComponent(0.62)
                } else {
                    layer?.borderWidth = 0.5
                    layer?.borderColor = NSColor.separatorColor.cgColor
                }
            }
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateSurfaceAppearance()
        needsDisplay = true
    }

    private func refreshSurfaceMode() {
        let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        guard reduced != reduceTransparency else { return }
        reduceTransparency = reduced
        glassView?.removeFromSuperview()
        glassView = nil
        effectView?.removeFromSuperview()
        effectView = nil
        contentContainer.removeFromSuperview()
        setupSurface()
        needsDisplay = true
    }

    private func setupSurface() {
        if !reduceTransparency, #available(macOS 26.0, *) {
            let glass = NSGlassEffectView()
            glass.translatesAutoresizingMaskIntoConstraints = false
            glass.style = .regular
            glass.cornerRadius = cornerRadius
            glass.tintColor = PaperPalette.floating.withAlphaComponent(0.62)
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
