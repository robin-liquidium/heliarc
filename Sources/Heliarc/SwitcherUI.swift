import AppKit
import HeliarcCore
import QuartzCore

private enum Metrics {
    static let cardWidth: CGFloat = 220
    static let cardHeight: CGFloat = 146
    static let cardSpacing: CGFloat = 16
    static let padding: CGFloat = 20
    static let cardRadius: CGFloat = 14
    // Concentric with the cards: outer radius = inner radius + padding.
    static let panelRadius = cardRadius + padding
    static let panelHeight = cardHeight + padding * 2
    static let ringGap: CGFloat = 3
    static let ringWidth: CGFloat = 3
    static let ringOutset = ringGap + ringWidth
    static let pillInset: CGFloat = 7
    static let pillPadH: CGFloat = 9
    static let pillPadV: CGFloat = 5
    static let pillIconSize: CGFloat = 13
    static let pillSpacing: CGFloat = 6
    static let fallbackIconSize: CGFloat = 44
}

extension AccentPalette {
    var nsColor: NSColor {
        switch self {
        case .red:    return .systemRed
        case .orange: return .systemOrange
        case .yellow: return .systemYellow
        case .green:  return .systemGreen
        case .mint:   return .systemMint
        case .teal:   return .systemTeal
        case .cyan:   return .systemCyan
        case .blue:   return .systemBlue
        case .indigo: return .systemIndigo
        case .purple: return .systemPurple
        case .pink:   return .systemPink
        }
    }
}

private let globeSymbolImage: NSImage? = {
    let config = NSImage.SymbolConfiguration(pointSize: 32, weight: .regular)
    return NSImage(systemSymbolName: "globe", accessibilityDescription: nil)?
        .withSymbolConfiguration(config)
}()

private final class TitlePillView: NSView {
    private let backgroundView: NSView
    private let iconView = NSImageView()
    private let titleField: NSTextField

    override init(frame frameRect: NSRect) {
        if #available(macOS 26, *) {
            let glass = NSGlassEffectView()
            backgroundView = glass
        } else {
            let effect = NSVisualEffectView()
            effect.material = .hudWindow
            effect.blendingMode = .withinWindow
            effect.state = .active
            backgroundView = effect
        }

        titleField = NSTextField(labelWithString: "")
        titleField.font = .systemFont(ofSize: 11, weight: .semibold)
        titleField.textColor = .labelColor
        titleField.lineBreakMode = .byTruncatingTail
        titleField.maximumNumberOfLines = 1
        titleField.usesSingleLineMode = true
        titleField.cell?.truncatesLastVisibleLine = true

        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = false

        backgroundView.wantsLayer = true
        addSubview(backgroundView)

        let contentHost = NSView()
        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.contentTintColor = .secondaryLabelColor
        contentHost.addSubview(iconView)
        contentHost.addSubview(titleField)

        if #available(macOS 26, *), let glass = backgroundView as? NSGlassEffectView {
            glass.contentView = contentHost
        } else {
            backgroundView.addSubview(contentHost)
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    private var contentHost: NSView {
        if #available(macOS 26, *), let glass = backgroundView as? NSGlassEffectView, let cv = glass.contentView {
            return cv
        }
        return backgroundView.subviews[0]
    }

    func configure(title: String, favicon: CGImage?, maxWidth: CGFloat) {
        let displayTitle = title.isEmpty ? "Untitled tab" : title
        titleField.stringValue = displayTitle
        setFavicon(favicon)
        layoutPill(maxWidth: maxWidth)
    }

    func setFavicon(_ cgImage: CGImage?) {
        if let cgImage {
            iconView.contentTintColor = nil
            iconView.image = NSImage(cgImage: cgImage, size: .zero)
        } else {
            iconView.contentTintColor = .secondaryLabelColor
            iconView.image = globeSymbolImage
        }
    }

    func clearImages() {
        iconView.image = nil
    }

    func layoutPill(maxWidth: CGFloat) {
        let textSize = titleField.sizeThatFits(NSSize(width: CGFloat.greatestFiniteMagnitude, height: 16))
        let contentHeight = max(ceil(textSize.height), Metrics.pillIconSize)
        let pillHeight = contentHeight + Metrics.pillPadV * 2
        let idealWidth = Metrics.pillPadH * 2 + Metrics.pillIconSize + Metrics.pillSpacing + ceil(textSize.width) + 2
        let pillWidth = min(maxWidth, max(Metrics.pillPadH * 2 + Metrics.pillIconSize, idealWidth))

        let pillBounds = NSRect(x: 0, y: 0, width: pillWidth, height: pillHeight)
        frame.size = pillBounds.size
        backgroundView.frame = pillBounds

        if #available(macOS 26, *), let glass = backgroundView as? NSGlassEffectView {
            glass.cornerRadius = pillHeight / 2
        } else {
            backgroundView.layer?.cornerRadius = pillHeight / 2
            backgroundView.layer?.masksToBounds = true
            contentHost.frame = pillBounds
        }

        let iconY = (pillHeight - Metrics.pillIconSize) / 2
        iconView.frame = NSRect(x: Metrics.pillPadH, y: iconY, width: Metrics.pillIconSize, height: Metrics.pillIconSize)

        let textX = Metrics.pillPadH + Metrics.pillIconSize + Metrics.pillSpacing
        let textW = max(0, pillWidth - textX - Metrics.pillPadH)
        let textH = ceil(textSize.height)
        titleField.frame = NSRect(x: textX, y: (pillHeight - textH) / 2, width: textW, height: textH)
    }
}

private final class TabCardView: NSView {
    private let clipView = NSView()
    private let fallbackGradient = CAGradientLayer()
    private let fallbackIconView = NSImageView()
    private let thumbnailLayer = CALayer()
    private let borderLayer = CALayer()
    private let titlePill = TitlePillView()

    private(set) var tabID = ""
    private var thumbnailAccent: AccentPalette?
    private var faviconAccent: AccentPalette?
    private var hasThumbnail = false
    private var isSelectedCard = false

    var ringColor: NSColor {
        thumbnailAccent?.nsColor ?? faviconAccent?.nsColor ?? .controlAccentColor
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = false

        clipView.wantsLayer = true
        clipView.layer?.cornerRadius = Metrics.cardRadius
        clipView.layer?.cornerCurve = .continuous
        clipView.layer?.masksToBounds = true
        addSubview(clipView)

        fallbackGradient.startPoint = CGPoint(x: 0, y: 1)
        fallbackGradient.endPoint = CGPoint(x: 1, y: 0)
        clipView.layer?.addSublayer(fallbackGradient)

        fallbackIconView.imageScaling = .scaleProportionallyUpOrDown
        fallbackIconView.contentTintColor = .secondaryLabelColor
        fallbackIconView.wantsLayer = true
        fallbackIconView.layer?.shadowColor = CGColor(gray: 0, alpha: 1)
        fallbackIconView.layer?.shadowOpacity = 0.25
        fallbackIconView.layer?.shadowRadius = 6
        fallbackIconView.layer?.shadowOffset = CGSize(width: 0, height: -2)
        clipView.addSubview(fallbackIconView)

        thumbnailLayer.contentsGravity = .resizeAspectFill
        thumbnailLayer.masksToBounds = true
        thumbnailLayer.isHidden = true
        clipView.layer?.addSublayer(thumbnailLayer)

        clipView.addSubview(titlePill)

        borderLayer.cornerRadius = Metrics.cardRadius
        borderLayer.cornerCurve = .continuous
        borderLayer.borderWidth = 0.5
        clipView.layer?.addSublayer(borderLayer)

        updateAppearanceColors()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAppearanceColors()
    }

    func configure(
        tab: BrowserTab,
        thumbnail: CachedImage?,
        favicon: CachedImage?,
        frame: NSRect
    ) {
        tabID = tab.id
        self.frame = frame
        let bounds = NSRect(origin: .zero, size: frame.size)
        clipView.frame = bounds
        fallbackIconView.frame = NSRect(
            x: (bounds.width - Metrics.fallbackIconSize) / 2,
            y: (bounds.height - Metrics.fallbackIconSize) / 2,
            width: Metrics.fallbackIconSize,
            height: Metrics.fallbackIconSize
        )

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fallbackGradient.frame = bounds
        thumbnailLayer.frame = bounds
        borderLayer.frame = bounds
        CATransaction.commit()

        setThumbnail(thumbnail)
        setFavicon(favicon)
        titlePill.configure(
            title: tab.title,
            favicon: favicon?.cgImage,
            maxWidth: max(40, bounds.width - Metrics.pillInset * 2)
        )
        titlePill.frame.origin = NSPoint(
            x: Metrics.pillInset,
            y: bounds.height - Metrics.pillInset - titlePill.frame.height
        )
    }

    func setThumbnail(_ entry: CachedImage?) {
        thumbnailAccent = entry?.accent
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let cgImage = entry?.cgImage {
            hasThumbnail = true
            thumbnailLayer.contents = cgImage
            thumbnailLayer.isHidden = false
            fallbackGradient.isHidden = true
            fallbackIconView.isHidden = true
        } else {
            hasThumbnail = false
            thumbnailLayer.contents = nil
            thumbnailLayer.isHidden = true
            fallbackGradient.isHidden = false
            fallbackIconView.isHidden = false
        }
        CATransaction.commit()
    }

    func setFavicon(_ entry: CachedImage?) {
        faviconAccent = entry?.accent
        titlePill.setFavicon(entry?.cgImage)
        if let cgImage = entry?.cgImage {
            fallbackIconView.contentTintColor = nil
            fallbackIconView.image = NSImage(cgImage: cgImage, size: .zero)
        } else {
            fallbackIconView.contentTintColor = .secondaryLabelColor
            fallbackIconView.image = globeSymbolImage
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        updateFallbackBackground()
        CATransaction.commit()
    }

    func setSelected(_ selected: Bool, animated: Bool) {
        isSelectedCard = selected
        guard let hostLayer = layer, let scaleLayer = clipView.layer else { return }
        let targetScale: CGFloat = selected ? 1.03 : 1.0
        let targetTransform = centeredScaleTransform(scale: targetScale, size: clipView.bounds.size)

        hostLayer.zPosition = selected ? 10 : 0

        if animated {
            let spring = SwitcherSpring.make(keyPath: "transform")
            spring.fromValue = scaleLayer.presentation()?.transform ?? scaleLayer.transform
            spring.toValue = targetTransform
            scaleLayer.add(spring, forKey: "selectScale")
        } else {
            scaleLayer.removeAnimation(forKey: "selectScale")
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        scaleLayer.transform = targetTransform
        CATransaction.commit()
    }

    func reapplySelectionTransform() {
        setSelected(isSelectedCard, animated: false)
    }

    func clearImages() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        thumbnailLayer.contents = nil
        fallbackIconView.image = nil
        titlePill.clearImages()
        clipView.layer?.removeAllAnimations()
        clipView.layer?.transform = CATransform3DIdentity
        layer?.removeAllAnimations()
        layer?.zPosition = 0
        CATransaction.commit()
        tabID = ""
        thumbnailAccent = nil
        faviconAccent = nil
        hasThumbnail = false
        isSelectedCard = false
    }

    private func updateAppearanceColors() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        borderLayer.borderColor = effectiveAppearance.resolvedCGColor(NSColor.labelColor.withAlphaComponent(0.12))
        updateFallbackBackground()
        CATransaction.commit()
    }

    private func updateFallbackBackground() {
        if let accent = faviconAccent?.nsColor {
            fallbackGradient.colors = [
                effectiveAppearance.resolvedCGColor(accent.withAlphaComponent(0.45)),
                effectiveAppearance.resolvedCGColor(accent.withAlphaComponent(0.12)),
            ]
            fallbackGradient.backgroundColor = nil
        } else {
            fallbackGradient.colors = nil
            fallbackGradient.backgroundColor = effectiveAppearance.resolvedCGColor(NSColor.labelColor.withAlphaComponent(0.08))
        }
    }

    private func centeredScaleTransform(scale: CGFloat, size: CGSize) -> CATransform3D {
        if scale == 1.0 { return CATransform3DIdentity }
        let cx = size.width / 2
        let cy = size.height / 2
        var t = CATransform3DMakeTranslation(cx, cy, 0)
        t = CATransform3DScale(t, scale, scale, 1)
        t = CATransform3DTranslate(t, -cx, -cy, 0)
        return t
    }
}

private enum SwitcherSpring {
    /// Analytical match for SwiftUI `.spring(response: 0.28, dampingFraction: 0.78)`:
    /// ω = 2π / 0.28 ≈ 22.44, stiffness = ω² ≈ 503.5, damping = 2ζω ≈ 35.0.
    static func make(keyPath: String) -> CASpringAnimation {
        let anim = CASpringAnimation(keyPath: keyPath)
        anim.mass = 1.0
        anim.stiffness = 503.5
        anim.damping = 35.0
        anim.duration = anim.settlingDuration
        return anim
    }
}

private extension NSAppearance {
    func resolvedCGColor(_ color: NSColor) -> CGColor {
        var resolved: CGColor = color.cgColor
        performAsCurrentDrawingAppearance {
            resolved = color.cgColor
        }
        return resolved
    }
}

private final class SwitcherContentView: NSView {
    private let onHover: (Int) -> Void
    private let onClick: (Int) -> Void
    private var cardPool: [TabCardView] = []
    private var activeCards: [TabCardView] = []
    private var cardByTabID: [String: TabCardView] = [:]
    private let focusRingLayer = CALayer()
    private var selectedIndex = 0
    private var animateSelection = true
    private var pointerLocationOnShow = NSPoint.zero
    private var hoverEnabled = false
    private var trackingArea: NSTrackingArea?

    init(onHover: @escaping (Int) -> Void, onClick: @escaping (Int) -> Void) {
        self.onHover = onHover
        self.onClick = onClick
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = false

        focusRingLayer.backgroundColor = nil
        focusRingLayer.borderWidth = Metrics.ringWidth
        focusRingLayer.cornerRadius = Metrics.cardRadius + Metrics.ringOutset
        focusRingLayer.cornerCurve = .continuous
        focusRingLayer.shadowOffset = .zero
        focusRingLayer.shadowRadius = 10
        focusRingLayer.shadowOpacity = 0.5
        focusRingLayer.zPosition = 50
        focusRingLayer.isHidden = true
        layer?.addSublayer(focusRingLayer)
    }

    required init?(coder: NSCoder) { fatalError() }

    private var shouldAnimate: Bool {
        animateSelection && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        guard !activeCards.isEmpty else { return }
        if !hoverEnabled {
            guard NSEvent.mouseLocation != pointerLocationOnShow else { return }
            hoverEnabled = true
        }
        let point = convert(event.locationInWindow, from: nil)
        for (index, card) in activeCards.enumerated() {
            if card.frame.contains(point) {
                if index != selectedIndex {
                    onHover(index)
                }
                return
            }
        }
    }

    override func mouseUp(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if let index = activeCards.firstIndex(where: { $0.frame.contains(point) }) {
            onClick(index)
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        if activeCards.indices.contains(selectedIndex) {
            updateFocusRing(for: selectedIndex, animated: false)
        }
    }

    func show(
        tabs: [BrowserTab],
        selectedIndex: Int,
        animateSelection: Bool,
        thumbnails: [String: CachedImage],
        favicons: [String: CachedImage],
        panelSize: NSSize
    ) {
        self.frame = NSRect(origin: .zero, size: panelSize)
        self.pointerLocationOnShow = NSEvent.mouseLocation
        self.hoverEnabled = false
        self.animateSelection = animateSelection
        self.selectedIndex = selectedIndex

        let count = tabs.count
        while cardPool.count < count {
            let card = TabCardView()
            cardPool.append(card)
            addSubview(card)
        }

        let cardWidth = min(
            Metrics.cardWidth,
            (panelSize.width - Metrics.padding * 2 - Metrics.cardSpacing * CGFloat(max(0, count - 1))) / CGFloat(max(1, count))
        )

        activeCards.removeAll(keepingCapacity: true)
        cardByTabID.removeAll(keepingCapacity: true)

        for (index, card) in cardPool.enumerated() {
            if index < count {
                let tab = tabs[index]
                let x = Metrics.padding + CGFloat(index) * (cardWidth + Metrics.cardSpacing)
                let rect = NSRect(x: x, y: Metrics.padding, width: cardWidth, height: Metrics.cardHeight)
                card.isHidden = false
                card.configure(
                    tab: tab,
                    thumbnail: thumbnails[tab.id],
                    favicon: favicons[tab.id],
                    frame: rect
                )
                card.setSelected(index == selectedIndex, animated: false)
                activeCards.append(card)
                cardByTabID[tab.id] = card
            } else {
                card.isHidden = true
                card.clearImages()
            }
        }

        focusRingLayer.isHidden = activeCards.isEmpty
        if activeCards.indices.contains(selectedIndex) {
            updateFocusRing(for: selectedIndex, animated: false)
        }
    }

    func reapplySelectionTransforms() {
        for card in activeCards {
            card.reapplySelectionTransform()
        }
    }

    func select(_ newIndex: Int) {
        guard activeCards.indices.contains(newIndex), newIndex != selectedIndex else { return }
        let oldIndex = selectedIndex
        selectedIndex = newIndex
        let animated = shouldAnimate
        if activeCards.indices.contains(oldIndex) {
            activeCards[oldIndex].setSelected(false, animated: animated)
        }
        activeCards[newIndex].setSelected(true, animated: animated)
        updateFocusRing(for: newIndex, animated: animated)
    }

    func setThumbnails(_ images: [String: CachedImage]) {
        var selectedColorChanged = false
        for (tabID, entry) in images {
            guard let card = cardByTabID[tabID] else { continue }
            card.setThumbnail(entry)
            if activeCards.indices.contains(selectedIndex), activeCards[selectedIndex] === card {
                selectedColorChanged = true
            }
        }
        if selectedColorChanged {
            updateFocusRingColor(for: selectedIndex, animated: false)
        }
    }

    func setThumbnail(_ entry: CachedImage, for tabID: String) {
        guard let card = cardByTabID[tabID] else { return }
        card.setThumbnail(entry)
        if activeCards.indices.contains(selectedIndex), activeCards[selectedIndex] === card {
            updateFocusRingColor(for: selectedIndex, animated: false)
        }
    }

    func setFavicon(_ entry: CachedImage, for tabID: String) {
        guard let card = cardByTabID[tabID] else { return }
        card.setFavicon(entry)
        if activeCards.indices.contains(selectedIndex), activeCards[selectedIndex] === card {
            updateFocusRingColor(for: selectedIndex, animated: false)
        }
    }

    func clear() {
        for card in cardPool {
            card.clearImages()
            card.isHidden = true
        }
        activeCards.removeAll(keepingCapacity: true)
        cardByTabID.removeAll(keepingCapacity: true)
        focusRingLayer.removeAllAnimations()
        focusRingLayer.isHidden = true
        selectedIndex = 0
    }

    private func updateFocusRing(for index: Int, animated: Bool) {
        let card = activeCards[index]
        let baseFrame = card.frame
        // Match the 1.03x scaled selected card bounds + ring outset.
        let scaledW = baseFrame.width * 1.03
        let scaledH = baseFrame.height * 1.03
        let targetFrame = CGRect(
            x: baseFrame.midX - scaledW / 2 - Metrics.ringOutset,
            y: baseFrame.midY - scaledH / 2 - Metrics.ringOutset,
            width: scaledW + Metrics.ringOutset * 2,
            height: scaledH + Metrics.ringOutset * 2
        )
        let targetPos = CGPoint(x: targetFrame.midX, y: targetFrame.midY)
        let targetBounds = CGRect(origin: .zero, size: targetFrame.size)
        let targetColor = effectiveAppearance.resolvedCGColor(card.ringColor)

        if animated {
            let posAnim = SwitcherSpring.make(keyPath: "position")
            posAnim.fromValue = focusRingLayer.presentation()?.position ?? focusRingLayer.position
            posAnim.toValue = targetPos
            focusRingLayer.add(posAnim, forKey: "ringPosition")

            let boundsAnim = SwitcherSpring.make(keyPath: "bounds")
            boundsAnim.fromValue = focusRingLayer.presentation()?.bounds ?? focusRingLayer.bounds
            boundsAnim.toValue = targetBounds
            focusRingLayer.add(boundsAnim, forKey: "ringBounds")

            let colorAnim = CABasicAnimation(keyPath: "borderColor")
            colorAnim.fromValue = focusRingLayer.presentation()?.borderColor ?? focusRingLayer.borderColor
            colorAnim.toValue = targetColor
            colorAnim.duration = 0.2
            focusRingLayer.add(colorAnim, forKey: "ringColor")
        } else {
            focusRingLayer.removeAllAnimations()
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        focusRingLayer.position = targetPos
        focusRingLayer.bounds = targetBounds
        focusRingLayer.borderColor = targetColor
        focusRingLayer.shadowColor = targetColor
        CATransaction.commit()
    }

    private func updateFocusRingColor(for index: Int, animated: Bool) {
        guard activeCards.indices.contains(index) else { return }
        let targetColor = effectiveAppearance.resolvedCGColor(activeCards[index].ringColor)
        CATransaction.begin()
        CATransaction.setDisableActions(!animated)
        focusRingLayer.borderColor = targetColor
        focusRingLayer.shadowColor = targetColor
        CATransaction.commit()
    }
}

final class SwitcherPanel: NSPanel {
    private let switcherView: SwitcherContentView
    private var legacyBorderLayer: CALayer?

    init(onHover: @escaping (Int) -> Void, onClick: @escaping (Int) -> Void) {
        switcherView = SwitcherContentView(onHover: onHover, onClick: onClick)
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: Metrics.panelHeight),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        level = .floating
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        acceptsMouseMovedEvents = true

        if #available(macOS 26, *) {
            let glass = NSGlassEffectView()
            glass.cornerRadius = Metrics.panelRadius
            glass.contentView = switcherView
            contentView = glass
        } else {
            let effect = NSVisualEffectView()
            effect.material = .hudWindow
            effect.blendingMode = .behindWindow
            effect.state = .active
            effect.wantsLayer = true
            effect.layer?.cornerRadius = Metrics.panelRadius
            effect.layer?.cornerCurve = .continuous
            effect.layer?.masksToBounds = true
            effect.addSubview(switcherView)

            let border = CALayer()
            border.cornerRadius = Metrics.panelRadius
            border.cornerCurve = .continuous
            border.borderWidth = 0.5
            border.borderColor = CGColor(gray: 1, alpha: 0.1)
            effect.layer?.addSublayer(border)
            legacyBorderLayer = border
            contentView = effect
        }
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    func present(
        tabs: [BrowserTab],
        selectedIndex: Int,
        animateSelection: Bool,
        thumbnails: [String: CachedImage],
        favicons: [String: CachedImage],
        over browserFrame: NSRect?
    ) {
        let tabCount = tabs.count
        let contentWidth = CGFloat(tabCount) * Metrics.cardWidth
            + CGFloat(max(0, tabCount - 1)) * Metrics.cardSpacing
            + Metrics.padding * 2
        let target = browserFrame ?? NSScreen.main?.visibleFrame ?? .zero
        let maxWidth = min(target.width - 40, 1_200)
        let width = min(contentWidth, maxWidth)
        let size = NSSize(width: width, height: Metrics.panelHeight)

        setContentSize(size)
        setFrameOrigin(NSPoint(
            x: target.midX - width / 2,
            y: target.midY - size.height / 2 + target.height * 0.08
        ))
        if let legacyBorderLayer {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            legacyBorderLayer.frame = CGRect(origin: .zero, size: size)
            CATransaction.commit()
        }

        switcherView.show(
            tabs: tabs,
            selectedIndex: selectedIndex,
            animateSelection: animateSelection,
            thumbnails: thumbnails,
            favicons: favicons,
            panelSize: size
        )
        makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        contentView?.layoutSubtreeIfNeeded()
        switcherView.reapplySelectionTransforms()
    }

    /// Prepares and lays out the switcher panel offscreen for headless UI tests without activating
    /// the app or ordering the panel on screen.
    func presentOffscreenForTesting(
        tabs: [BrowserTab],
        selectedIndex: Int,
        animateSelection: Bool = false,
        thumbnails: [String: CachedImage] = [:],
        favicons: [String: CachedImage] = [:],
        over browserFrame: NSRect = NSRect(x: 0, y: 0, width: 1440, height: 900)
    ) {
        let tabCount = tabs.count
        let contentWidth = CGFloat(tabCount) * Metrics.cardWidth
            + CGFloat(max(0, tabCount - 1)) * Metrics.cardSpacing
            + Metrics.padding * 2
        let maxWidth = min(browserFrame.width - 40, 1_200)
        let width = min(contentWidth, maxWidth)
        let size = NSSize(width: width, height: Metrics.panelHeight)

        setContentSize(size)
        setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        if let legacyBorderLayer {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            legacyBorderLayer.frame = CGRect(origin: .zero, size: size)
            CATransaction.commit()
        }

        switcherView.show(
            tabs: tabs,
            selectedIndex: selectedIndex,
            animateSelection: animateSelection,
            thumbnails: thumbnails,
            favicons: favicons,
            panelSize: size
        )
        contentView?.layoutSubtreeIfNeeded()
        switcherView.reapplySelectionTransforms()
    }

    func select(_ index: Int) {
        switcherView.select(index)
    }

    func setThumbnails(_ images: [String: CachedImage]) {
        switcherView.setThumbnails(images)
    }

    func setThumbnail(_ entry: CachedImage, for tabID: String) {
        switcherView.setThumbnail(entry, for: tabID)
    }

    func setFavicon(_ entry: CachedImage, for tabID: String) {
        switcherView.setFavicon(entry, for: tabID)
    }

    func hideAndClear() {
        orderOut(nil)
        switcherView.clear()
    }
}

/// Frontmost on-screen Helium window; the window list is ordered front to back.
func frontmostHeliumWindow() -> (id: CGWindowID, frame: NSRect)? {
    guard let window = frontmostHeliumCGWindow(),
          let desktopTop = NSScreen.screens.first?.frame.maxY else { return nil }
    // CoreGraphics uses a top-left origin; AppKit uses bottom-left.
    let frame = window.bounds
    return (window.id, NSRect(x: frame.minX, y: desktopTop - frame.maxY, width: frame.width, height: frame.height))
}

/// Frontmost normal-level Helium window in CoreGraphics (top-left origin) coordinates.
func frontmostHeliumCGWindow() -> (id: CGWindowID, bounds: CGRect)? {
    guard let (pid, windows) = heliumWindowList() else { return nil }
    return HeliumWindowSelection.frontmostNormalWindow(in: windows, ownerPID: pid)
}

func heliumScreenWindows() -> HeliumWindowSelection.ScreenWindows {
    guard let (pid, windows) = heliumWindowList() else { return .init(frontmostNormal: nil, floating: []) }
    return HeliumWindowSelection.screenWindows(in: windows, ownerPID: pid)
}

private func heliumWindowList() -> (pid_t, [[String: Any]])? {
    guard let app = NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == HeliumBridge.bundleID }),
          let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return nil }
    return (app.processIdentifier, windows)
}
