import Cocoa
import ScreenCaptureKit
import CoreMedia

// MARK: 가림막 · 영역 비추기 (Windows 0.4.3 · 0.4.4 와 같음)
// 가림막: 게임 확성기 같은 화면 한 곳을 덮는 항상 위 상자. 잠그면 아무 조작 없이 클릭이 아래 창으로 통과
// 영역 비추기: 화면에서 끌어 고른 영역(그 아래 창의 한 부분)을 항상 위 작은 창에 실시간으로 (보기 전용, 화면 기록 권한)
// 잠금 · 숨기기는 모든 가림막 · 비추기에 같이. 다시 켜면 잠긴 채로 되살림
// 기억: UserDefaults 'covers' [id: x y w h c a] · 'mirrors' [id: bundle title app sx sy sw sh x y w h a]  (x y 는 Cocoa 화면 좌표)

@MainActor enum Covers {
    static var locked = true
    static var hidden = false
    /// 🧰 메뉴 다시 만들기
    static var onChange: (() -> Void)?
    static var covers: [String: CoverPanel] = [:]
    static var mirrors: [String: MirrorPanel] = [:]
    static var any: Bool { !covers.isEmpty || !mirrors.isEmpty }
    static let colors: [(String, NSColor)] = [
        ("검정", rgb(0, 0, 0)), ("짙은 회색", rgb(30, 31, 34)), ("회색", rgb(70, 72, 78)), ("남색", rgb(24, 32, 58)), ("흰색", rgb(242, 242, 242)),
    ]
    static func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> NSColor { NSColor(srgbRed: r / 255, green: g / 255, blue: b / 255, alpha: 1) }

    // 기억
    static func store(_ key: String) -> [String: [String: Any]] {
        UserDefaults.standard.dictionary(forKey: key) as? [String: [String: Any]] ?? [:]
    }
    static func save(_ key: String, _ id: String, _ patch: [String: Any]) {
        var all = store(key)
        var me = all[id] ?? [:]
        for (k, v) in patch { me[k] = v }
        all[id] = me
        UserDefaults.standard.set(all, forKey: key)
    }
    static func forget(_ key: String, _ id: String) {
        var all = store(key)
        all[id] = nil
        UserDefaults.standard.set(all, forKey: key)
    }
    static func newID() -> String { String(Int(Date().timeIntervalSince1970 * 1000)) }
    static func frame(_ d: [String: Any]) -> NSRect? {
        guard let x = d["x"] as? Double, let y = d["y"] as? Double, let w = d["w"] as? Double, let h = d["h"] as? Double, w > 0, h > 0 else { return nil }
        return NSRect(x: x, y: y, width: w, height: h)
    }

    /// 켤 때: 기억해 둔 가림막 · 비추기를 잠긴 채로 되살림
    static func restoreAll() {
        for (id, d) in store("covers") {
            guard let f = frame(d) else { continue }
            open(CoverPanel(id: id, frame: f, d: d))
        }
        for (id, d) in store("mirrors") {
            guard let f = frame(d), d["bundle"] as? String != nil else { continue }
            open(MirrorPanel(id: id, frame: f, d: d, windowID: nil))
        }
        if any { onChange?() }
    }
    static func open(_ p: OverlayPanel) {
        if let c = p as? CoverPanel { covers[p.id] = c }
        if let m = p as? MirrorPanel { mirrors[p.id] = m }
        p.applyState()
    }

    /// 새 가림막: 주 화면 가운데에, 바로 옮기고 크기를 맞출 수 있게 잠금을 풀어 둠
    static func add() {
        let s = (NSScreen.screens.first ?? NSScreen.main)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let f = NSRect(x: s.midX - 160, y: s.midY - 60, width: 320, height: 120)
        let id = newID()
        save("covers", id, ["x": f.minX, "y": f.minY, "w": f.width, "h": f.height, "c": 1, "a": 100.0])
        locked = false; hidden = false
        open(CoverPanel(id: id, frame: f, d: store("covers")[id] ?? [:]))
        set()
    }

    /// 잠금 · 숨기기 (nil 은 그대로) — 모든 가림막 · 비추기에 같이
    static func set(locked l: Bool? = nil, hidden h: Bool? = nil) {
        if let l { locked = l }
        if let h { hidden = h }
        for p in covers.values { p.applyState() }
        for p in mirrors.values { p.applyState() }
        onChange?()
    }

    static func remove(_ p: OverlayPanel) {
        forget(p is CoverPanel ? "covers" : "mirrors", p.id)
        (p as? MirrorPanel)?.feed.stop()
        covers[p.id] = nil
        mirrors[p.id] = nil
        p.orderOut(nil)
        onChange?()
    }

    // MARK: 영역 비추기 — 고르기
    static var picker: PickPanel?
    static func pick() {
        guard CGPreflightScreenCaptureAccess() else {
            CGRequestScreenCaptureAccess()
            Notice.show("영역 비추기는 화면 기록 권한이 필요해요",
                        info: "시스템 설정 → 개인정보 보호 및 보안 → 화면 및 시스템 오디오 기록에서 '도구함'을 켠 뒤, 도구함을 다시 시작해 주세요.")
            if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") { NSWorkspace.shared.open(u) }
            return
        }
        picker?.orderOut(nil)
        let mouse = NSEvent.mouseLocation
        let scr = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main ?? NSScreen.screens[0]
        let p = PickPanel(screen: scr)
        picker = p
        p.makeKeyAndOrderFront(nil)
        p.orderFrontRegardless()
    }

    /// 화면 좌표(Cocoa) 위 일반 창: 앞에서부터, 도구함 것이 아니고 보이는 것
    static func windowUnder(_ cocoa: NSPoint) -> (id: CGWindowID, bounds: CGRect)? {
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        let p = CGPoint(x: cocoa.x, y: top - cocoa.y)
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return nil }
        let me = Int(ProcessInfo.processInfo.processIdentifier)
        for w in list {
            guard (w[kCGWindowLayer as String] as? Int) == 0,
                  (w[kCGWindowOwnerPID as String] as? Int) != me,
                  (w[kCGWindowAlpha as String] as? Double ?? 1) > 0.05,
                  let bd = w[kCGWindowBounds as String] as? NSDictionary,
                  let r = CGRect(dictionaryRepresentation: bd), r.contains(p),
                  let n = w[kCGWindowNumber as String] as? Int else { continue }
            return (CGWindowID(n), r)
        }
        return nil
    }

    /// 고른 영역(Cocoa 화면 좌표)으로 비추기 시작. 못 하면 이유
    static func makeMirror(_ r: NSRect) async -> String? {
        guard r.width >= 8, r.height >= 8 else { return "영역이 너무 작아요" }
        guard let (wid, wb) = windowUnder(NSPoint(x: r.midX, y: r.midY)) else { return "그 자리에서 창을 찾지 못했어요" }
        guard let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true),
              let win = content.windows.first(where: { $0.windowID == wid }) else { return "그 창을 비출 수 없어요 (화면 기록 권한을 확인해 주세요)" }
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        // 창 안의 영역 (창 왼쪽 위 기준, 포인트)
        let src = CGRect(x: r.minX - wb.minX, y: (top - r.maxY) - wb.minY, width: r.width, height: r.height)
        let f = NSRect(x: r.minX + 30, y: r.minY - 30, width: r.width, height: r.height)
        let id = newID()
        save("mirrors", id, [
            "bundle": win.owningApplication?.bundleIdentifier ?? "", "app": win.owningApplication?.applicationName ?? "", "title": win.title ?? "",
            "sx": src.minX, "sy": src.minY, "sw": src.width, "sh": src.height,
            "x": f.minX, "y": f.minY, "w": f.width, "h": f.height, "a": 100.0,
        ])
        locked = false; hidden = false
        open(MirrorPanel(id: id, frame: f, d: store("mirrors")[id] ?? [:], windowID: wid))
        set()
        return nil
    }
}

// MARK: 공통 — 테두리 없는 항상 위 판 (잠금 풀림: 조작 줄 · 끌어 옮기기 · 오른쪽 아래 손잡이로 크기)

final class DragView: NSView {
    override var isFlipped: Bool { true }
    override func mouseDown(with e: NSEvent) { window?.performDrag(with: e) }
}

/// 오른쪽 아래 손잡이: 끌면 왼쪽 위는 그대로 두고 크기만
final class GripView: NSView {
    var minSize = NSSize(width: 24, height: 16)
    override func draw(_ r: NSRect) {
        let p = NSBezierPath()
        p.move(to: NSPoint(x: bounds.maxX, y: bounds.maxY))
        p.line(to: NSPoint(x: bounds.maxX, y: bounds.minY))
        p.line(to: NSPoint(x: bounds.minX, y: bounds.minY))
        p.close()
        NSColor(srgbRed: 142 / 255, green: 203 / 255, blue: 1, alpha: 0.95).setFill()
        p.fill()
    }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .frameResize(position: .bottomRight, directions: .all)) }
    override func mouseDown(with e: NSEvent) {
        guard let w = window else { return }
        let start = NSEvent.mouseLocation, f0 = w.frame
        while let ev = w.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            let m = NSEvent.mouseLocation
            let nw = max(minSize.width, f0.width + (m.x - start.x))
            let nh = max(minSize.height, f0.height - (m.y - start.y))
            w.setFrame(NSRect(x: f0.minX, y: f0.maxY - nh, width: nw, height: nh), display: true)
            if ev.type == .leftMouseUp { break }
        }
    }
}

@MainActor class OverlayPanel: NSPanel {
    let id: String
    let key: String
    var alpha: Double
    let root = DragView()
    let bar = NSView()
    let slider = NSSlider(value: 100, minValue: 20, maxValue: 100, target: nil, action: nil)
    let av = NSTextField(labelWithString: "")
    lazy var lockB = pill("🔒 잠그기") { _ in Covers.set(locked: true) }
    lazy var delB = pill("✕") { [unowned self] _ in Covers.remove(self) }
    let grip = GripView()
    let dash = CAShapeLayer()
    var edit = false

    init(id: String, key: String, frame: NSRect, d: [String: Any]) {
        self.id = id
        self.key = key
        alpha = d["a"] as? Double ?? 100
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        isFloatingPanel = true
        becomesKeyOnlyIfNeeded = true
        root.wantsLayer = true
        contentView = root
        bar.wantsLayer = true
        bar.layer?.backgroundColor = NSColor(white: 0.09, alpha: 0.9).cgColor
        bar.layer?.cornerRadius = 8
        slider.controlSize = .mini
        slider.target = self
        slider.action = #selector(slid)
        av.font = .systemFont(ofSize: 10); av.textColor = NSColor(white: 0.75, alpha: 1)
        [slider, av, lockB, delB].forEach(bar.addSubview)
        lockB.toolTip = "잠그기 — 클릭이 아래 창으로 통과해요 (풀기: 🧰 메뉴 · 플레이어 ☰)"
        dash.fillColor = nil
        dash.strokeColor = NSColor(srgbRed: 142 / 255, green: 203 / 255, blue: 1, alpha: 0.9).cgColor
        dash.lineWidth = 2
        dash.lineDashPattern = [6, 4]
        root.layer?.addSublayer(dash)
        NotificationCenter.default.addObserver(forName: NSWindow.didMoveNotification, object: self, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.saveLater() }
        }
        NotificationCenter.default.addObserver(forName: NSWindow.didResizeNotification, object: self, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.relayout(); self?.saveLater() }
        }
        paintAlpha()
    }

    override var canBecomeKey: Bool { true }

    func pill(_ t: String, _ act: @escaping (ActionButton) -> Void) -> ActionButton {
        let b = ActionButton(title: t, symbol: nil, act)
        b.isBordered = false
        b.wantsLayer = true
        b.layer?.backgroundColor = NSColor(white: 1, alpha: 0.14).cgColor
        b.layer?.cornerRadius = 6
        b.attributedTitle = NSAttributedString(string: t, attributes: [.foregroundColor: NSColor.white, .font: NSFont.systemFont(ofSize: 11)])
        return b
    }

    @objc func slid() {
        alpha = (slider.doubleValue / 5).rounded() * 5
        Covers.save(key, id, ["a": alpha])
        paintAlpha()
    }
    func paintAlpha() {
        slider.doubleValue = alpha
        av.stringValue = alpha >= 100 ? "불투명" : "\(Int(alpha))%"
        paint()
    }
    /// 색 · 투명도 그리기 (하위 판이 바꿈)
    func paint() {}
    /// 크기 · 잠금이 바뀌면 다시 배치 (하위 판이 바꿈)
    func relayout() {}

    func applyState() {
        edit = !Covers.locked
        ignoresMouseEvents = Covers.locked
        bar.isHidden = !edit
        grip.isHidden = !edit
        dash.isHidden = !edit
        relayout()
        if Covers.hidden { orderOut(nil) } else { orderFrontRegardless() }
    }

    func saveLater() {
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(saveSpot), object: nil)
        perform(#selector(saveSpot), with: nil, afterDelay: 0.3)
    }
    @objc func saveSpot() {
        guard Covers.covers[id] === self || Covers.mirrors[id] === self else { return }
        Covers.save(key, id, ["x": frame.minX, "y": frame.minY, "w": frame.width, "h": frame.height])
    }
}

// MARK: 가림막

final class CoverPanel: OverlayPanel {
    var color: Int
    var swatches: [ActionButton] = []
    let hint = NSTextField(labelWithString: "끌어서 옮기기 · 오른쪽 아래 모서리로 크기")

    init(id: String, frame: NSRect, d: [String: Any]) {
        color = min(max(d["c"] as? Int ?? 1, 0), Covers.colors.count - 1)
        super.init(id: id, key: "covers", frame: frame, d: d)
        minSize = NSSize(width: 24, height: 16)
        root.layer?.cornerRadius = 6
        for (i, c) in Covers.colors.enumerated() {
            let b = ActionButton(title: "", symbol: nil) { [unowned self] _ in
                color = i
                Covers.save("covers", id, ["c": i])
                paint()
            }
            b.isBordered = false
            b.wantsLayer = true
            b.layer?.backgroundColor = c.1.cgColor
            b.layer?.cornerRadius = 8
            b.toolTip = c.0
            swatches.append(b)
            bar.addSubview(b)
        }
        hint.font = .systemFont(ofSize: 11)
        hint.textColor = NSColor(white: 1, alpha: 0.75)
        hint.lineBreakMode = .byTruncatingTail
        hint.shadow = { let s = NSShadow(); s.shadowBlurRadius = 2; s.shadowColor = .black; return s }()
        lockB.toolTip = "잠그기 — 클릭이 아래 게임 창으로 통과해요 (풀기: 🧰 메뉴 · 플레이어 ☰)"
        delB.toolTip = "이 가림막 지우기"
        [hint, bar, grip].forEach(root.addSubview)
        paint()
    }

    override func paint() {
        root.layer?.backgroundColor = Covers.colors[color].1.withAlphaComponent(alpha / 100).cgColor
        for (i, b) in swatches.enumerated() {
            b.layer?.borderWidth = i == color ? 2 : 1
            b.layer?.borderColor = (i == color ? NSColor(srgbRed: 142 / 255, green: 203 / 255, blue: 1, alpha: 1) : NSColor(white: 1, alpha: 0.5)).cgColor
        }
    }

    override func relayout() {
        let w = root.bounds.width, h = root.bounds.height
        bar.frame = NSRect(x: 4, y: 4, width: max(0, w - 8), height: 24)
        for (i, b) in swatches.enumerated() { b.frame = NSRect(x: 6 + CGFloat(i) * 22, y: 4, width: 16, height: 16) }
        slider.frame = NSRect(x: 118, y: 4, width: 70, height: 16)
        av.frame = NSRect(x: 190, y: 5, width: 40, height: 14)
        delB.frame = NSRect(x: bar.bounds.width - 28, y: 2, width: 24, height: 20)
        lockB.frame = NSRect(x: bar.bounds.width - 28 - 76, y: 2, width: 72, height: 20)
        hint.frame = NSRect(x: 8, y: h - 20, width: max(0, w - 34), height: 15)
        hint.isHidden = !edit || h < 50
        grip.frame = NSRect(x: w - 18, y: h - 18, width: 18, height: 18)
        dash.path = CGPath(roundedRect: root.bounds.insetBy(dx: 1, dy: 1), cornerWidth: 6, cornerHeight: 6, transform: nil)
    }
}

// MARK: 영역 비추기 — 고른 창의 한 부분을 ScreenCaptureKit 으로 받아 그대로 보여 줌

final class MirrorFeed: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    let layer: CALayer
    private var stream: SCStream?
    private let queue = DispatchQueue(label: "mirror.feed")
    var running: Bool { stream != nil }
    var onStop: (@MainActor () -> Void)?
    init(layer: CALayer) { self.layer = layer }

    func start(window: SCWindow, rect: CGRect, scale: CGFloat) async throws {
        let c = SCStreamConfiguration()
        // 영역이 창 밖으로 나가면 창 안쪽으로 잘라 냄
        let inside = rect.intersection(CGRect(origin: .zero, size: window.frame.size))
        let r = inside.isNull || inside.width < 4 || inside.height < 4 ? rect : inside
        c.sourceRect = r
        c.width = max(8, Int(r.width * scale))
        c.height = max(8, Int(r.height * scale))
        c.minimumFrameInterval = CMTime(value: 1, timescale: 30)
        c.showsCursor = false
        c.queueDepth = 3
        c.pixelFormat = kCVPixelFormatType_32BGRA
        let s = SCStream(filter: SCContentFilter(desktopIndependentWindow: window), configuration: c, delegate: self)
        try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        try await s.startCapture()
        stream = s
    }
    func stop() {
        stream?.stopCapture { _ in }
        stream = nil
    }
    func stream(_ s: SCStream, didOutputSampleBuffer sb: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sb.isValid,
              let att = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let raw = att.first?[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete,
              let pb = sb.imageBuffer, let surf = CVPixelBufferGetIOSurface(pb)?.takeUnretainedValue() else { return }
        let l = layer
        DispatchQueue.main.async { l.contents = surf }
    }
    func stream(_ s: SCStream, didStopWithError error: Error) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.stream === s else { return }
            self.stream = nil
            self.onStop?()
        }
    }
}

final class MirrorPanel: OverlayPanel {
    let video = NSView()
    let lostBg = NSView()
    let msg = NSTextField(wrappingLabelWithString: "원본 창을 찾는 중…\n원본 창이 꺼져 있거나 최소화돼 있으면 안 보여요")
    let name = NSTextField(labelWithString: "비추기")
    let bundle: String
    var srcTitle: String
    let src: CGRect
    var windowID: CGWindowID?
    lazy var feed = MirrorFeed(layer: video.layer!)
    var attaching = false
    var timer: Timer?
    var lost = true { didSet { lostBg.isHidden = !lost } }

    init(id: String, frame: NSRect, d: [String: Any], windowID: CGWindowID?) {
        bundle = d["bundle"] as? String ?? ""
        srcTitle = d["title"] as? String ?? ""
        src = CGRect(x: d["sx"] as? Double ?? 0, y: d["sy"] as? Double ?? 0, width: d["sw"] as? Double ?? 100, height: d["sh"] as? Double ?? 60)
        self.windowID = windowID
        super.init(id: id, key: "mirrors", frame: frame, d: d)
        minSize = NSSize(width: 40, height: 24)
        grip.minSize = minSize
        video.wantsLayer = true
        video.layer?.contentsGravity = .resizeAspect
        video.layer?.cornerRadius = 6
        video.layer?.masksToBounds = true
        lostBg.wantsLayer = true
        lostBg.layer?.backgroundColor = NSColor(white: 0.09, alpha: 0.75).cgColor
        lostBg.layer?.cornerRadius = 6
        msg.alignment = .center
        msg.font = .systemFont(ofSize: 11)
        msg.textColor = NSColor(white: 1, alpha: 0.8)
        lostBg.addSubview(msg)
        name.font = .systemFont(ofSize: 11)
        name.textColor = NSColor(white: 0.67, alpha: 1)
        name.lineBreakMode = .byTruncatingTail
        let app = d["app"] as? String ?? ""
        name.stringValue = srcTitle.isEmpty ? (app.isEmpty ? "비추기"   : app) : srcTitle
        name.toolTip = "\(srcTitle) (\(app))"
        bar.addSubview(name)
        bar.layer?.backgroundColor = NSColor(white: 0.09, alpha: 0.92).cgColor
        lockB.toolTip = "잠그기 — 조작 줄이 사라지고 클릭이 아래 창(게임)으로 통과해요 (풀기: 🧰 메뉴 · 플레이어 ☰)"
        delB.toolTip = "이 비추기 지우기"
        [video, lostBg, bar, grip].forEach(root.addSubview)
        feed.onStop = { [weak self] in self?.lost = true }
        paint()
        attach()
        // 원본 창이 다시 열리거나 바뀌면 다시 붙도록 가끔
        timer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if Covers.mirrors[self.id] !== self { self.timer?.invalidate(); return }
                if !self.feed.running { self.attach() }
            }
        }
    }

    override func paint() { video.layer?.opacity = Float(alpha / 100) }

    override func relayout() {
        let w = root.bounds.width, h = root.bounds.height
        let top: CGFloat = edit ? 30 : 0
        bar.frame = NSRect(x: 0, y: 0, width: w, height: 28)
        delB.frame = NSRect(x: w - 30, y: 4, width: 24, height: 20)
        lockB.frame = NSRect(x: w - 30 - 76, y: 4, width: 72, height: 20)
        av.frame = NSRect(x: w - 30 - 76 - 40, y: 7, width: 38, height: 14)
        slider.frame = NSRect(x: w - 30 - 76 - 40 - 66, y: 6, width: 64, height: 16)
        name.frame = NSRect(x: 6, y: 7, width: max(0, w - 30 - 76 - 40 - 66 - 10), height: 14)
        let area = NSRect(x: 0, y: top, width: w, height: max(0, h - top))
        video.frame = area
        lostBg.frame = area
        msg.frame = NSRect(x: 6, y: max(0, (area.height - 34) / 2), width: max(0, w - 12), height: 34)
        grip.frame = NSRect(x: w - 18, y: h - 18, width: 18, height: 18)
        dash.path = CGPath(roundedRect: area.insetBy(dx: 1, dy: 1), cornerWidth: 6, cornerHeight: 6, transform: nil)
    }

    /// 원본 창 찾아 붙이기: 고른 그 창 → 같은 앱의 같은 제목 창 → 같은 앱의 가장 큰 창
    func attach() {
        guard !attaching, !feed.running, !bundle.isEmpty else { return }
        attaching = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.attaching = false }
            guard let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false) else { lost = true; return }
            var win: SCWindow?
            if let wid = windowID { win = content.windows.first { $0.windowID == wid } }
            if win == nil {
                let cands = content.windows.filter { $0.owningApplication?.bundleIdentifier == self.bundle && $0.windowLayer == 0 && $0.frame.width > 40 && $0.frame.height > 40 }
                win = cands.first { $0.title == self.srcTitle && $0.isOnScreen } ?? cands.first { $0.title == self.srcTitle }
                    ?? cands.filter { $0.isOnScreen }.max { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }
            }
            guard let win, Covers.mirrors[id] === self else { lost = true; return }
            do {
                try await feed.start(window: win, rect: src, scale: screen?.backingScaleFactor ?? 2)
                windowID = win.windowID
                if let t = win.title, !t.isEmpty, t != srcTitle { srcTitle = t; Covers.save("mirrors", id, ["title": t]); name.stringValue = t }
                lost = false
            } catch {
                lost = true
            }
        }
    }
}

// MARK: 영역 고르기 판 — 마우스가 있는 화면을 덮고 끌어서 고르기 (Esc · 오른쪽 클릭 = 그만두기)

final class PickPanel: NSPanel {
    let view = PickView()
    init(screen: NSScreen) {
        super.init(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        level = .screenSaver
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        contentView = view
        setFrame(screen.frame, display: true)
    }
    override var canBecomeKey: Bool { true }
    func quit() {
        orderOut(nil)
        if Covers.picker === self { Covers.picker = nil }
    }
}

final class PickView: NSView {
    override var isFlipped: Bool { true }
    var start: NSPoint?
    var cur: NSPoint?
    let hint = NSTextField(labelWithString: "")
    override init(frame: NSRect) {
        super.init(frame: frame)
        hint.font = .systemFont(ofSize: 13)
        hint.textColor = .white
        hint.alignment = .center
        hint.wantsLayer = true
        hint.drawsBackground = true
        hint.backgroundColor = NSColor(white: 0.09, alpha: 0.9)
        setHint("비춰 볼 영역을 끌어서 고르세요 (예: 채팅창)")
        addSubview(hint)
    }
    required init?(coder: NSCoder) { fatalError() }
    func setHint(_ s: String) {
        hint.stringValue = "  \(s)    Esc · 오른쪽 클릭 = 그만두기  "
        hint.sizeToFit()
        hint.frame.size.height = 30
        hint.isHidden = false
        needsLayout = true
        layout()
    }
    override func layout() {
        super.layout()
        hint.frame.origin = NSPoint(x: (bounds.width - hint.frame.width) / 2, y: 18)
    }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }
    var box: NSRect? {
        guard let s = start, let c = cur else { return nil }
        return NSRect(x: min(s.x, c.x), y: min(s.y, c.y), width: abs(c.x - s.x), height: abs(c.y - s.y))
    }
    override func draw(_ r: NSRect) {
        let dim = NSColor(white: 0, alpha: 0.28)
        guard let b = box, b.width > 0, b.height > 0 else { dim.setFill(); bounds.fill(); return }
        // 고른 곳 바깥은 더 어둡게
        NSColor(white: 0, alpha: 0.45).setFill()
        let p = NSBezierPath(rect: bounds)
        p.append(NSBezierPath(rect: b))
        p.windingRule = .evenOdd
        p.fill()
        NSColor(srgbRed: 142 / 255, green: 203 / 255, blue: 1, alpha: 0.12).setFill()
        b.fill()
        NSColor(srgbRed: 142 / 255, green: 203 / 255, blue: 1, alpha: 1).setStroke()
        let s = NSBezierPath(rect: b.insetBy(dx: 1, dy: 1)); s.lineWidth = 2; s.stroke()
        let scale = window?.backingScaleFactor ?? 2
        let t = "\(Int(b.width * scale)) × \(Int(b.height * scale))" as NSString
        let at: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.black,
                                                 .backgroundColor: NSColor(srgbRed: 142 / 255, green: 203 / 255, blue: 1, alpha: 1)]
        t.draw(at: NSPoint(x: b.minX, y: max(0, b.minY - 18)), withAttributes: at)
    }
    override func keyDown(with e: NSEvent) { if e.keyCode == 53 { (window as? PickPanel)?.quit() } }
    override func rightMouseDown(with e: NSEvent) { (window as? PickPanel)?.quit() }
    override func mouseDown(with e: NSEvent) {
        start = convert(e.locationInWindow, from: nil); cur = start
        hint.isHidden = true
        needsDisplay = true
    }
    override func mouseDragged(with e: NSEvent) {
        cur = convert(e.locationInWindow, from: nil)
        needsDisplay = true
    }
    override func mouseUp(with e: NSEvent) {
        cur = convert(e.locationInWindow, from: nil)
        guard let b = box, let w = window as? PickPanel else { return }
        start = nil; cur = nil
        needsDisplay = true
        guard b.width >= 10, b.height >= 10 else { hint.isHidden = false; return }
        let screenRect = w.convertToScreen(convert(b, to: nil))
        Task { @MainActor in
            if let err = await Covers.makeMirror(screenRect) {
                setHint("\(err) — 다시 끌어서 골라 주세요")
            } else {
                w.quit()
            }
        }
    }
}
