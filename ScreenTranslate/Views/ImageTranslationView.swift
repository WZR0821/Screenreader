import SwiftUI
import CoreText

struct ImageTranslationView: View {
    let data: Data
    let result: TranslationResult
    var isWorking: Bool
    let review: (ImageTranslationLayout.Item) -> Void
    @Environment(\.appTheme) private var theme
    @State private var image: UIImage?
    @State private var pixels: ImageOverlayPalette.Pixels?
    @State private var failed = false
    @State private var showsOriginal = false
    @State private var expanded = false
    @State private var pendingReview: ImageTranslationLayout.Item?
    @State private var overflowItems: [ImageTranslationLayout.Item] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(!showsOriginal && !overflowItems.isEmpty ? "点按省略号展开译文" : "点按译文核对").font(.caption).foregroundStyle(.secondary)
                Spacer(minLength: 4)
                Button { showsOriginal.toggle() } label: {
                    Label(showsOriginal ? "显示译文" : "查看原图", systemImage: showsOriginal ? "character.bubble" : "photo")
                        .font(.caption).frame(minHeight: 44)
                }.accessibilityIdentifier("imageOriginalToggle").accessibilityValue(showsOriginal ? "原图" : "译文")
                Button { expanded = true } label: {
                    Image(systemName: "arrow.up.left.and.arrow.down.right").frame(width: 44, height: 44)
                }.accessibilityLabel("放大原图直译").accessibilityIdentifier("expandImageTranslation")
                    .disabled(image == nil)
            }.buttonStyle(.plain).foregroundStyle(.secondary)
            if let image {
                ImageTranslationCanvas(image: image, pixels: pixels, items: ImageTranslationLayout.items(in: result),
                    original: showsOriginal, reader: theme.settings.reader, target: result.target,
                    enabled: !isWorking, overflowChanged: { overflowItems = $0 }, tapped: review)
                    .aspectRatio(image.size, contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.primary.opacity(0.06)))
                    .accessibilityIdentifier("imageTranslationCanvas")
                    .accessibilityHidden(expanded)
                if !showsOriginal && !overflowItems.isEmpty {
                    VStack(alignment: .leading, spacing: 0) {
                        Text("展开完整译文").font(.subheadline.weight(.semibold))
                        ForEach(overflowItems) { item in
                            Button { review(item) } label: {
                                HStack {
                                    Text(item.original).lineLimit(1)
                                    Spacer()
                                    Image(systemName: "chevron.right").font(.caption)
                                }.frame(minHeight: 44).contentShape(Rectangle())
                            }
                            .accessibilityLabel("展开译文，" + item.original)
                            .accessibilityIdentifier("expandImageText-" + item.id)
                        }
                    }.disabled(isWorking)
                }
            } else if failed {
                ContentUnavailableView("原图暂时无法显示", systemImage: "photo", description: Text("可切换到阅读查看完整译文。"))
            } else {
                ProgressView("正在准备原图").frame(maxWidth: .infinity, minHeight: 160)
            }
        }
        .task(id: data) {
            image = nil; pixels = nil; overflowItems = []; failed = false
            let prepared = await Task.detached(priority: .userInitiated) { () -> (SourceImagePresentation?, ImageOverlayPalette.Pixels?) in
                let presentation = SourceImagePresentation.prepare(data)
                return (presentation, presentation.flatMap { ImageOverlayPalette.Pixels(data: $0.data) })
            }.value
            guard !Task.isCancelled else { return }
            image = prepared.0.flatMap { UIImage(data: $0.data) }; pixels = prepared.1; failed = image == nil
        }
        .fullScreenCover(isPresented: $expanded, onDismiss: {
            if let item = pendingReview { pendingReview = nil; review(item) }
        }) {
            if let image {
                NavigationStack {
                    ZoomedTranslationImage(image: image, pixels: pixels, items: ImageTranslationLayout.items(in: result),
                        original: showsOriginal, reader: theme.settings.reader, target: result.target,
                        enabled: !isWorking) { item in pendingReview = item; expanded = false }
                        .background(Theme.background)
                        .navigationTitle("原图直译").navigationBarTitleDisplayMode(.inline)
                        .safeAreaInset(edge: .bottom) {
                            Text("双指缩放，双击还原 · 点按译文核对")
                                .font(.caption).foregroundStyle(.secondary).padding(12).frame(maxWidth: .infinity).floatingBar()
                        }
                        .toolbar {
                            ToolbarItem(placement: .topBarLeading) {
                                Button(showsOriginal ? "显示译文" : "查看原图") { showsOriginal.toggle() }
                                    .accessibilityIdentifier("zoomOriginalToggle")
                            }
                            ToolbarItem(placement: .confirmationAction) {
                                Button("完成") { expanded = false }.accessibilityIdentifier("closeImageTranslation")
                            }
                        }
                }.imageHandoffPresentation()
            }
        }
    }
}

struct ImageTranslationCanvas: UIViewRepresentable {
    let image: UIImage
    var pixels: ImageOverlayPalette.Pixels?
    let items: [ImageTranslationLayout.Item]
    let original: Bool
    let reader: ReaderPreferences
    let target: String
    let enabled: Bool
    var overflowChanged: (([ImageTranslationLayout.Item]) -> Void)? = nil
    let tapped: (ImageTranslationLayout.Item) -> Void
    func makeUIView(context: Context) -> ImageTranslationCanvasView { ImageTranslationCanvasView() }
    func updateUIView(_ view: ImageTranslationCanvasView, context: Context) {
        view.overflowChanged = overflowChanged
        view.configure(image: image, pixels: pixels, items: items, original: original, reader: reader, target: target,
                       enabled: enabled, tapped: tapped)
    }
}

/// The picture with its translation. 2.3 draws in four layers: the picture;
/// the source text lifted off it (`ImageOverlayScene.patch`); while the
/// picture is read, a light sweep and then a soft mark on every line found;
/// and the translations, set straight onto the rebuilt background.
/// Container holding the erased-background patch and translated text tiles so a
/// single dividing-line mask reveals the original photo above the line and the
/// translation below it. When `revealFromY` is nil (sharing, tests, reader) no
/// mask is applied.
private final class SplitOverlayMaskView: UIView {
    private let maskLayer = CALayer()
    var revealFromY: CGFloat? {
        didSet { updateMask() }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        maskLayer.backgroundColor = UIColor.black.cgColor
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        updateMask()
    }

    func updateMask() {
        guard let revealFromY else {
            if layer.mask != nil { layer.mask = nil }
            return
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let clamped = min(max(0, revealFromY), bounds.height)
        maskLayer.frame = CGRect(x: 0, y: clamped, width: bounds.width, height: max(0, bounds.height - clamped))
        if layer.mask !== maskLayer { layer.mask = maskLayer }
        CATransaction.commit()
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        if let revealFromY, point.y < revealFromY { return nil }
        return super.hitTest(point, with: event)
    }
}

final class ImageTranslationCanvasView: UIView {
    private let photo = UIImageView()
    private let overlayContainer = SplitOverlayMaskView()
    private let patch = UIImageView()
    private let effects = ImageReadingEffectsView()
    private var tiles: [ImageTranslationTile] = []
    private var items: [ImageTranslationLayout.Item] = []
    private var pixels: ImageOverlayPalette.Pixels?
    private var scene = ImageOverlayScene.empty
    private var generation = 0
    private var job: Task<Void, Never>?
    private var original = false
    private var tapped: ((ImageTranslationLayout.Item) -> Void)?
    var overflowChanged: (([ImageTranslationLayout.Item]) -> Void)?
    private var overflowItems: [ImageTranslationLayout.Item] = []
    /// Everything at once and without animation (sharing, the document, tests).
    var immediate = false
    var preparedScene: ImageOverlayScene?
    private var animates: Bool { !immediate && window != nil && !UIAccessibility.isReduceMotionEnabled }

    override init(frame: CGRect) {
        super.init(frame: frame)
        addSubview(photo)
        addSubview(overlayContainer)
        overlayContainer.addSubview(patch)
        addSubview(effects)
        clipsToBounds = true
        photo.contentMode = .scaleToFill; photo.isAccessibilityElement = false
        patch.contentMode = .scaleToFill; patch.isUserInteractionEnabled = false; patch.isAccessibilityElement = false
        effects.isUserInteractionEnabled = false
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Sets the canvas-space Y below which translated patches/tiles are visible.
    /// Pass `nil` to show the full translation unmasked (e.g. for sharing).
    func setRevealLineY(_ y: CGFloat?) {
        overlayContainer.revealFromY = y
    }

    /// - Parameters:
    ///   - scan: shared OCR timeline for the photo, text highlights and caption.
    ///   - highlights: lines read so far, marked until their translation arrives.
    func configure(image: UIImage, pixels: ImageOverlayPalette.Pixels? = nil, items: [ImageTranslationLayout.Item], original: Bool,
                   reader: ReaderPreferences, target: String, enabled: Bool, scan: OCRScan? = nil,
                   theme: AppTheme = AppTheme(), reduceMotion: Bool = false,
                   highlights: [OCRTextBox] = [], tapped: @escaping (ImageTranslationLayout.Item) -> Void) {
        photo.image = image; self.tapped = tapped
        let toggled = self.original != original
        self.original = original
        if self.items != items || self.pixels != pixels { rebuild(items: items, pixels: pixels) }
        for tile in tiles {
            tile.isEnabled = enabled
            tile.showFurigana = reader.showJapaneseFurigana && JapaneseFurigana.isJapanese(target: target)
        }
        applyVisibility(animated: toggled && animates)
        effects.update(scan: scan, highlights: highlights, theme: theme, resultVisible: !original,
                       reduced: reduceMotion || immediate || UIAccessibility.isReduceMotionEnabled)
        setNeedsLayout()
    }

    private func rebuild(items: [ImageTranslationLayout.Item], pixels: ImageOverlayPalette.Pixels?) {
        let previous = tiles
        self.items = items; self.pixels = pixels
        generation += 1; job?.cancel()
        scene = .empty
        tiles = items.map { item in
            let tile = ImageTranslationTile(item: item)
            tile.addTarget(self, action: #selector(selectTile(_:)), for: .touchUpInside)
            tile.isHidden = true   // joins the view once shown (`setShown`)
            return tile
        }
        // The previous translation (the system's first one, say) fades out
        // while the next is read.
        if animates, !previous.isEmpty {
            UIView.animate(withDuration: 0.2, animations: { previous.forEach { $0.alpha = 0 } },
                           completion: { _ in previous.forEach { $0.removeFromSuperview() } })
        } else {
            previous.forEach { $0.removeFromSuperview() }
        }
        guard !items.isEmpty else {
            scene = .empty
            fade(patch, to: nil)
            return
        }
        if !immediate, pixels != nil {
            // Reading the picture takes a moment on a long screenshot: do it
            // off the main thread, then bring the translation in.
            let id = generation
            job = Task.detached(priority: .userInitiated) { [items, pixels] in
                let scene = ImageOverlayScene.prepare(pixels: pixels, items: items)
                guard !Task.isCancelled else { return }
                await MainActor.run { [weak self] in
                    guard let self, self.generation == id else { return }
                    self.apply(scene, reveal: true)
                }
            }
        } else {
            apply(preparedScene ?? ImageOverlayScene.prepare(pixels: pixels, items: items), reveal: false)
        }
    }

    private func apply(_ scene: ImageOverlayScene, reveal: Bool) {
        self.scene = scene
        let erased = scene.patch != nil
        for (index, tile) in tiles.enumerated() where index < scene.surfaces.count {
            tile.configure(surface: scene.surfaces[index], erased: erased && scene.surfaces[index]?.lifted == true,
                           bold: scene.bold[index], unchanged: scene.unchanged[index], room: scene.rooms[index])
        }
        let image = scene.patch.map { UIImage(cgImage: $0) }
        setNeedsLayout(); layoutIfNeeded()
        // The translations are there now: VoiceOver reads the new page.
        defer { if window != nil { UIAccessibility.post(notification: .layoutChanged, argument: nil) } }
        guard reveal, animates else {
            patch.image = image
            for tile in tiles { tile.alpha = 1 }
            applyVisibility(animated: false)
            return
        }
        fade(patch, to: image)
        applyVisibility(animated: false)
        // The translations come in line after line, top to bottom.
        let reduce = UIAccessibility.isReduceMotionEnabled
        let order = tiles.enumerated().sorted { $0.element.frame.minY < $1.element.frame.minY }
        for (rank, entry) in order.enumerated() where !entry.element.isHidden {
            let tile = entry.element
            tile.alpha = 0
            if !reduce { tile.transform = CGAffineTransform(scaleX: 0.97, y: 0.97).translatedBy(x: 0, y: 3) }
            UIView.animate(withDuration: 0.32, delay: reduce ? 0 : min(Double(rank) * 0.018, 0.35),
                           options: [.curveEaseOut, .allowUserInteraction]) {
                tile.alpha = 1; tile.transform = .identity
            }
        }
    }

    private func fade(_ view: UIImageView, to image: UIImage?) {
        guard animates, view.image !== image else { view.image = image; return }
        UIView.transition(with: view, duration: 0.3, options: [.transitionCrossDissolve, .allowUserInteraction]) { view.image = image }
    }

    /// Whether item `index` shows now: 显示译文 and the picture read. A piece
    /// the picture keeps as it is (a number, a name) shows as a clear tile:
    /// nothing drawn, still there to tap for review and for VoiceOver.
    /// Always asked of the current state:
    /// an animation that ends after a newer translation arrived must not
    /// hide it (2.3 fix: the 识图 result sometimes never appeared).
    private func shows(_ index: Int) -> Bool {
        !original && !scene.isEmpty
    }

    /// 查看原图 / 显示译文: the lifted text and the translations go together.
    private func applyVisibility(animated: Bool) {
        let patchAlpha: CGFloat = original ? 0 : 1
        isAccessibilityElement = original
        accessibilityLabel = original ? "原始图片" : nil
        guard animated else {
            patch.alpha = patchAlpha
            for (index, tile) in tiles.enumerated() {
                setShown(tile, shows(index))
                if shows(index), tile.alpha == 0, tile.transform == .identity { tile.alpha = 1 }
            }
            accessibilityElements = original ? [] : tiles.filter { !$0.isHidden }
            return
        }
        // The page switches at once, for VoiceOver and tests as much as for
        // taps; only what is seen fades. Translations going away leave a
        // picture of themselves behind, a bare layer outside the view and
        // accessibility tree, that fades out; translations coming back fade in.
        var ghosts: [CALayer] = []
        for (index, tile) in tiles.enumerated() {
            if shows(index) {
                if tile.isHidden { tile.alpha = 0 }
                setShown(tile, true)
            } else {
                if !tile.isHidden, tile.alpha > 0, tile.bounds.width > 0, tile.bounds.height > 0 {
                    let picture = UIGraphicsImageRenderer(bounds: tile.bounds).image { tile.layer.render(in: $0.cgContext) }
                    let ghost = CALayer()
                    ghost.contents = picture.cgImage; ghost.contentsScale = picture.scale
                    ghost.frame = tile.frame; ghost.opacity = Float(tile.alpha)
                    layer.insertSublayer(ghost, above: tile.layer); ghosts.append(ghost)
                }
                setShown(tile, false)
            }
        }
        accessibilityElements = original ? [] : tiles.filter { !$0.isHidden }
        UIAccessibility.post(notification: .layoutChanged, argument: nil)
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.25)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeInEaseOut))
        CATransaction.setCompletionBlock { ghosts.forEach { $0.removeFromSuperlayer() } }
        ghosts.forEach { $0.opacity = 0 }
        CATransaction.commit()
        UIView.animate(withDuration: 0.25, delay: 0, options: [.curveEaseInOut, .allowUserInteraction]) {
            self.patch.alpha = patchAlpha
            for tile in self.tiles where !tile.isHidden { tile.alpha = 1 }
        }
    }

    /// A translation not shown leaves the view tree, as in 2.2: UI tests (and
    /// some assistive tools) still list a hidden view that has an identifier.
    private func setShown(_ tile: ImageTranslationTile, _ shown: Bool) {
        tile.isHidden = !shown
        tile.isAccessibilityElement = shown; tile.accessibilityElementsHidden = !shown
        if shown, tile.superview !== overlayContainer { overlayContainer.addSubview(tile) }
        if !shown, tile.superview === overlayContainer { tile.removeFromSuperview() }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        photo.frame = bounds; overlayContainer.frame = bounds; patch.frame = bounds; effects.frame = bounds
        layoutTiles()
        var overflow: [ImageTranslationLayout.Item] = []
        for tile in tiles where !tile.isHidden {
            // A piece kept as it is draws nothing, so it never needs opening.
            if overflowChanged != nil, !tile.kept, tile.fitted?.truncated == true { overflow.append(tile.item) }
        }
        if overflowItems != overflow {
            overflowItems = overflow
            // UIKit may lay out while SwiftUI is updating the representable.
            DispatchQueue.main.async { [weak self] in
                guard let self, overflowItems == overflow else { return }
                overflowChanged?(overflow)
            }
        }
    }

    /// Vision bounds hug the glyphs; each tile adds a margin in proportion to
    /// the source line and, since 2.3, the background its translation may run
    /// on into. Lines set alike share one size and, down a list, one left
    /// edge (`ImageOverlayTypography.harmonized`, `sharedLeftEdges`).
    private func layoutTiles() {
        let placements = ImageTranslationLayout.placements(for: tiles.map(\.item), in: bounds.size,
                                                            rooms: tiles.map { $0.room ?? .none })
        let lines = tiles.enumerated().map { index, tile -> ImageOverlayTypography.Kind? in
            let placement = placements[index]
            guard !tile.item.vertical, !(index < scene.unchanged.count && scene.unchanged[index]),
                  let size = tile.naturalSize(at: placement.local) else { return nil }
            return .init(line: placement.line, size: size, heading: tile.item.heading, background: tile.surface?.background,
                         bold: tile.bold, left: placement.text.minX, leading: placement.alignment == .leading,
                         columnLeft: tile.item.columnLeft.map { $0 * bounds.width })
        }
        let sizes = ImageOverlayTypography.harmonized(lines)
        let edges = ImageOverlayTypography.sharedLeftEdges(lines, tolerance: max(2, bounds.width * 0.012))
        for (index, tile) in tiles.enumerated() {
            let placement = edges[index].map { placements[index].starting(at: $0, in: bounds.size) } ?? placements[index]
            tile.frame = placement.tile; tile.placement = placement.local
            tile.preferredSize = sizes[index]
        }
        #if DEBUG
        // UI tests read how each translation was set.
        if DebugFixtures.enabled && ProcessInfo.processInfo.arguments.contains("--fixture-overlay-metrics") {
            for (index, tile) in tiles.enumerated() {
                tile.accessibilityValue = String(format: "line %.1f natural %.1f size %.1f bold %@ left %.1f",
                    placements[index].line, lines[index]?.size ?? 0, tile.fitted?.fontSize ?? 0, tile.bold ? "yes" : "no",
                    tile.frame.minX + (tile.placement?.text.minX ?? 0))
            }
        }
        #endif
    }

    @objc private func selectTile(_ tile: ImageTranslationTile) { tapped?(tile.item) }
}

/// All layers share the photo's zoom and Vision coordinates. The clear
/// tail is a hole in the veil, so it reveals original pixels without tint.
final class ImageReadingEffectsView: UIView {
    private let veil = CAGradientLayer()
    private let line = CALayer()
    private var marks: [CAShapeLayer] = []
    private var boxes: [OCRTextBox] = []
    private var scan: OCRScan?
    private var reduced = false
    private var shade = UIColor.clear
    private var ticker: CADisplayLink?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isAccessibilityElement = false
        isHidden = true
        clipsToBounds = true
        layer.addSublayer(veil)
        layer.addSublayer(line)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func update(scan next: OCRScan?, highlights: [OCRTextBox], theme: AppTheme, resultVisible: Bool, reduced: Bool) {
        guard let next else {
            guard scan != nil else { return }
            scan = nil
            stopTicker()
            // Stop the line at its presented position. A result owns the
            // canvas immediately; failure or cancellation fades in place.
            if resultVisible || reduced {
                clearLayers()
            } else {
                UIView.animate(withDuration: StopLineMotion.squeeze, animations: { self.alpha = 0 }) { [weak self] _ in
                    guard let self, self.scan == nil else { return }
                    self.clearLayers()
                }
            }
            return
        }
        let newShade = UIColor(rgb: theme.upperBackgroundRGB)
        guard next != scan || reduced != self.reduced || newShade != shade else { return }
        scan = next
        self.reduced = reduced
        shade = newShade
        layer.removeAllAnimations()
        alpha = 1
        isHidden = false
        line.backgroundColor = theme.scanLineUIColor.cgColor
        marks.forEach { $0.removeFromSuperlayer() }
        boxes = OCRScan.rows(highlights)
        marks = boxes.map { box in
            let mark = CAShapeLayer()
            mark.fillColor = theme.scanLineUIColor.withAlphaComponent(0.20).cgColor
            mark.strokeColor = theme.scanLineUIColor.cgColor
            mark.shadowColor = theme.upperTextUIColor.cgColor
            mark.shadowOpacity = 0.6
            mark.shadowRadius = 3
            mark.shadowOffset = .zero
            layer.insertSublayer(mark, below: line)
            if !reduced, let found = next.recognized {
                let when = CACurrentMediaTime() + next.delay(for: box) + found.timeIntervalSinceNow
                let appear = CABasicAnimation(keyPath: "opacity")
                appear.fromValue = 0
                appear.toValue = 1
                appear.duration = OCRScan.lightUp
                appear.beginTime = when
                appear.fillMode = .backwards
                mark.add(appear, forKey: "appear")
                let pulse = CABasicAnimation(keyPath: "opacity")
                pulse.fromValue = 1
                pulse.toValue = 0.45
                pulse.duration = 0.9
                pulse.autoreverses = true
                pulse.repeatCount = .infinity
                pulse.beginTime = when + OCRScan.lightUp
                pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                mark.add(pulse, forKey: "pulse")
            }
            return mark
        }
        setNeedsLayout()
        startTicker()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        veil.frame = bounds
        for (mark, box) in zip(marks, boxes) {
            let rect = CGRect(x: box.x * bounds.width, y: (1 - box.y - box.height) * bounds.height,
                              width: box.width * bounds.width, height: box.height * bounds.height).insetBy(dx: -3, dy: -2)
            mark.frame = bounds
            mark.path = UIBezierPath(roundedRect: rect, cornerRadius: min(6, rect.height * 0.3)).cgPath
            mark.shadowPath = mark.path
        }
        CATransaction.commit()
        drawPass()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        startTicker()
    }

    private func clearLayers() {
        isHidden = true
        marks.forEach { $0.removeFromSuperlayer() }
        marks.removeAll()
        boxes.removeAll()
    }

    private func stopTicker() {
        ticker?.invalidate()
        ticker = nil
    }

    private func startTicker() {
        stopTicker()
        guard window != nil, scan != nil, !reduced else { return }
        let link = CADisplayLink(target: self, selector: #selector(drawPass))
        link.add(to: .main, forMode: .common)
        ticker = link
    }

    @objc private func drawPass() {
        guard let scan, !bounds.isEmpty else { return }
        let now = Date()
        let sinceRecognition = scan.recognized.map { now.timeIntervalSince($0) }
        let done = reduced || (sinceRecognition ?? 0) >= OCRScan.finish
        let p = scan.position(at: now)
        let y = p.fraction * bounds.height
        let tail = OCRScan.trail / bounds.height
        let progress = reduced && sinceRecognition != nil ? 1.0
            : min(1, max(0, ((sinceRecognition ?? 0) - OCRScan.travel) / OCRScan.lightUp))
        let dark = shade.withAlphaComponent(0.82 - 0.27 * progress)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        line.isHidden = done
        if done {
            stopTicker()
            veil.locations = nil
            veil.colors = [dark.cgColor, dark.cgColor]
            return
        }
        line.frame = CGRect(x: 0, y: y - 1.25, width: bounds.width, height: 2.5)
        line.opacity = Float(1 - progress)
        // Clip a 90 pt trailing ramp at either edge without stretching it.
        let behind = p.downward ? p.fraction : 1 - p.fraction
        let distance = min(tail, behind)
        let light = dark.withAlphaComponent(dark.cgColor.alpha * progress)
        let far = dark.withAlphaComponent(dark.cgColor.alpha * (progress + (1 - progress) * distance / tail))
        veil.startPoint = CGPoint(x: 0.5, y: p.downward ? 0 : 1)
        veil.endPoint = CGPoint(x: 0.5, y: p.downward ? 1 : 0)
        veil.colors = [far.cgColor, far.cgColor, light.cgColor, dark.cgColor, dark.cgColor]
        veil.locations = [0, NSNumber(value: behind - distance), NSNumber(value: behind),
                          NSNumber(value: behind), 1]
    }
}

final class ImageTranslationTile: UIControl {
    let item: ImageTranslationLayout.Item
    var showFurigana = false { didSet { if oldValue != showFurigana { invalidateFit(natural: true) } } }
    /// Measured from the tile's own corner.
    var placement: ImageTranslationLayout.Placement? { didSet { if oldValue != placement { invalidateFit(natural: true) } } }
    /// Colours of the screenshot under this item; nil until the image is read.
    private(set) var palette: ImageOverlayPalette?
    private(set) var surface: ImageTextEraser.Surface?
    /// The source text under this tile has been lifted off the picture, so
    /// the tile itself stays transparent.
    private(set) var erased = false
    private(set) var bold = false
    /// The translation is the source itself: the picture shows through.
    private(set) var kept = false
    private(set) var room: ImageOverlayRoom.Room?
    /// The size shared with lines set alike (`layoutTiles`); nil keeps
    /// this line's own.
    var preferredSize: CGFloat? { didSet { if oldValue != preferredSize { invalidateFit(natural: false) } } }
    private var cachedFit: ImageOverlayTypography.Fitted?
    private var cachedNatural: (placement: ImageTranslationLayout.Placement, size: CGFloat?)?
    private func invalidateFit(natural: Bool = true) {
        cachedFit = nil
        if natural { cachedNatural = nil }
        setNeedsDisplay()
    }
    private func fit(_ placement: ImageTranslationLayout.Placement?, preferredSize: CGFloat?) -> ImageOverlayTypography.Fitted? {
        guard let placement, placement.tile.width > 0, placement.tile.height > 0 else { return nil }
        let ink = palette.map { UIColor(rgb: $0.ink) } ?? UIColor.label.resolvedColor(with: traitCollection)
        return ImageOverlayTypography.fitted(item: item, placement: placement, color: ink,
                                             annotations: showFurigana ? readings : [], bold: bold, preferredSize: preferredSize)
    }
    var fitted: ImageOverlayTypography.Fitted? {
        if let cachedFit { return cachedFit }
        let fit = fit(placement, preferredSize: preferredSize)
        cachedFit = fit
        return fit
    }
    /// The size this line fits at on its own at `placement` (measured from
    /// the tile's corner).
    func naturalSize(at placement: ImageTranslationLayout.Placement) -> CGFloat? {
        if let cachedNatural, cachedNatural.placement == placement { return cachedNatural.size }
        let size = fit(placement, preferredSize: nil)?.fontSize
        cachedNatural = (placement, size)
        return size
    }
    private lazy var readings = JapaneseFurigana.annotations(for: item.text)
    init(item: ImageTranslationLayout.Item) {
        self.item = item; super.init(frame: .zero)
        isOpaque = false; backgroundColor = .systemBackground
        layer.cornerRadius = 2; clipsToBounds = true; contentMode = .redraw
        isAccessibilityElement = true; accessibilityTraits = .button
        accessibilityLabel = item.text
        accessibilityHint = "查看完整译文并核对原文"
        accessibilityIdentifier = "imageTranslationBlock-\(item.id)"
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: ImageTranslationTile, _: UITraitCollection) in view.invalidateFit(natural: true) }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(surface: ImageTextEraser.Surface?, erased: Bool, bold: Bool, unchanged: Bool, room: ImageOverlayRoom.Room) {
        self.surface = surface; self.erased = erased; self.bold = bold; self.room = room; kept = unchanged
        palette = surface.map { ImageOverlayPalette(background: $0.background, ink: $0.ink) }
        // Without a rebuilt background the tile still covers the source text
        // in the picture's own colour, as before 2.3.
        backgroundColor = erased || kept ? .clear : (palette.map { UIColor(rgb: $0.background) } ?? .systemBackground)
        invalidateFit(natural: true)
    }

    override func draw(_ rect: CGRect) {
        guard !kept, let context = UIGraphicsGetCurrentContext(), let fitted else { return }
        func drawText() {
            context.saveGState(); context.textMatrix = .identity
            // CoreText draws upwards from the bottom-left corner of the frame's path.
            context.translateBy(x: fitted.rect.minX, y: fitted.rect.maxY); context.scaleBy(x: 1, y: -1)
            CTFrameDraw(fitted.frame, context); context.restoreGState()
        }
        if let surface, surface.busy {
            // On a photo or a pattern: a soft halo in the background colour,
            // as manga translators outline their text, keeps it readable. The
            // glyphs are drawn once, inside two layers that each cast the
            // halo, so the halo is strong without the strokes thickening.
            let halo = UIColor(rgb: surface.background).withAlphaComponent(0.9).cgColor
            let blur = max(2, fitted.fontSize * 0.28)
            context.saveGState()
            context.setShadow(offset: .zero, blur: blur, color: halo)
            context.beginTransparencyLayer(auxiliaryInfo: nil)
            context.setShadow(offset: .zero, blur: blur, color: halo)
            context.beginTransparencyLayer(auxiliaryInfo: nil)
            drawText()
            context.endTransparencyLayer()
            context.endTransparencyLayer()
            context.restoreGState()
        } else {
            drawText()
        }
        if fitted.truncated {
            // At the end of the text, not of the tile: since 2.3 a tile also
            // holds the background its text may run on into.
            let area = fitted.rect.intersection(bounds).isNull ? bounds : fitted.rect.intersection(bounds)
            let height = min(14, area.height), width = min(22, area.width)
            let badge = CGRect(x: area.maxX - width, y: area.maxY - height, width: width, height: height)
            UIColor(rgb: .hex(0x244a80)).setFill()
            UIBezierPath(roundedRect: badge, cornerRadius: height / 3).fill()
            let diameter = min(3, width / 6, height / 3)
            UIColor.white.setFill()
            for offset in -1...1 {
                let x = badge.midX + CGFloat(offset) * diameter * 1.7 - diameter / 2
                context.fillEllipse(in: CGRect(x: x, y: badge.midY - diameter / 2, width: diameter, height: diameter))
            }
        }
    }
}

enum ImageOverlayTypography {
    /// A translation of a few source lines that has as many sentences or
    /// fewer: one sentence a line, as the source had it, instead of a break
    /// in the middle of a word.
    static func sentenceLines(_ text: String, rows: Int) -> String {
        guard rows >= 2, !text.contains("\n") else { return text }
        var pieces: [String] = [], current = ""
        let characters = Array(text)
        for (index, character) in characters.enumerated() {
            current.append(character)
            let next = index + 1 < characters.count ? characters[index + 1] : nil
            let ends = "。！？".contains(character) || (".!?".contains(character) && (next == nil || next == " "))
            if ends {
                let piece = current.trimmingCharacters(in: .whitespaces)
                // A step number belongs to its instruction, never on a row of its own.
                if character == ".", next == " ", piece.count > 1, piece.dropLast().allSatisfy(\.isNumber) { continue }
                if !piece.isEmpty { pieces.append(piece) }
                current = ""
            }
        }
        let rest = current.trimmingCharacters(in: .whitespaces)
        if !rest.isEmpty { pieces.append(rest) }
        guard pieces.count >= 2, pieces.count <= rows else { return text }
        return pieces.joined(separator: "\n")
    }

    /// One translated line as `harmonized` sees it.
    struct Kind: Equatable {
        /// One source line across the reading direction.
        var line: CGFloat
        /// The size the translation fits at on its own.
        var size: CGFloat
        var heading: Bool
        /// The rebuilt background under it; nil when nothing was lifted.
        var background: ThemeRGB?
        var bold: Bool
        /// Where the source text starts, and whether it is set from there.
        var left: CGFloat = 0
        var leading = false
        var columnLeft: CGFloat? = nil
    }

    /// Lines set alike in the source keep one size in the translation, as a
    /// text block does in manga translators, instead of each line taking
    /// whatever its own box suggests. Alike: on the same background, in the
    /// same weight, headings apart, boxes within 30% of each other in height
    /// (“Orange juice” has descenders and a box a quarter taller than “Tea”,
    /// in the same type). A line taken for a heading that is no taller and
    /// no heavier than the plain lines beside it joins them: reading the
    /// layout calls a short row of a list a heading now and then. The group
    /// takes the largest size any of its lines fits at on its own — a
    /// recognised box only ever cuts a line short, never makes it taller. A
    /// line whose translation does not fit at that size still shrinks.
    /// - Returns: per line, the size to set it at; nil keeps its own.
    static func harmonized(_ lines: [Kind?]) -> [CGFloat?] {
        var output = [CGFloat?](repeating: nil, count: lines.count)
        for group in groups(lines) where group.count >= 2 {
            let size = group.compactMap { lines[$0]?.size }.max()
            for index in group { output[index] = size }
        }
        return output
    }

    /// Left-aligned lines of one group that start within `tolerance` of each
    /// other start at one edge, the middle of theirs: a recognised box starts
    /// a point or two off the ink, which shows down a list.
    static func sharedLeftEdges(_ lines: [Kind?], tolerance: CGFloat) -> [CGFloat?] {
        var output = lines.map { $0?.columnLeft }
        for group in groups(lines) {
            let starts = group.filter { lines[$0]?.leading == true && output[$0] == nil }.sorted { lines[$0]!.left < lines[$1]!.left }
            var first = 0
            while first < starts.count {
                var last = first
                while last + 1 < starts.count, lines[starts[last + 1]]!.left - lines[starts[first]]!.left <= tolerance { last += 1 }
                let cluster = starts[first...last]
                if cluster.count >= 2 {
                    let lefts = cluster.map { lines[$0]!.left }.sorted()
                    for index in cluster { output[index] = lefts[lefts.count / 2] }
                }
                first = last + 1
            }
        }
        return output
    }

    /// The lines set alike, as `harmonized` describes.
    static func groups(_ lines: [Kind?]) -> [[Int]] {
        func alike(_ a: ThemeRGB?, _ b: ThemeRGB?) -> Bool {
            guard let a, let b else { return a == nil && b == nil }
            return max(abs(a.red - b.red), abs(a.green - b.green), abs(a.blue - b.blue)) <= 0.1
        }
        func middle(_ group: [Int]) -> CGFloat {
            let values = group.compactMap { lines[$0]?.line }.sorted()
            return values[values.count / 2]
        }
        var groups: [[Int]] = []
        var remaining = lines.indices.filter { lines[$0].map { $0.line > 0 && $0.size > 0 } ?? false }
            .sorted { lines[$0]!.line < lines[$1]!.line }
        while let first = remaining.first, let lead = lines[first] {
            let group = remaining.filter { index in
                guard index != first else { return true }
                guard let line = lines[index] else { return false }
                return line.line <= lead.line * 1.3 && line.heading == lead.heading && line.bold == lead.bold
                    && alike(line.background, lead.background)
            }
            remaining.removeAll { group.contains($0) }
            groups.append(group)
        }
        for position in groups.indices {
            let group = groups[position]
            guard let first = group.first, let lead = lines[first], lead.heading else { continue }
            let size = middle(group)
            if let target = groups.indices.first(where: { other in
                guard other != position, let head = groups[other].first, let plain = lines[head], !plain.heading else { return false }
                return plain.bold == lead.bold && alike(plain.background, lead.background)
                    && abs(size / middle(groups[other]) - 1) <= 0.12
            }) {
                groups[target] += group
                groups[position] = []
            }
        }
        return groups.filter { !$0.isEmpty }
    }

    struct Fitted {
        let frame: CTFrame
        /// Where the frame's path sits, in the tile's own top-left coordinates.
        let rect: CGRect
        let fontSize: CGFloat
        /// Fixed distance between lines; nil keeps CoreText's spacing, which
        /// makes room for furigana.
        let lineHeight: CGFloat?
        let truncated: Bool
        /// The text as laid out: one sentence a line where `sentenceLines`
        /// applied. `frame`'s string ranges count in it.
        var text = ""
    }

    /// - Parameters:
    ///   - placement: measured from the tile's own corner (`Placement.local`).
    ///   - bold: the source line is heavier than the rest of the picture.
    ///   - preferredSize: the size the other lines of this size were set at.
    static func fitted(item: ImageTranslationLayout.Item, placement: ImageTranslationLayout.Placement, color: UIColor,
                       annotations: [JapaneseFurigana.Annotation] = [], bold: Bool? = nil,
                       preferredSize: CGFloat? = nil) -> Fitted {
        // The weight read off the picture decides; without it, headings are semibold.
        let semibold = bold ?? item.heading
        var item = item
        let plain = item.text
        // One sentence to a line only where the lines sit on the source lines;
        // the other ways of setting it wrap freely (a short first sentence on
        // a line of its own would only cost room there).
        if annotations.isEmpty, !item.vertical, !placement.single, placement.rows >= 2 {
            item.text = sentenceLines(item.text, rows: placement.rows)
        }
        let text = placement.text
        var length = (item.text as NSString).length
        let alignment: NSTextAlignment
        switch placement.alignment { case .leading: alignment = .natural; case .center: alignment = .center; case .trailing: alignment = .right }
        let progression: CFDictionary? = item.vertical
            ? [kCTFrameProgressionAttributeName: CTFrameProgression.rightToLeft.rawValue] as CFDictionary : nil
        func frame(_ fontSize: CGFloat, lineHeight: CGFloat?, size: CGSize) -> CTFrame {
            var reader = ReaderPreferences(); reader.customFontSize = 12; reader.customLineSpacing = 0
            let value = NSMutableAttributedString(attributedString: RubyTextLayout.attributed(item.text, annotations: annotations,
                reader: reader, scale: Double(fontSize / 12), heading: false, semibold: semibold, alignment: alignment))
            let all = NSRange(location: 0, length: value.length)
            value.addAttribute(.foregroundColor, value: color, range: all)
            if let lineHeight {
                let paragraph = NSMutableParagraphStyle(); paragraph.alignment = alignment
                paragraph.minimumLineHeight = lineHeight; paragraph.maximumLineHeight = lineHeight
                value.addAttribute(.paragraphStyle, value: paragraph, range: all)
            }
            if item.vertical {
                value.addAttribute(NSAttributedString.Key(kCTVerticalFormsAttributeName as String), value: true, range: all)
            }
            let setter = CTFramesetterCreateWithAttributedString(value)
            return CTFramesetterCreateFrame(setter, CFRange(), CGPath(rect: CGRect(origin: .zero, size: size), transform: nil), progression)
        }
        func complete(_ frame: CTFrame) -> Bool { CTFrameGetVisibleStringRange(frame).length >= length }
        /// The largest size in `range` that fits, trying the largest first.
        func largest(_ range: ClosedRange<CGFloat>, _ fits: (CGFloat) -> Bool) -> CGFloat? {
            if fits(range.upperBound) { return range.upperBound }
            guard range.lowerBound < range.upperBound, fits(range.lowerBound) else { return nil }
            var low = range.lowerBound, high = range.upperBound
            for _ in 0..<6 { let middle = (low + high) / 2; if fits(middle) { low = middle } else { high = middle } }
            return low
        }
        // Never larger than the source text, so a shorter translation keeps
        // the original size instead of swelling to fill the box.
        var cap = max(1, placement.line * 0.85)
        // Lines of one kind (a list, a row of buttons) share one size, a
        // little larger than this line alone would take when the others are:
        // a box without descenders reads smaller than one with them.
        // A measured row or column is more specific than a page-wide
        // heading/weight group. Keep that size even if OCR called a price
        // a heading, or read one of two similar labels as bold.
        if !placement.sharesLine, let preferredSize, preferredSize > 0 {
            cap = max(1, min(placement.line * 1.15, preferredSize))
        }

        // Once further shrinking would leave the translation hard to read,
        // expose its full text outside the image. Tiny source labels keep their own size.
        let smallest = min(11, cap)
        let room = item.vertical || !annotations.isEmpty ? nil : placement.room

        // Source size and source line positions: one translated line in each
        // source line, so the text sits where the original did. With room to
        // run on into (2.3), only a little smaller before using it.
        if !item.vertical, annotations.isEmpty, placement.single || placement.pitch != nil {
            let rows = placement.single ? 1 : placement.rows
            let pitch = placement.single ? text.height : placement.pitch ?? text.height
            let slots = CGSize(width: text.width, height: pitch * CGFloat(rows) + 1)
            // In a group of lines set alike (`preferredSize`), keep the group's
            // size and use the room rather than shrink.
            let floor = max(smallest, cap * (room == nil ? 0.7 : (preferredSize != nil ? 1 : 0.9)))
            if let size = largest(floor...max(floor, cap), { complete(frame($0, lineHeight: pitch, size: slots)) }) {
                // CoreText centres the glyphs in a fixed line height; centre the
                // first line on the first source line.
                let top = placement.single ? text.minY : text.minY - (pitch - placement.line) / 2
                return .init(frame: frame(size, lineHeight: pitch, size: slots),
                             rect: CGRect(origin: CGPoint(x: text.minX, y: top), size: slots),
                             fontSize: size, lineHeight: pitch, truncated: false, text: item.text)
            }
        }
        item.text = plain; length = (plain as NSString).length

        // 2.3: a longer translation runs on into the empty background beside
        // and below the source, at nearly the source size, before it shrinks.
        if let room {
            func pitch(_ size: CGFloat) -> CGFloat { max(placement.pitch ?? text.height, size * 1.22) }
            func attempt(_ size: CGFloat, width: CGFloat? = nil) -> (CTFrame, CGRect)? {
                let step = pitch(size)
                let top = text.minY - max(0, step - placement.line) / 2
                let rows = ((room.maxY - top + 0.5) / step).rounded(.down)
                guard rows >= 1 else { return nil }
                // The source's own edge stays put: left-aligned text still starts
                // where the source started, centred text stays centred on it.
                let available: CGFloat
                switch placement.alignment {
                case .leading: available = room.maxX - text.minX
                case .center: available = 2 * min(text.midX - room.minX, room.maxX - text.midX)
                case .trailing: available = text.maxX - room.minX
                }
                let wide = min(width ?? available, available)
                let x: CGFloat
                switch placement.alignment {
                case .leading: x = text.minX
                case .center: x = text.midX - wide / 2
                case .trailing: x = text.maxX - wide
                }
                let rect = CGRect(x: x, y: top, width: wide, height: step * rows + 1)
                let value = frame(size, lineHeight: step, size: rect.size)
                return complete(value) ? (value, rect) : nil
            }
            let floor = max(smallest, cap * 0.8)
            if let size = largest(floor...max(floor, cap), { attempt($0) != nil }), var best = attempt(size) {
                // Balanced lines: the narrowest width that keeps the same number
                // of lines, so a translation does not end on one lonely word.
                let count = (CTFrameGetLines(best.0) as! [CTLine]).count
                if count > 1 {
                    var low = best.1.width * 0.5, high = best.1.width
                    for _ in 0..<7 {
                        let middle = (low + high) / 2
                        if let trial = attempt(size, width: middle), (CTFrameGetLines(trial.0) as! [CTLine]).count == count {
                            high = middle; best = trial
                        } else { low = middle }
                    }
                }
                return .init(frame: best.0, rect: best.1, fontSize: size, lineHeight: pitch(size), truncated: false, text: item.text)
            }
        }

        // A longer translation: smaller type set close together, centred on a
        // single source line or from the top of a paragraph.
        var area = (room ?? text.insetBy(dx: -placement.padding / 2, dy: -placement.padding / 2)).intersection(placement.tile)
        let natural = item.vertical || !annotations.isEmpty
        if !natural, placement.alignment == .leading, item.columnLeft != nil, area.minX < text.minX {
            area.size.width = max(0, area.maxX - text.minX)
            area.origin.x = text.minX
        }
        func spacing(_ size: CGFloat) -> CGFloat? { natural ? nil : size * 1.2 }
        let size = largest(smallest...max(smallest, cap)) { complete(frame($0, lineHeight: spacing($0), size: area.size)) } ?? smallest
        let result = frame(size, lineHeight: spacing(size), size: area.size)
        // A tight OCR box can be shorter than one line at the minimum size.
        // Use the existing tile's vertical padding before showing overflow.
        if !natural, !complete(result) {
            let available = CGRect(x: area.minX, y: placement.tile.minY, width: area.width, height: placement.tile.height)
            var steps = [size * 1.2, size * 1.1]
            if item.text.utf8.allSatisfy({ $0 < 128 }) { steps.append(size) }
            for step in steps {
                let fitted = frame(size, lineHeight: step, size: available.size)
                if complete(fitted) {
                    let height = usedHeight(fitted, height: available.height)
                    let shift = min(max(0, available.height - height), max(0, text.midY - available.minY - height / 2))
                    return .init(frame: fitted, rect: available.offsetBy(dx: 0, dy: shift), fontSize: size,
                                 lineHeight: step, truncated: false, text: item.text)
                }
            }
        }
        var rect = area
        if placement.single, !item.vertical, room == nil {
            rect.origin.y += max(0, (area.height - usedHeight(result, height: area.height)) / 2)
        }
        return .init(frame: result, rect: rect, fontSize: size, lineHeight: spacing(size), truncated: !complete(result), text: item.text)
    }

    /// From the top of the frame to the bottom of its last line.
    private static func usedHeight(_ frame: CTFrame, height: CGFloat) -> CGFloat {
        let lines = CTFrameGetLines(frame) as! [CTLine]
        guard let last = lines.last else { return 0 }
        var origin = CGPoint.zero, descent: CGFloat = 0
        CTFrameGetLineOrigins(frame, CFRange(location: lines.count - 1, length: 1), &origin)
        _ = CTLineGetTypographicBounds(last, nil, &descent, nil)
        return height - (origin.y - descent)
    }
}

struct ZoomedTranslationImage: UIViewRepresentable {
    let image: UIImage
    let pixels: ImageOverlayPalette.Pixels?
    let items: [ImageTranslationLayout.Item]
    let original: Bool
    let reader: ReaderPreferences
    let target: String
    let enabled: Bool
    var scan: OCRScan? = nil
    var highlights: [OCRTextBox] = []
    /// Optional dividing line offset from the top of the scroll view viewport.
    /// Above this line the original photo shows; below it the translation shows.
    var splitLineViewportY: CGFloat? = nil
    var toolbarInset: CGFloat = 0
    let tapped: (ImageTranslationLayout.Item) -> Void
    @Environment(\.appTheme) private var theme
    @Environment(\.readerReduceMotion) private var reduceMotion
    func makeUIView(context: Context) -> TranslationZoomScrollView { TranslationZoomScrollView() }
    func updateUIView(_ view: TranslationZoomScrollView, context: Context) {
        view.ratio = image.size.height / image.size.width
        view.splitLineViewportY = splitLineViewportY
        view.setToolbarInset(toolbarInset)
        view.canvas.configure(image: image, pixels: pixels, items: items, original: original, reader: reader, target: target,
                              enabled: enabled, scan: scan, theme: theme, reduceMotion: reduceMotion,
                              highlights: highlights, tapped: tapped)
        view.setNeedsLayout()
        view.syncSplitMask()
    }
}

/// Bridges SwiftUI animated line sweeps frame-by-frame into `ZoomedTranslationImage`
/// so the photo/translation boundary stays locked to the moving orange line.
struct AnimatableZoomedTranslationImage: View, Animatable {
    let image: UIImage
    let pixels: ImageOverlayPalette.Pixels?
    let items: [ImageTranslationLayout.Item]
    let original: Bool
    let reader: ReaderPreferences
    let target: String
    let enabled: Bool
    var scan: OCRScan? = nil
    var highlights: [OCRTextBox] = []
    var splitLineViewportY: CGFloat
    var maskActive: Bool
    var toolbarInset: CGFloat = 0
    let tapped: (ImageTranslationLayout.Item) -> Void

    var animatableData: CGFloat {
        get { splitLineViewportY }
        set { splitLineViewportY = newValue }
    }

    var body: some View {
        ZoomedTranslationImage(
            image: image,
            pixels: pixels,
            items: items,
            original: original,
            reader: reader,
            target: target,
            enabled: enabled,
            scan: scan,
            highlights: highlights,
            splitLineViewportY: maskActive ? splitLineViewportY : nil,
            toolbarInset: toolbarInset,
            tapped: tapped
        )
    }
}

final class TranslationZoomScrollView: UIScrollView, UIScrollViewDelegate {
    let canvas = ImageTranslationCanvasView()
    var ratio: CGFloat = 1
    var splitLineViewportY: CGFloat? {
        didSet { syncSplitMask() }
    }
    private var lastWidth: CGFloat = 0
    private var lastRatio: CGFloat = 0
    override init(frame: CGRect) {
        super.init(frame: frame); delegate = self
        minimumZoomScale = 1; maximumZoomScale = 5
        addSubview(canvas)
        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(resetZoom)); doubleTap.numberOfTapsRequired = 2
        addGestureRecognizer(doubleTap)
        accessibilityIdentifier = "imageTranslationZoom"
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    // Tiles are UIControls. Once a finger moves far enough to pan, let
    // the scroll view take over even if the initial press reached a tile.
    override func touchesShouldCancel(in view: UIView) -> Bool {
        view is ImageTranslationTile || super.touchesShouldCancel(in: view)
    }

    /// The main action row is already outside the viewport. Only the floating
    /// toolbar overlaps the canvas, in screen points independent of zoom.
    func setToolbarInset(_ height: CGFloat) {
        let previous = contentInset.bottom
        guard height != previous else { return }
        contentInset.bottom = height
        verticalScrollIndicatorInsets.bottom = height
        if previous > height {
            let end = max(-adjustedContentInset.top, contentSize.height + adjustedContentInset.bottom - bounds.height)
            if contentOffset.y > end { contentOffset.y = end }
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if bounds.width > 0, lastWidth != bounds.width || lastRatio != ratio {
            lastWidth = bounds.width; lastRatio = ratio; setZoomScale(1, animated: false)
            canvas.frame = CGRect(x: 0, y: 0, width: bounds.width, height: bounds.width * ratio)
            contentSize = canvas.bounds.size
        }
        syncSplitMask()
    }
    func syncSplitMask() {
        guard let splitLineViewportY else {
            canvas.setRevealLineY(nil)
            return
        }
        // Viewport Y maps to `contentOffset.y + splitLineViewportY` in scroll view bounds,
        // then UIKit's `convert(_:to:)` accounts for current zoomScale and canvas offset.
        let pointInScroll = CGPoint(x: 0, y: contentOffset.y + splitLineViewportY)
        let pointInCanvas = convert(pointInScroll, to: canvas)
        canvas.setRevealLineY(pointInCanvas.y)
    }
    func viewForZooming(in scrollView: UIScrollView) -> UIView? { canvas }
    func scrollViewDidScroll(_ scrollView: UIScrollView) { syncSplitMask() }
    func scrollViewDidZoom(_ scrollView: UIScrollView) { syncSplitMask() }
    @objc private func resetZoom() { setZoomScale(zoomScale > 1 ? 1 : 2, animated: true) }
}
