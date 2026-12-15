// 도구함 — 내가 만든 앱들을 카테고리별로 모아 각자 따로 실행하는 런처
import Cocoa
import ServiceManagement
import UniformTypeIdentifiers

let defaultApps = ["local.jaeyeong.excelruler", "com.jaeyeong.listcalendartodo"]

struct Category: Codable {
    var name: String
    var ids: [String]
}

// MARK: - 작은 도우미

/// 클로저로 동작하는 버튼
class ActionButton: NSButton {
    private var handler: ((ActionButton) -> Void)?
    convenience init(title: String, symbol: String?, _ action: @escaping (ActionButton) -> Void) {
        self.init(frame: .zero)
        self.title = title
        if let symbol { image = NSImage(systemSymbolName: symbol, accessibilityDescription: title) }
        imagePosition = title.isEmpty ? .imageOnly : .imageLeading
        bezelStyle = .rounded
        handler = action
        target = self
        self.action = #selector(run)
        sizeToFit()
    }
    @objc private func run() { handler?(self) }
}

final class Item: NSMenuItem {
    private let handler: () -> Void
    init(_ title: String, key: String = "", _ action: @escaping () -> Void) {
        handler = action
        super.init(title: title, action: #selector(run), keyEquivalent: key)
        target = self
    }
    required init(coder: NSCoder) { fatalError() }
    @objc private func run() { handler() }
}

func headerItem(_ t: String) -> NSMenuItem {
    if #available(macOS 14.0, *) { return NSMenuItem.sectionHeader(title: t) }
    let i = NSMenuItem(title: t, action: nil, keyEquivalent: "")
    i.isEnabled = false
    return i
}

func popUp(_ menu: NSMenu, under view: NSView) {
    menu.popUp(positioning: nil, at: NSPoint(x: 0, y: view.bounds.height + 4), in: view)
}

// MARK: - 앱 칸 말풍선 (macOS 기본 말풍선 대신)
// 기본 말풍선은 도구함이 앞에 있지 않을 때 '마우스가 나갔다'는 신호를 놓쳐 한동안 남아 있었다.
// 이 말풍선은 마우스가 칸을 벗어나거나, 칸이 사라지거나, 누르거나 스크롤하면 바로 사라진다.

final class HoverTip {
    static let shared = HoverTip()
    private let panel: NSPanel
    private let label = NSTextField(wrappingLabelWithString: "")
    private weak var owner: NSView?
    private var showTimer: Timer?
    private var watchTimer: Timer?

    private init() {
        panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle]
        let bg = NSVisualEffectView()
        bg.material = .toolTip
        bg.state = .active
        bg.wantsLayer = true
        bg.layer?.cornerRadius = 6
        bg.layer?.masksToBounds = true
        label.font = .systemFont(ofSize: 12)
        label.textColor = .labelColor
        label.maximumNumberOfLines = 0
        bg.addSubview(label)
        panel.contentView = bg
    }

    /// 마우스가 칸에 들어왔을 때: 잠깐 머물면 보여 준다
    private var pending = ""
    func schedule(_ text: String?, for view: NSView) {
        hide()
        guard let text, !text.isEmpty else { return }
        owner = view
        pending = text
        showTimer = Timer.scheduledTimer(withTimeInterval: 0.7, repeats: false) { [weak self] _ in
            guard let self else { return }
            self.show(self.pending)
        }
    }

    /// 보여 줄 글을 바꿈 (그 칸이 주인일 때만). 이미 떠 있으면 바로 고쳐 그림
    func update(_ text: String, for view: NSView) {
        guard view === owner else { return }
        pending = text
        if panel.isVisible { show(text) }
    }

    /// view 가 주인일 때만 숨긴다 (nil 이면 무조건)
    func hide(for view: NSView? = nil) {
        if let view, view !== owner { return }
        showTimer?.invalidate(); showTimer = nil
        watchTimer?.invalidate(); watchTimer = nil
        owner = nil
        panel.orderOut(nil)
    }

    private func ownerContainsMouse() -> Bool {
        guard let v = owner, let w = v.window, w.isVisible, !v.isHiddenOrHasHiddenAncestor else { return false }
        let r = w.convertToScreen(v.convert(v.bounds, to: nil))
        return r.contains(NSEvent.mouseLocation)
    }

    private func show(_ text: String) {
        guard ownerContainsMouse() else { return hide() }
        label.stringValue = text
        let maxW: CGFloat = 320
        let size = label.sizeThatFits(NSSize(width: maxW, height: .greatestFiniteMagnitude))
        let pad = NSSize(width: 8, height: 5)
        label.frame = NSRect(x: pad.width, y: pad.height, width: ceil(size.width), height: ceil(size.height))
        let w = ceil(size.width) + pad.width * 2, h = ceil(size.height) + pad.height * 2
        // 마우스 오른쪽 아래, 화면 밖으로 나가지 않게
        let m = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(m) } ?? NSScreen.main
        var o = NSPoint(x: m.x + 10, y: m.y - h - 18)
        if let f = screen?.visibleFrame {
            o.x = min(max(o.x, f.minX + 4), f.maxX - w - 4)
            if o.y < f.minY + 4 { o.y = m.y + 18 }
        }
        panel.setFrame(NSRect(x: o.x, y: o.y, width: w, height: h), display: true)
        panel.orderFrontRegardless()
        // 보이는 동안 0.15초마다 마우스가 아직 칸 위에 있는지 확인 (나갔다는 신호를 놓쳐도 사라지게)
        watchTimer = Timer.scheduledTimer(withTimeInterval: 0.15, repeats: true) { [weak self] _ in
            guard let self else { return }
            if !self.ownerContainsMouse() { self.hide() }
        }
    }
}

// MARK: - 앱 하나를 나타내는 칸

final class Tile: NSView {
    /// 앱 이름 글자 크기 배율 (설정에서 바꿈)
    static var fontScale: CGFloat = 1

    static func size(icon: CGFloat) -> NSSize {
        NSSize(width: max(icon + 32, 76 * min(1.2, fontScale)), height: icon + 20 + ceil(16 * fontScale) + memLine)
    }
    /// 실행 중 탭처럼 다 켜져 있는 목록에서는 초록 점을 안 그림 (격자 보기)
    static var hideRunDot = false
    /// 격자 보기 이름 밑 메모리 줄 높이 (메모리 표시를 켰을 때만)
    static var memLine: CGFloat { showMemory ? ceil(11 * max(0.8, fontScale)) : 0 }

    var onClick: (() -> Void)?
    private var hovering = false {
        didSet {
            needsDisplay = true
            quitButton?.isHidden = !hovering
            if quitButton != nil { runDot?.isHidden = hovering || (!isRow && Tile.hideRunDot) }   // ⓧ 가 나오면 초록 점은 가림
        }
    }
    private var runDot: NSView?
    private var quitButton: ActionButton?

    // MARK: 메모리 사용량 표시
    /// 설정: 실행 중인 앱에 메모리 사용량 표시
    static var showMemory = UserDefaults.standard.object(forKey: "showMemory") as? Bool ?? true
    /// 가장 최근에 잰 값 (새로 그린 칸도 바로 숫자가 보이게)
    static var memCache: [pid_t: UInt64] = [:]
    /// 지금 화면에 있는, 메모리를 보여 주는 칸들
    static let memTiles = NSHashTable<Tile>.weakObjects()
    private(set) var memPID: pid_t = 0
    private var memLabel: NSTextField?
    private var iconFrame: NSRect = .zero
    private var memRight: CGFloat = 0
    private var isRow = false

    /// 실행 중인 앱 칸에 메모리 숫자 달기
    func trackMemory(pid: pid_t) {
        guard Tile.showMemory, pid > 0 else { return }
        memPID = pid
        let l = NSTextField(labelWithString: "")
        l.font = .monospacedDigitSystemFont(ofSize: isRow ? 11 * Tile.fontScale : 9 * max(0.8, Tile.fontScale), weight: .regular)
        l.alignment = isRow ? .right : .center
        l.textColor = isRow ? .secondaryLabelColor : .tertiaryLabelColor   // 격자 보기: 이름 밑 연한 작은 글자
        addSubview(l)
        memLabel = l
        Tile.memTiles.add(self)
        setMemory(Tile.memCache[pid])
    }

    func setMemory(_ bytes: UInt64?) {
        guard let l = memLabel else { return }
        guard let bytes, bytes > 0 else {
            l.isHidden = true
            return
        }
        l.isHidden = false
        l.stringValue = AppMemory.text(bytes)
        l.toolTip = "메모리 \(AppMemory.text(bytes)) (도우미 프로세스 포함, 활동 모니터 '메모리' 기준)"
        if isRow {
            l.frame = NSRect(x: memRight - 56, y: (frame.height - 15) / 2, width: 56, height: 15)
        } else {
            // 격자 보기: 이름 밑 가운데에 "● 2.3 GB" (초록 점은 숫자 왼쪽에 붙여서 같이 보임)
            l.frame = NSRect(x: 2, y: 3, width: frame.width - 4, height: Tile.memLine)
            if let dot = runDot {
                let tw = ceil(l.attributedStringValue.size().width)
                let d: CGFloat = 5
                dot.frame = NSRect(x: (frame.width - tw) / 2 - d - 4 + 2, y: l.frame.midY - d / 2, width: d, height: d)
                dot.layer?.cornerRadius = d / 2
                // 숫자와 점을 합친 덩어리가 가운데 오게 숫자를 조금 오른쪽으로
                l.frame.origin.x += (d + 4) / 2
                dot.frame.origin.x += (d + 4) / 2
            }
        }
    }

    /// 실행 중인 앱 종료 버튼 (마우스를 올렸을 때만 보임). ⌥ 누르고 누르면 강제 종료
    func addQuitButton(_ quit: @escaping (_ force: Bool) -> Void) {
        let b = ActionButton(title: "", symbol: "xmark.circle.fill") { _ in
            quit(NSEvent.modifierFlags.contains(.option))
        }
        b.isBordered = false
        b.contentTintColor = .secondaryLabelColor
        b.symbolConfiguration = .init(pointSize: 14, weight: .semibold)
        b.toolTip = "종료 · ⌥ 누르고 누르면 강제 종료"
        let rowHeight = Tile.rowHeight(icon: 0)
        if frame.height <= rowHeight + 20 && frame.width > frame.height * 2 {
            // 목록 보기: 줄 오른쪽 끝 (초록 점 자리)
            let c = runDot.map { NSPoint(x: $0.frame.midX, y: $0.frame.midY) } ?? NSPoint(x: frame.width - 19, y: frame.height / 2)
            b.frame = NSRect(x: c.x - 11, y: c.y - 11, width: 22, height: 22)
        } else {
            // 격자 보기: 칸 오른쪽 위
            b.frame = NSRect(x: frame.width - 24, y: frame.height - 24, width: 22, height: 22)
        }
        b.isHidden = !hovering
        addSubview(b)
        quitButton = b
    }
    private let editing: Bool

    /// 목록 보기 한 줄 높이
    static func rowHeight(icon: CGFloat) -> CGFloat { max(listIcon(icon), ceil(16 * fontScale)) + 10 }
    static func listIcon(_ icon: CGFloat) -> CGFloat { min(max(icon, 18), 32) }

    init(name: String, icon: NSImage, iconSize: CGFloat, running: Bool, found: Bool,
         editing: Bool, menu m: NSMenu?, onRemove: (() -> Void)?, badge: String? = nil, listWidth: CGFloat? = nil) {
        self.editing = editing
        let s = listWidth.map { NSSize(width: $0, height: Tile.rowHeight(icon: iconSize)) } ?? Tile.size(icon: iconSize)
        super.init(frame: NSRect(origin: .zero, size: s))
        menu = m
        toolTip = found ? (running ? "\(name) — 실행 중 (클릭하면 앞으로)" : "\(name) — 클릭해서 실행")
                        : "\(name) — 앱을 찾을 수 없음"
        if listWidth != nil {
            buildRow(name: name, icon: icon, iconSize: iconSize, running: running, found: found, onRemove: onRemove, badge: badge)
            return
        }

        // 칸 안쪽은 아래에서 위로: 초록 점 → 이름 → 아이콘
        let iv = NSImageView(frame: NSRect(x: (s.width - iconSize) / 2, y: 9 + ceil(16 * Tile.fontScale) + Tile.memLine, width: iconSize, height: iconSize))
        iv.image = icon
        iv.imageScaling = .scaleProportionallyUpOrDown
        if !found { iv.alphaValue = 0.35 }
        addSubview(iv)
        iconFrame = iv.frame

        let label = NSTextField(labelWithString: name)
        label.frame = NSRect(x: 2, y: 5 + Tile.memLine, width: s.width - 4, height: ceil(16 * Tile.fontScale))
        label.alignment = .center
        label.font = .systemFont(ofSize: (iconSize < 40 ? 10 : 12) * Tile.fontScale)
        label.lineBreakMode = .byTruncatingTail
        addSubview(label)

        if let badge {
            let b = NSTextField(labelWithString: badge)
            b.font = .systemFont(ofSize: 10, weight: .semibold)
            b.textColor = .white
            b.alignment = .center
            b.wantsLayer = true
            b.drawsBackground = false
            b.layer?.backgroundColor = (badge == "업데이트" ? NSColor.systemOrange : NSColor.launcherAccent).cgColor
            b.layer?.cornerRadius = 7
            b.sizeToFit()
            let bw = b.frame.width + 10
            b.frame = NSRect(x: min(s.width - bw - 2, (s.width + iconSize) / 2 - bw / 2), y: s.height - 18, width: bw, height: 15)
            addSubview(b)
        }
        if running {
            let dot = NSView(frame: NSRect(x: s.width / 2 - 2, y: 0, width: 4, height: 4))
            dot.wantsLayer = true
            dot.layer?.backgroundColor = NSColor.systemGreen.cgColor
            dot.layer?.cornerRadius = 2
            dot.isHidden = Tile.hideRunDot
            addSubview(dot)
            runDot = dot
        }

        // 편집 모드: 왼쪽 위에 빨간 ⊖ 버튼
        if editing, let onRemove {
            let b = ActionButton(title: "", symbol: "minus.circle.fill") { _ in onRemove() }
            b.isBordered = false
            b.contentTintColor = .systemRed
            b.symbolConfiguration = .init(pointSize: 18, weight: .bold)
            b.toolTip = "런처에서 빼기"
            b.frame = NSRect(x: iv.frame.minX - 10, y: iv.frame.maxY - 14, width: 24, height: 24)
            addSubview(b)
        }
    }

    /// 목록 보기: [아이콘] 이름 ………… [표시] ● (편집 중이면 맨 오른쪽 ⊖)
    private func buildRow(name: String, icon: NSImage, iconSize: CGFloat, running: Bool, found: Bool,
                          onRemove: (() -> Void)?, badge: String?) {
        let s = frame.size
        let li = Tile.listIcon(iconSize)
        let iv = NSImageView(frame: NSRect(x: 8, y: (s.height - li) / 2, width: li, height: li))
        iv.image = icon
        iv.imageScaling = .scaleProportionallyUpOrDown
        if !found { iv.alphaValue = 0.35 }
        addSubview(iv)

        var right = s.width - 8
        if editing, let onRemove {
            let b = ActionButton(title: "", symbol: "minus.circle.fill") { _ in onRemove() }
            b.isBordered = false
            b.contentTintColor = .systemRed
            b.symbolConfiguration = .init(pointSize: 15, weight: .bold)
            b.toolTip = "런처에서 빼기"
            b.frame = NSRect(x: right - 22, y: (s.height - 22) / 2, width: 22, height: 22)
            addSubview(b)
            right -= 26
        }
        if running {
            let dot = NSView(frame: NSRect(x: right - 7, y: (s.height - 7) / 2, width: 7, height: 7))
            dot.wantsLayer = true
            dot.layer?.backgroundColor = NSColor.systemGreen.cgColor
            dot.layer?.cornerRadius = 3.5
            dot.toolTip = "실행 중"
            addSubview(dot)
            runDot = dot
            right -= 14
            // 메모리 숫자 자리 (trackMemory 가 채움)
            isRow = true
            if Tile.showMemory { memRight = right; right -= 60 }
        }
        if let badge {
            let b = NSTextField(labelWithString: badge)
            b.font = .systemFont(ofSize: 10, weight: .semibold)
            b.textColor = .white
            b.alignment = .center
            b.wantsLayer = true
            b.layer?.backgroundColor = (badge == "업데이트" ? NSColor.systemOrange : NSColor.launcherAccent).cgColor
            b.layer?.cornerRadius = 7
            b.sizeToFit()
            let bw = b.frame.width + 10
            b.frame = NSRect(x: right - bw, y: (s.height - 15) / 2, width: bw, height: 15)
            addSubview(b)
            right -= bw + 6
        }
        let label = NSTextField(labelWithString: name)
        label.font = .systemFont(ofSize: 13 * Tile.fontScale)
        label.lineBreakMode = .byTruncatingTail
        label.sizeToFit()
        let lx = iv.frame.maxX + 10
        label.frame = NSRect(x: lx, y: (s.height - label.frame.height) / 2, width: max(10, right - lx - 4), height: label.frame.height)
        if !found { label.textColor = .secondaryLabelColor }
        addSubview(label)
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { false }
    /// 위젯을 끌어 옮길 때 앱 아이콘 위에서 누르면 창이 아니라 클릭으로 처리
    override var mouseDownCanMoveWindow: Bool { false }

    // 클릭은 실행, 조금 끌면 아이콘을 다른 자리·카테고리로 옮기기
    var appID = ""
    private var downPoint: NSPoint?
    private var dragged = false

    override func mouseDown(with event: NSEvent) {
        HoverTip.shared.hide()
        downPoint = event.locationInWindow
        dragged = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard !dragged, let start = downPoint, !appID.isEmpty else { return }
        let p = event.locationInWindow
        guard hypot(p.x - start.x, p.y - start.y) > 4 else { return }
        dragged = true
        hovering = false
        let item = NSPasteboardItem()
        item.setString(appID, forType: .launcherApp)
        let di = NSDraggingItem(pasteboardWriter: item)
        di.setDraggingFrame(bounds, contents: snapshot())
        beginDraggingSession(with: [di], event: event, source: self)
    }

    private func snapshot() -> NSImage {
        let rep = bitmapImageRepForCachingDisplay(in: bounds)!
        cacheDisplay(in: bounds, to: rep)
        let img = NSImage(size: bounds.size)
        img.addRepresentation(rep)
        return img
    }

    override func updateTrackingAreas() {
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways], owner: self))
    }
    /// 스크롤로 옮겨 다니는 강조 (마우스를 떼도 남음)
    var focused = false { didSet { if focused != oldValue { needsDisplay = true } } }
    var onHoverIn: (() -> Void)?
    override func mouseEntered(with event: NSEvent) { hovering = true; onHoverIn?(); HoverTip.shared.schedule(tip, for: self) }
    override func mouseExited(with event: NSEvent) { hovering = false; HoverTip.shared.hide(for: self) }

    /// 말풍선 글: macOS 기본 말풍선 대신 HoverTip 으로 보여 준다
    private var tip: String?
    override var toolTip: String? {
        get { tip }
        set { tip = newValue }
    }
    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { HoverTip.shared.hide(for: self) }
        super.viewWillMove(toWindow: newWindow)
    }
    override func scrollWheel(with event: NSEvent) {
        HoverTip.shared.hide(for: self)
        super.scrollWheel(with: event)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard hovering || focused, !editing else { return }
        NSColor.labelColor.withAlphaComponent(0.08).setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 2, dy: 2), xRadius: 12, yRadius: 12).fill()
    }

    override func mouseUp(with event: NSEvent) {
        defer { downPoint = nil }
        if !editing, !dragged, bounds.contains(convert(event.locationInWindow, from: nil)) { onClick?() }
    }
}

extension Tile: NSDraggingSource {
    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .withinApplication ? .move : []
    }
}

extension NSPasteboard.PasteboardType {
    static let launcherApp = NSPasteboard.PasteboardType("local.jaeyeong.launcher.app")
    static let launcherCategory = NSPasteboard.PasteboardType("local.jaeyeong.launcher.category")
}

/// 카테고리(왼쪽 목록 칸 · 제목 줄)를 끌어서 순서 바꾸기
final class CategoryDragSource: NSObject, NSDraggingSource {
    static let shared = CategoryDragSource()
    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .withinApplication ? .move : []
    }
    @MainActor
    static func begin(from view: NSView, event: NSEvent, cat: Int) {
        let item = NSPasteboardItem()
        item.setString(String(cat), forType: .launcherCategory)
        let di = NSDraggingItem(pasteboardWriter: item)
        let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
        view.cacheDisplay(in: view.bounds, to: rep)
        let img = NSImage(size: view.bounds.size)
        img.addRepresentation(rep)
        di.setDraggingFrame(view.bounds, contents: img)
        view.beginDraggingSession(with: [di], event: event, source: CategoryDragSource.shared)
    }
}

/// 끌어다 놓을 자리: 어느 카테고리의 몇 번째에 들어갈지 + 화면에 그릴 위치
struct DropTarget {
    var cat: Int
    var index: Int
    var section: NSRect
    var caret: NSRect
}

/// 아이콘 격자. 위에서 아래로 쌓이도록 좌표를 뒤집음.
/// 앱 아이콘을 끌어 다른 자리·카테고리로 옮기거나, Finder에서 .app 을 끌어다 놓으면 추가
final class GridView: NSView {
    override var isFlipped: Bool { true }
    /// 마우스가 움직일 때 위치 (밖으로 나가면 nil) — 호버로 펼친 카테고리를 다시 접을 때 씀
    var onMouseMoved: ((NSPoint?) -> Void)?
    /// 스크롤을 먼저 가져가 볼 곳 (true 를 돌려주면 목록 스크롤은 하지 않음)
    var onScrollFirst: ((NSEvent) -> Bool)?
    override func scrollWheel(with event: NSEvent) {
        if let f = onScrollFirst, f(event) { return }
        super.scrollWheel(with: event)
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    override func mouseMoved(with event: NSEvent) { onMouseMoved?(convert(event.locationInWindow, from: nil)) }
    override func mouseExited(with event: NSEvent) { onMouseMoved?(nil) }
    var target: ((NSPoint) -> DropTarget?)?
    var onDropApps: (([URL], DropTarget) -> Void)?
    var onMoveApp: ((String, DropTarget) -> Void)?
    var categoryTarget: ((NSPoint) -> DropTarget?)?
    var onMoveCategory: ((Int, Int) -> Void)?
    private var current: DropTarget? { didSet { needsDisplay = true } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([.fileURL, .launcherApp, .launcherCategory])
    }
    required init?(coder: NSCoder) { fatalError() }

    private func appURLs(_ info: NSDraggingInfo) -> [URL] {
        let urls = info.draggingPasteboard.readObjects(forClasses: [NSURL.self],
                                                       options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        return urls.filter { $0.pathExtension == "app" }
    }
    private func movingID(_ info: NSDraggingInfo) -> String? {
        info.draggingPasteboard.string(forType: .launcherApp)
    }
    private func movingCategory(_ info: NSDraggingInfo) -> Int? {
        info.draggingPasteboard.string(forType: .launcherCategory).flatMap { Int($0) }
    }
    private func update(_ info: NSDraggingInfo) -> NSDragOperation {
        if movingCategory(info) != nil {
            current = categoryTarget?(convert(info.draggingLocation, from: nil))
            return current == nil ? [] : .move
        }
        let isMove = movingID(info) != nil
        guard isMove || !appURLs(info).isEmpty else { current = nil; return [] }
        current = target?(convert(info.draggingLocation, from: nil))
        return current == nil ? [] : (isMove ? .move : .copy)
    }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { update(sender) }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { update(sender) }
    override func draggingExited(_ sender: NSDraggingInfo?) { current = nil }
    override func draggingEnded(_ sender: NSDraggingInfo) { current = nil }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        if let from = movingCategory(sender) {
            current = nil
            guard let t = categoryTarget?(convert(sender.draggingLocation, from: nil)) else { return false }
            DispatchQueue.main.async { self.onMoveCategory?(from, t.index) }
            return true
        }
        guard let t = target?(convert(sender.draggingLocation, from: nil)) else { current = nil; return false }
        current = nil
        if let id = movingID(sender) {
            // 화면을 다시 그리는 건 끌기가 완전히 끝난 다음에
            DispatchQueue.main.async { self.onMoveApp?(id, t) }
            return true
        }
        let urls = appURLs(sender)
        guard !urls.isEmpty else { return false }
        DispatchQueue.main.async { self.onDropApps?(urls, t) }
        return true
    }
    override func draw(_ dirtyRect: NSRect) {
        guard let t = current else { return }
        // 들어갈 카테고리 영역은 옅게, 들어갈 자리는 세로 막대로
        NSColor.launcherAccent.withAlphaComponent(0.10).setFill()
        let p = NSBezierPath(roundedRect: t.section, xRadius: 10, yRadius: 10)
        p.fill()
        NSColor.launcherAccent.withAlphaComponent(0.6).setStroke()
        p.lineWidth = 1.5
        p.stroke()
        NSColor.launcherAccent.setFill()
        NSBezierPath(roundedRect: t.caret, xRadius: 1.5, yRadius: 1.5).fill()
    }
}

/// 위젯 모드 창: 제목 막대가 없어도 키 입력(이름 입력 등)을 받을 수 있게
final class WidgetWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

/// 둥근 모서리 마스크 (위젯 카드 모양)
/// 위젯처럼 부드럽게 굽은 모서리(연속 곡률, "스쿼클") 사각형
func continuousRect(_ rect: NSRect, radius r0: CGFloat) -> NSBezierPath {
    let k: CGFloat = 1.52866
    let r = max(0, min(r0, min(rect.width, rect.height) / 2 / k))
    let pts: [(CGFloat, CGFloat)] = [(1.08849, 0), (0.86840, 0.02134), (0.66993, 0.06359),
                                     (0.37081, 0.16201), (0.16201, 0.37081), (0.06359, 0.66993),
                                     (0.02134, 0.86840), (0, 1.08849), (0, k)]
    let corners: [(NSPoint, NSPoint, NSPoint)] = [
        (NSPoint(x: rect.minX, y: rect.maxY), NSPoint(x: 1, y: 0), NSPoint(x: 0, y: -1)),
        (NSPoint(x: rect.minX, y: rect.minY), NSPoint(x: 0, y: 1), NSPoint(x: 1, y: 0)),
        (NSPoint(x: rect.maxX, y: rect.minY), NSPoint(x: -1, y: 0), NSPoint(x: 0, y: 1)),
        (NSPoint(x: rect.maxX, y: rect.maxY), NSPoint(x: 0, y: -1), NSPoint(x: -1, y: 0)),
    ]
    let p = NSBezierPath()
    for (i, (c, u, v)) in corners.enumerated() {
        func pt(_ a: (CGFloat, CGFloat)) -> NSPoint { NSPoint(x: c.x + (a.0 * u.x + a.1 * v.x) * r, y: c.y + (a.0 * u.y + a.1 * v.y) * r) }
        let start = pt((k, 0))
        if i == 0 { p.move(to: start) } else { p.line(to: start) }
        for j in stride(from: 0, to: 9, by: 3) { p.curve(to: pt(pts[j + 2]), controlPoint1: pt(pts[j]), controlPoint2: pt(pts[j + 1])) }
    }
    p.close()
    return p
}

func roundedMask(_ r: CGFloat) -> NSImage {
    let e = ceil(r * 1.53) + 1
    let img = NSImage(size: NSSize(width: e * 2 + 1, height: e * 2 + 1), flipped: false) { rect in
        NSColor.black.setFill()
        continuousRect(rect, radius: r).fill()
        return true
    }
    img.capInsets = NSEdgeInsets(top: e, left: e, bottom: e, right: e)
    img.resizingMode = .stretch
    return img
}

/// 위젯 높이: 0 바탕화면(다른 창 뒤) · 1 일반 창처럼 · 2 항상 위
let widgetLevels: [(String, NSWindow.Level)] = [
    ("바탕화면에 붙이기 (다른 창 뒤)", NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)),
    ("일반 창처럼", .normal),
    ("항상 위에", .floating),
]

/// 창 끌어 옮기기: 마우스를 직접 따라가며 창 자리를 옮김
/// (시스템 끌기 performDrag 는 다른 앱을 쓰다가 잡으면 안 움직일 때가 있고, 끄는 동안 창 자리도 늦게 알려 줌)
@MainActor
enum WindowDrag {
    static func run(_ w: NSWindow) {
        let start = NSEvent.mouseLocation, origin = w.frame.origin
        var moving = false
        w.trackEvents(matching: [.leftMouseDragged, .leftMouseUp], timeout: .infinity, mode: .eventTracking) { ev, stop in
            guard let ev, ev.type != .leftMouseUp else { stop.pointee = true; return }
            let m = NSEvent.mouseLocation
            // 누르기만 해서는 옮기기(격자 표시)로 안 들어감: 4pt 넘게 움직여야 시작
            if !moving {
                guard hypot(m.x - start.x, m.y - start.y) >= 4 else { return }
                moving = true
                EdgeDock.dock(for: w)?.beginWatch()   // 끄는 동안 붙을 자리 보여 주기 (도구함 창 · 떼어 낸 플레이어)
            }
            let want = NSPoint(x: (origin.x + m.x - start.x).rounded(), y: (origin.y + m.y - start.y).rounded())
            w.setFrameOrigin(want)
            // 진단: 끄는 동안 마우스가 간 거리 · 창이 간 거리 (설정값 dragDebug 가 켜져 있을 때만)
            if UserDefaults.standard.bool(forKey: "dragDebug") {
                let got = w.frame.origin
                DragLog.add(String(format: "move mouse=(%.0f,%.0f) want=(%.0f,%.0f) got=(%.0f,%.0f) diff=(%.0f,%.0f)",
                                   m.x - start.x, m.y - start.y, want.x - origin.x, want.y - origin.y, got.x - origin.x, got.y - origin.y, got.x - want.x, got.y - want.y))
            }
        }
    }
}

/// 끌기 진단 기록 (~/MyLauncher/drag-debug.txt)
@MainActor enum DragLog {
    static func add(_ line: String) {
        let u = URL(fileURLWithPath: NSHomeDirectory() + "/MyLauncher/drag-debug.txt")
        let t = String(format: "%.3f ", Date().timeIntervalSince1970.truncatingRemainder(dividingBy: 1000))
        if let h = try? FileHandle(forWritingTo: u) { h.seekToEndOfFile(); h.write((t + line + "\n").data(using: .utf8)!); try? h.close() }
        else { try? (t + line + "\n").write(to: u, atomically: true, encoding: .utf8) }
    }
}

/// 마우스를 올리면 잠깐 맨 앞으로 (바탕화면 위 · 일반 창처럼 둔 카드가 다른 창 뒤에 가려 있어도 보이게), 벗어나면 원래 높이로
/// 카드 맨 아래에 깔리는 투명한 판 (마우스는 통과, 들어오고 나가는 것만 봄)
final class HoverRaise: NSView {
    /// 원래 놓이는 높이
    var base: () -> NSWindow.Level = { .normal }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    /// 마우스 올렸을 때: 0 바로 앞으로 · 1 잠시 멈춰 있으면 앞으로(기본) · 2 안 올라옴
    static var mode: Int {
        get { UserDefaults.standard.object(forKey: "hoverRaiseMode") as? Int ?? 1 }
        set { UserDefaults.standard.set(newValue, forKey: "hoverRaiseMode") }
    }
    /// 멈춰 있어야 하는 시간
    static let dwell: TimeInterval = 0.6
    private var waitID = 0
    override func mouseEntered(with event: NSEvent) {
        guard window != nil, base().rawValue < NSWindow.Level.floating.rawValue else { return }
        switch HoverRaise.mode {
        case 0: raise()
        case 1: waitID += 1; waitStill(waitID, last: NSEvent.mouseLocation, still: 0)
        default: break
        }
    }
    /// 지나가다 스친 건 무시: 마우스가 창 안에서 거의 안 움직이고 dwell 만큼 머물러야 올림
    private func waitStill(_ id: Int, last: NSPoint, still: TimeInterval) {
        let step = 0.1
        DispatchQueue.main.asyncAfter(deadline: .now() + step) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, id == self.waitID, let w = self.window, w.level != .floating else { return }
                let m = NSEvent.mouseLocation
                guard NSMouseInRect(m, w.frame, false) else { return }
                let calm = hypot(m.x - last.x, m.y - last.y) < 6
                let t = calm ? still + step : 0
                if t >= HoverRaise.dwell { self.raise() } else { self.waitStill(id, last: m, still: t) }
            }
        }
    }
    private func raise() {
        // 그 사이 창을 닫았으면(⌄ 로 접기 등) 다시 띄우지 않음 — 마우스가 창 자리에 가만히 있으면 접은 창이 도로 떴음
        guard let w = window, w.isVisible else { return }
        w.level = .floating
        w.orderFrontRegardless()
    }
    override func mouseExited(with event: NSEvent) { waitID += 1; lower() }
    /// 화면 끝에서 펼쳤을 때: 다른 창 뒤에 깔리는 높이면 잠깐 맨 앞으로, 마우스가 창을 벗어나면 원래 높이로
    static func raiseWhileHovered(_ w: NSWindow) {
        let base = w.level
        guard base.rawValue < NSWindow.Level.floating.rawValue else { return }
        w.level = .floating
        w.orderFrontRegardless()
        func check() {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak w] in
                MainActor.assumeIsolated {
                    guard let w, w.level == .floating else { return }
                    if w.isVisible && (NSEvent.pressedMouseButtons != 0 || NSMouseInRect(NSEvent.mouseLocation, w.frame.insetBy(dx: -4, dy: -4), false)) { check(); return }
                    w.level = base
                }
            }
        }
        // 펼치는 동안 마우스가 아직 손잡이 쪽에 있을 수 있어서 처음엔 조금 넉넉히 기다림
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { check() }
    }
    /// 끄는 중 · 버튼을 누르고 있으면 놓은 다음에 내림 (마우스가 다시 안에 있으면 그대로)
    private func lower() {
        // 판이 새로 깔려도(다시 그리기) 내릴 수 있게, 기억 대신 지금 창 높이로 판단
        guard let w = window, w.level == .floating, base().rawValue < NSWindow.Level.floating.rawValue else { return }
        if NSEvent.pressedMouseButtons != 0 || NSMouseInRect(NSEvent.mouseLocation, w.frame, false) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in MainActor.assumeIsolated { self?.lower() } }
            return
        }
        w.level = base()
    }
}

/// 빈 곳을 잡고 끌면 창이 움직이는 판 (검색 줄 · 탭 줄 바탕). 위치 고정이면 안 움직임
final class DragArea: NSView {
    var isLocked: () -> Bool = { false }
    var flippedLayout = false
    override var isFlipped: Bool { flippedLayout }
    override var mouseDownCanMoveWindow: Bool { false }
    // 다른 앱을 쓰다가 잡아도 첫 클릭부터 끌림 (없으면 첫 클릭은 창을 앞으로 가져오기만 해서 '될 때 · 안 될 때' 가 생김)
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {
        guard !isLocked(), let w = window else { return }
        WindowDrag.run(w)
        OnScreen.fix(w)        // 모니터 밖으로 끌었으면 다시 안으로
    }
}

/// 앱 목록 접기 손잡이: 어두운 알약 + 화살표 (화면 끝 접기 손잡이와 같은 모양, 가로로)
final class FoldPill: NSView {
    private let folded: Bool
    private let action: () -> Void
    private var hovering = false { didSet { needsDisplay = true } }
    init(folded: Bool, action: @escaping () -> Void) {
        self.folded = folded
        self.action = action
        super.init(frame: .zero)
        toolTip = folded ? "앱 목록 펼치기" : "앱 목록 접기"
    }
    required init?(coder: NSCoder) { fatalError() }
    override var mouseDownCanMoveWindow: Bool { false }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with e: NSEvent) { hovering = true }
    override func mouseExited(with e: NSEvent) { hovering = false }
    override func mouseDown(with e: NSEvent) {}
    override func mouseUp(with e: NSEvent) {
        if bounds.contains(convert(e.locationInWindow, from: nil)) { action() }
    }
    override func draw(_ r: NSRect) {
        let p = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: bounds.height / 2, yRadius: bounds.height / 2)
        NSColor(white: hovering ? 0.24 : 0.16, alpha: 0.95).setFill()
        p.fill()
        NSColor(white: 1, alpha: 0.15).setStroke()
        p.lineWidth = 1
        p.stroke()
        guard let img = NSImage(systemSymbolName: folded ? "chevron.down" : "chevron.up", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 8, weight: .bold)) else { return }
        let tinted = NSImage(size: img.size, flipped: false) { rr in
            img.draw(in: rr)
            NSColor(white: 1, alpha: self.hovering ? 0.95 : 0.7).set()
            rr.fill(using: .sourceAtop)
            return true
        }
        let sz = tinted.size
        tinted.draw(in: NSRect(x: bounds.midX - sz.width / 2, y: bounds.midY - sz.height / 2, width: sz.width, height: sz.height))
    }
}

/// 위젯 맨 위 손잡이: 잡고 끌면 창이 움직이고, 더블클릭하면 화면 위쪽 가운데로
final class DragHandle: NSView {
    var isLocked: () -> Bool = { false }
    var onDoubleClick: (() -> Void)?
    private var hovering = false { didSet { needsDisplay = true } }

    override func draw(_ dirtyRect: NSRect) {
        let w: CGFloat = hovering ? 44 : 36
        let r = NSRect(x: (bounds.width - w) / 2, y: (bounds.height - 5) / 2, width: w, height: 5)
        NSColor.labelColor.withAlphaComponent(hovering ? (isLocked() ? 0.2 : 0.45) : 0.22).setFill()
        NSBezierPath(roundedRect: r, xRadius: 2.5, yRadius: 2.5).fill()
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect, .cursorUpdate], owner: self))
    }
    override func mouseEntered(with event: NSEvent) {
        hovering = true
        toolTip = isLocked() ? "위치 고정됨 — 🔒 를 눌러 풀 수 있어요" : "잡고 끌어서 옮기기"
    }
    override func mouseExited(with event: NSEvent) { hovering = false }
    override func cursorUpdate(with event: NSEvent) {
        (isLocked() ? NSCursor.arrow : NSCursor.openHand).set()
    }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {
        // 끌어서 옮기기만 (여러 번 눌러도 다른 동작 없음)
        guard !isLocked(), let w = window else { return }
        NSCursor.closedHand.set()
        WindowDrag.run(w)
        NSCursor.openHand.set()
        OnScreen.fix(w)
    }
}

/// 아래 손잡이: 위아래로 끌면 앱 목록 높이 조절, 더블클릭하면 자동 높이
/// 창 왼쪽 · 오른쪽 테두리: 잡고 끌면 창 폭 조절 (보이지 않는 얇은 띠, 마우스를 대면 ↔ 커서)
final class EdgeResizer: NSView {
    var onBegin: (() -> Void)?
    var onDrag: ((CGFloat) -> Void)?      // 처음 누른 곳에서 오른쪽(세로면 아래쪽)으로 움직인 거리
    var onReset: (() -> Void)?
    /// 손을 뗐을 때
    var onEnd: (() -> Void)?
    /// true 면 위아래로 끌어서 높이 조절
    var vertical = false
    private var cursor: NSCursor { vertical ? .resizeUpDown : .resizeLeftRight }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect, .cursorUpdate], owner: self))
    }
    // 창 밖에서 들어올 때는 cursorUpdate 가 안 오는 경우가 있어서 (창이 키 창이 아닐 때) 들어오고 · 움직일 때도 직접 바꿈
    override func cursorUpdate(with event: NSEvent) { cursor.set() }
    override func mouseEntered(with event: NSEvent) {
        toolTip = vertical ? "위아래로 끌어서 창 높이 조절 · 더블클릭하면 기본 높이" : "좌우로 끌어서 창 폭 조절 · 더블클릭하면 기본 폭"
        cursor.set()
    }
    override func mouseMoved(with event: NSEvent) { cursor.set() }
    override func mouseExited(with event: NSEvent) { NSCursor.arrow.set() }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { onReset?(); return }
        guard let w = window else { return }
        let start = NSEvent.mouseLocation
        onBegin?()
        cursor.push()
        w.trackEvents(matching: [.leftMouseDragged, .leftMouseUp], timeout: .infinity, mode: .eventTracking) { [weak self] ev, stop in
            guard let self, let ev, ev.type != .leftMouseUp else { stop.pointee = true; return }
            let m = NSEvent.mouseLocation
            let f0 = w.frame
            self.onDrag?(self.vertical ? start.y - m.y : m.x - start.x)
            if UserDefaults.standard.bool(forKey: "dragDebug") {
                let f = w.frame
                DragLog.add(String(format: "edge%@ mouse=(%.0f,%.0f) frame=(x%.0f y%.0f w%.0f h%.0f) step=(w%+.0f h%+.0f)", self.vertical ? "V" : "H",
                                   m.x - start.x, m.y - start.y, f.minX, f.minY, f.width, f.height, f.width - f0.width, f.height - f0.height))
            }
        }
        NSCursor.pop()
        onEnd?()
    }
}

/// 창 테두리 · 모서리를 잡고 크기 조절 (어느 변 · 모서리인지에 따라 커서도 바뀜)
final class FrameResizer: NSView {
    struct Edges: OptionSet { let rawValue: Int
        static let left = Edges(rawValue: 1), right = Edges(rawValue: 2), top = Edges(rawValue: 4), bottom = Edges(rawValue: 8) }
    let edges: Edges
    var onBegin: (() -> Void)?
    var onDrag: ((CGFloat, CGFloat) -> Void)?   // 처음 누른 곳에서 마우스가 움직인 거리 (x 오른쪽 +, y 위 +)
    var onReset: (() -> Void)?
    /// 손을 뗐을 때
    var onEnd: (() -> Void)?
    init(_ e: Edges) { edges = e; super.init(frame: .zero) }
    required init?(coder: NSCoder) { fatalError() }
    private var cursor: NSCursor {
        let pos: NSCursor.FrameResizePosition
        switch (edges.contains(.left), edges.contains(.right), edges.contains(.top), edges.contains(.bottom)) {
        case (true, _, true, _): pos = .topLeft
        case (_, true, true, _): pos = .topRight
        case (true, _, _, true): pos = .bottomLeft
        case (_, true, _, true): pos = .bottomRight
        case (true, _, _, _): pos = .left
        case (_, true, _, _): pos = .right
        case (_, _, true, _): pos = .top
        default: pos = .bottom
        }
        return NSCursor.frameResize(position: pos, directions: .all)
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect, .cursorUpdate], owner: self))
    }
    override func cursorUpdate(with event: NSEvent) { cursor.set() }
    override func mouseEntered(with event: NSEvent) { cursor.set() }
    override func mouseMoved(with event: NSEvent) { cursor.set() }
    override func mouseExited(with event: NSEvent) { NSCursor.arrow.set() }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }   // 다른 앱을 쓰다가 바로 잡아도 됨
    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { onReset?(); return }
        guard let w = window else { return }
        let start = NSEvent.mouseLocation
        onBegin?()
        cursor.push()
        w.trackEvents(matching: [.leftMouseDragged, .leftMouseUp], timeout: .infinity, mode: .eventTracking) { [weak self] ev, stop in
            guard let self, let ev, ev.type != .leftMouseUp else { stop.pointee = true; return }
            let m = NSEvent.mouseLocation
            self.onDrag?(m.x - start.x, m.y - start.y)
            if UserDefaults.standard.bool(forKey: "dragDebug") {
                let f = w.frame
                DragLog.add(String(format: "corner mouse=(%.0f,%.0f) at=(%.0f,%.0f) frame=(x%.0f y%.0f w%.0f h%.0f) gap=(%.0f,%.0f)", m.x - start.x, m.y - start.y, m.x, m.y,
                                   f.minX, f.minY, f.width, f.height, m.x - (self.edges.contains(.left) ? f.minX : f.maxX), m.y - f.minY))
            }
        }
        NSCursor.pop()
        onEnd?()
        OnScreen.fix(w)
    }
}

final class ResizeHandle: NSView {
    var onBegin: (() -> Void)?
    var onDrag: ((CGFloat) -> Void)?      // 처음 누른 곳에서 아래로 움직인 거리
    var onReset: (() -> Void)?
    private var startY: CGFloat?
    private var hovering = false { didSet { needsDisplay = true } }

    override func draw(_ dirtyRect: NSRect) {
        let w: CGFloat = hovering ? 44 : 36
        let r = NSRect(x: (bounds.width - w) / 2, y: (bounds.height - 5) / 2, width: w, height: 5)
        NSColor.labelColor.withAlphaComponent(hovering ? 0.45 : 0.22).setFill()
        NSBezierPath(roundedRect: r, xRadius: 2.5, yRadius: 2.5).fill()
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect, .cursorUpdate], owner: self))
    }
    // 창 밖에서 들어올 때는 cursorUpdate 가 안 올 수 있어서 (창이 키 창이 아닐 때) 들어오고 · 움직일 때도 직접 바꿈
    override func mouseEntered(with event: NSEvent) {
        hovering = true
        toolTip = "위아래로 끌어서 목록 높이 조절 · 더블클릭하면 내용에 맞춤"
        NSCursor.resizeUpDown.set()
    }
    override func mouseMoved(with event: NSEvent) { NSCursor.resizeUpDown.set() }
    override func mouseExited(with event: NSEvent) { hovering = false; NSCursor.arrow.set() }
    override func cursorUpdate(with event: NSEvent) { NSCursor.resizeUpDown.set() }
    override var mouseDownCanMoveWindow: Bool { false }
    // 다른 앱을 쓰다가 바로 잡아도 첫 클릭부터 끌림 (없으면 첫 클릭은 창을 앞으로 가져오기만 함)
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { onReset?(); return }
        guard let w = window else { return }
        let start = NSEvent.mouseLocation.y
        startY = start
        onBegin?()
        NSCursor.resizeUpDown.push()
        // 손을 뗄 때까지 마우스를 직접 따라감 (끄는 동안 창 크기가 바뀌어도 끊기지 않게)
        w.trackEvents(matching: [.leftMouseDragged, .leftMouseUp], timeout: .infinity, mode: .eventTracking) { [weak self] ev, stop in
            guard let self, let ev else { stop.pointee = true; return }
            if ev.type == .leftMouseUp {
                stop.pointee = true
                return
            }
            self.onDrag?(start - NSEvent.mouseLocation.y)
        }
        NSCursor.pop()
        startY = nil
        OnScreen.fix(w)
    }
}

/// 탭 모드의 카테고리 탭: 글자 + 작은 개수, 고르면 진하게 + 밑줄 (앱을 끌어다 놓으면 그 카테고리로)
/// 휠 · 트랙패드 스크롤을 받아서 넘겨 주는 투명한 판 (카테고리 탭 줄 빈 곳용)
final class ScrollCatcher: NSView {
    var onScroll: ((NSEvent) -> Void)?
    override func scrollWheel(with event: NSEvent) { onScroll?(event) }
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) }
}

final class CategoryTab: NSView {
    var onClick: (() -> Void)?
    /// 끌어서 순서 바꿀 카테고리 번호 (도구함 카테고리일 때만)
    var dragCat: Int?
    private var downAt: NSPoint?
    private var dragged = false
    var onScroll: ((NSEvent) -> Void)?
    override func scrollWheel(with event: NSEvent) { if let onScroll { onScroll(event) } else { super.scrollWheel(with: event) } }
    private let selected: Bool
    private var hovering = false { didSet { updateColors(); needsDisplay = true } }
    private let label: NSTextField
    private let countLabel: NSTextField
    static let height: CGFloat = 26

    private var vertical = false

    init(title: String, count: Int?, selected: Bool, menu m: NSMenu?, fontScale: CGFloat, sidebarWidth: CGFloat? = nil) {
        self.selected = selected
        label = NSTextField(labelWithString: title)
        countLabel = NSTextField(labelWithString: count.map { "\($0)" } ?? "")
        super.init(frame: .zero)
        menu = m
        let fs = min(fontScale, 1.2)
        label.font = .systemFont(ofSize: 13 * fs, weight: selected ? .semibold : .regular)
        countLabel.font = .systemFont(ofSize: 10 * fs, weight: .medium)
        label.sizeToFit()
        countLabel.sizeToFit()
        let gapW: CGFloat = count == nil ? 0 : 3
        let w = ceil(label.frame.width + gapW + countLabel.frame.width)
        let ty = (CategoryTab.height - label.frame.height) / 2 + 1
        if let sw = sidebarWidth {
            // 세로 사이드바: [▌ 이름 ......... 개수]
            vertical = true
            frame.size = NSSize(width: sw, height: CategoryTab.height)
            countLabel.alignment = .right
            countLabel.setFrameOrigin(NSPoint(x: sw - countLabel.frame.width - 8, y: ty + 1))
            label.lineBreakMode = .byTruncatingTail
            label.frame = NSRect(x: 11, y: ty, width: max(10, countLabel.frame.minX - 15), height: label.frame.height)
        } else {
            frame.size = NSSize(width: w, height: CategoryTab.height)
            label.setFrameOrigin(NSPoint(x: 0, y: ty))
            countLabel.setFrameOrigin(NSPoint(x: label.frame.maxX + gapW, y: ty + 1))
        }
        addSubview(label)
        addSubview(countLabel)
        updateColors()
    }
    required init?(coder: NSCoder) { fatalError() }

    private func updateColors() {
        label.textColor = selected || hovering ? .labelColor : .secondaryLabelColor
        countLabel.textColor = selected ? .secondaryLabelColor : .tertiaryLabelColor
    }

    override func draw(_ dirtyRect: NSRect) {
        if vertical {
            if selected || hovering {
                NSColor.labelColor.withAlphaComponent(selected ? 0.10 : 0.06).setFill()
                NSBezierPath(roundedRect: bounds.insetBy(dx: 0, dy: 1), xRadius: 6, yRadius: 6).fill()
            }
            if selected {
                NSColor.launcherAccent.setFill()
                NSBezierPath(roundedRect: NSRect(x: 2, y: 6, width: 3, height: bounds.height - 12), xRadius: 1.5, yRadius: 1.5).fill()
            }
            return
        }
        guard selected else { return }
        NSColor.launcherAccent.setFill()
        NSBezierPath(roundedRect: NSRect(x: 0, y: 1, width: bounds.width, height: 2.5), xRadius: 1.25, yRadius: 1.25).fill()
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }
    override var mouseDownCanMoveWindow: Bool { false }
    override func mouseDown(with event: NSEvent) { downAt = event.locationInWindow; dragged = false }
    override func mouseDragged(with event: NSEvent) {
        guard !dragged, let c = dragCat, let a = downAt else { return }
        let p = event.locationInWindow
        guard hypot(p.x - a.x, p.y - a.y) > 4 else { return }
        dragged = true
        CategoryDragSource.begin(from: self, event: event, cat: c)
    }
    override func mouseUp(with event: NSEvent) {
        defer { downAt = nil }
        if !dragged, bounds.contains(convert(event.locationInWindow, from: nil)) { onClick?() }
    }
}

/// 카테고리 제목 줄 (이름 + 구분선). 우클릭하면 카테고리 메뉴
final class HeaderView: NSView {
    var onClick: (() -> Void)?
    var onHover: (() -> Void)?
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { onHover?() }

    init(frame: NSRect, title: String, count: Int, menu m: NSMenu, lineStart: CGFloat, folded: Bool? = nil) {
        super.init(frame: frame)
        menu = m
        var x = lineStart
        // 접을 수 있는 카테고리면 ▸ / ▾ 표시
        if let folded {
            let chev = NSImageView(frame: NSRect(x: x - 2, y: (frame.height - 12) / 2, width: 12, height: 12))
            chev.image = NSImage(systemSymbolName: folded ? "chevron.right" : "chevron.down", accessibilityDescription: nil)
            chev.symbolConfiguration = .init(pointSize: 10, weight: .bold)
            chev.contentTintColor = .secondaryLabelColor
            addSubview(chev)
            x += 14
        }
        let l = NSTextField(labelWithString: title)
        l.font = .boldSystemFont(ofSize: 12 * Tile.fontScale)
        l.textColor = .secondaryLabelColor
        l.sizeToFit()
        l.setFrameOrigin(NSPoint(x: x, y: (frame.height - l.frame.height) / 2))
        addSubview(l)
        let c = NSTextField(labelWithString: "\(count)")
        c.font = .systemFont(ofSize: 11)
        c.textColor = .tertiaryLabelColor
        c.sizeToFit()
        c.setFrameOrigin(NSPoint(x: l.frame.maxX + 6, y: (frame.height - c.frame.height) / 2))
        addSubview(c)
        let lineX = c.frame.maxX + 8
        let line = NSBox(frame: NSRect(x: lineX, y: frame.height / 2, width: max(0, frame.width - lineStart - lineX), height: 1))
        line.boxType = .separator
        addSubview(line)
        toolTip = folded == nil ? "우클릭: 이름 바꾸기 · 순서 · 삭제 · 여기에 앱 추가"
                                : "클릭: 접기/펼치기 · 우클릭: 이름 바꾸기 · 순서 · 삭제 · 여기에 앱 추가"
    }
    required init?(coder: NSCoder) { fatalError() }

    /// 끌어서 순서 바꿀 카테고리 번호
    var dragCat: Int?
    private var downAt: NSPoint?
    private var dragged = false
    override var mouseDownCanMoveWindow: Bool { onClick == nil && dragCat == nil }
    override func mouseDown(with event: NSEvent) {
        downAt = event.locationInWindow; dragged = false
        if onClick == nil && dragCat == nil { super.mouseDown(with: event) }
    }
    override func mouseDragged(with event: NSEvent) {
        guard !dragged, let c = dragCat, let a = downAt else { return }
        let p = event.locationInWindow
        guard hypot(p.x - a.x, p.y - a.y) > 4 else { return }
        dragged = true
        CategoryDragSource.begin(from: self, event: event, cat: c)
    }
    override func mouseUp(with event: NSEvent) {
        defer { downAt = nil }
        if !dragged, bounds.contains(convert(event.locationInWindow, from: nil)) { onClick?() }
    }
}

// MARK: - 앱

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let d = UserDefaults.standard
    var cats: [Category] = []
    var cols = 4
    /// 앱 보기 방식: 격자(아이콘) / 목록(세로 한 줄씩)
    var listMode = false
    var rows = 1
    var iconSize: CGFloat = 64
    var editing = false
    var widget = false
    var widgetLevel = 0
    /// 위젯일 때도 Dock 아이콘 · 메뉴 막대에 도구함 표시
    var widgetShowsInDock = true
    var locked = false
    /// 드롭 위치로 카테고리를 찾기 위한 각 카테고리의 세로 범위
    var sectionYs: [(cat: Int, top: CGFloat, tilesTop: CGFloat, bottom: CGFloat)] = []

    var window: NSWindow!
    var statusItem: NSStatusItem!
    /// 🧰 오른쪽 클릭 메뉴 (앱 목록 · 설정 등)
    var statusMenu: NSMenu?
    var quickPopover: NSPopover?

    @objc func statusClicked() {
        let e = NSApp.currentEvent
        if e?.type == .rightMouseUp || e?.modifierFlags.contains(.control) == true {
            guard let m = statusMenu else { return }
            statusItem.menu = m
            statusItem.button?.performClick(nil)
            statusItem.menu = nil
            return
        }
        if quickPopover?.isShown == true { quickPopover?.close(); return }
        let p = NSPopover()
        p.behavior = .transient
        p.contentViewController = QuickBarVC(app: self)
        if let b = statusItem.button { p.show(relativeTo: b.bounds, of: b, preferredEdge: .minY) }
        quickPopover = p
    }
    func closeQuickBar() { quickPopover?.close() }
    /// 플레이어 창을 ♪ 로 닫아 둔 상태 (음악은 계속)
    var playerHidden: Bool {
        get { d.bool(forKey: "playerHidden") }
        set { d.set(newValue, forKey: "playerHidden") }
    }

    /// YouTube Music 모양 아이콘 (빨간 동그라미 · 흰 고리 · 재생 세모). 닫혀 있으면 흐리게
    static func ytMusicIcon(_ side: CGFloat, dim: Bool = false) -> NSImage {
        NSImage(size: NSSize(width: side, height: side), flipped: false) { r in
            let a: CGFloat = dim ? 0.5 : 1
            NSColor(red: 1, green: 0, blue: 0, alpha: a).setFill()
            NSBezierPath(ovalIn: r).fill()
            let ring = NSBezierPath(ovalIn: r.insetBy(dx: r.width * 0.22, dy: r.height * 0.22))
            ring.lineWidth = r.width * 0.06
            NSColor(white: 1, alpha: a).setStroke(); ring.stroke()
            let tri = NSBezierPath()
            let c = NSPoint(x: r.midX + r.width * 0.03, y: r.midY), h = r.height * 0.24
            tri.move(to: NSPoint(x: c.x - h * 0.45, y: c.y + h / 2))
            tri.line(to: NSPoint(x: c.x + h * 0.55, y: c.y))
            tri.line(to: NSPoint(x: c.x - h * 0.45, y: c.y - h / 2))
            tri.close()
            NSColor(white: 1, alpha: a).setFill(); tri.fill()
            return true
        }
    }

    /// 도구함 위쪽 아이콘 줄의 YouTube Music 버튼: 플레이어 창 열기 · 닫기 (창은 있던 자리 그대로, 닫아도 음악은 계속)
    lazy var musicButton: ActionButton = {
        let b = ActionButton(title: "", symbol: nil) { [unowned self] _ in togglePlayerWindow() }
        b.isBordered = false
        b.image = Self.ytMusicIcon(14)
        b.imagePosition = .imageOnly
        b.toolTip = "플레이어 창 열기 · 닫기 (닫아도 음악은 계속 나와요)"
        b.frame.size = NSSize(width: 24, height: 24)
        return b
    }()
    lazy var playerSiteButtons: [NSView] = makePlayerSiteButtons()
    private lazy var hubDot: NSView = {
        let v = PassView()
        v.wantsLayer = true
        v.layer?.backgroundColor = NSColor.systemRed.cgColor
        v.layer?.cornerRadius = 3.5
        return v
    }()
    /// ☰ : 창 위치 · 투명도 · 다른 프로그램을 한 판에
    lazy var hubButton: ActionButton = {
        let b = ActionButton(title: "", symbol: "line.3.horizontal") { [unowned self] b in showHub(from: b) }
        b.isBordered = false
        b.symbolConfiguration = .init(pointSize: 12, weight: .semibold)
        b.toolTip = "창 위치 · 투명도 · 다른 프로그램 (Netflix · YouTube · 쇼츠 · YouTube Music)"
        return b
    }()
    /// 맨 위 줄 오른쪽 끝 ⌄: 플레이어 창을 아래로 쏙 접기 (Dock 대신 막대의 ⌃ 로 다시 올림)
    lazy var foldButton: ActionButton = {
        let b = ActionButton(title: "", symbol: "chevron.down") { [unowned self] _ in slidePlayer(open: false) }
        b.isBordered = false
        b.symbolConfiguration = .init(pointSize: 12, weight: .semibold)
        b.contentTintColor = .secondaryLabelColor
        b.toolTip = "아래로 접기 (Dock 대신 막대의 ⌃ 로 다시 올림)"
        return b
    }()
    func showHub(from b: NSView) {
        let W: CGFloat = 236
        let v = FlippedView(frame: NSRect(x: 0, y: 0, width: W, height: 400))
        let pop = NSPopover()
        var y: CGFloat = 9
        func header(_ s: String) {
            let t = NSTextField(labelWithString: s)
            t.font = .systemFont(ofSize: 11, weight: .semibold); t.textColor = .secondaryLabelColor
            t.frame = NSRect(x: 12, y: y, width: W - 24, height: 15)
            v.addSubview(t)
            y += 19
        }
        func separator() {
            y += 6
            let sep = NSBox(frame: NSRect(x: 12, y: y, width: W - 24, height: 1)); sep.boxType = .separator
            v.addSubview(sep)
            y += 7
        }
        // ── 창 위치: 세 칸 (누르면 바로 바뀌고 판은 그대로)
        header("창 위치")
        let cur = playerLevelChoice >= 0 ? playerLevelChoice : (widget ? widgetLevel : 2)
        var lvBtns: [NSButton] = [], lvLabels: [NSTextField] = []
        func paintLevels(_ c: Int) {
            for (i, btn) in lvBtns.enumerated() {
                btn.layer?.backgroundColor = (i == c ? NSColor.launcherAccent.withAlphaComponent(0.25) : NSColor.labelColor.withAlphaComponent(0.07)).cgColor
                btn.contentTintColor = i == c ? .launcherAccent : .labelColor
                lvLabels[i].textColor = i == c ? .launcherAccent : .secondaryLabelColor
            }
        }
        let lw = (W - 24 - 12) / 3
        for (i, c) in Self.levelChoices.enumerated() {
            let btn = ActionButton(title: "", symbol: c.0) { [unowned self] _ in
                playerLevelChoice = i
                syncPinButton()
                if let p = playerPanel { p.level = playerLevel; p.orderFrontRegardless() }
                paintLevels(i)
            }
            btn.symbolConfiguration = .init(pointSize: 18, weight: .regular)
            btn.isBordered = false
            btn.wantsLayer = true
            btn.layer?.cornerRadius = 8
            btn.toolTip = c.1
            btn.frame = NSRect(x: 12 + CGFloat(i) * (lw + 6), y: y, width: lw, height: 32)
            v.addSubview(btn)
            let l = NSTextField(labelWithString: c.1)
            l.font = .systemFont(ofSize: 10); l.alignment = .center
            l.frame = NSRect(x: 12 + CGFloat(i) * (lw + 6), y: y + 35, width: lw, height: 14)
            v.addSubview(l)
            lvBtns.append(btn); lvLabels.append(l)
        }
        paintLevels(cur)
        y += 54
        // ── 배치 프리셋 (누르면 적용 · ⋯ 로 덮어쓰기 / 자동으로 쓸 앱 / 이름 / 지우기 · ＋ 로 지금 배치 저장)
        let pt = NSTextField(labelWithString: "배치 프리셋 · 앱이 앞에 오면 자동")
        pt.font = .systemFont(ofSize: 11, weight: .semibold); pt.textColor = .secondaryLabelColor
        pt.frame = NSRect(x: 12, y: y + 2, width: W - 50, height: 15)
        v.addSubview(pt)
        let save = ActionButton(title: "", symbol: "plus.circle") { [unowned self] _ in
            pop.close()
            PlaylistPane.askName(title: "배치 프리셋 이름", initial: "배치 \(playerPresets.count + 1)", button: "저장") { [unowned self] name in
                var all = playerPresets
                all.append(capturePreset(name: name))
                playerPresets = all
            }
        }
        save.isBordered = false
        save.contentTintColor = .launcherAccent
        save.toolTip = "지금 배치 저장 (자리 · 크기 · 창 위치 · 투명도 · 뒤쪽 클릭)"
        save.frame = NSRect(x: W - 34, y: y, width: 22, height: 20)
        v.addSubview(save)
        y += 22
        let rowH: CGFloat = 26
        let list = playerPresets
        if list.isEmpty {
            let e = NSTextField(labelWithString: "＋ 를 누르면 지금 배치를 저장해요")
            e.font = .systemFont(ofSize: 10); e.textColor = .tertiaryLabelColor
            e.frame = NSRect(x: 12, y: y, width: W - 24, height: 14)
            v.addSubview(e)
            y += 18
        }
        for pr in list {
            let row = HoverButton(title: "", symbol: nil) { [unowned self] _ in applyPreset(pr); pop.close() }
            row.onEnter = { [unowned self] in PresetPreview.later { self.previewPreset(pr) } }
            row.onExit = { PresetPreview.hide() }
            row.isBordered = false
            row.wantsLayer = true
            row.layer?.cornerRadius = 6
            row.layer?.backgroundColor = ((activePresetID ?? autoActive) == pr.id ? NSColor.launcherAccent.withAlphaComponent(0.2) : NSColor.labelColor.withAlphaComponent(0.06)).cgColor
            row.toolTip = "누르면 이 배치로" + (pr.apps.isEmpty ? "" : " · 자동: " + pr.apps.map { appName($0) }.joined(separator: ", "))
            row.frame = NSRect(x: 10, y: y, width: W - 68, height: rowH - 4)
            v.addSubview(row)
            let name = PassLabel(labelWithString: pr.name)
            name.font = .systemFont(ofSize: 12); name.lineBreakMode = .byTruncatingTail
            name.frame = NSRect(x: 18, y: y + 3, width: W - 86 - CGFloat(min(3, pr.apps.count)) * 16, height: 16)
            v.addSubview(name)
            for (k, id) in pr.apps.prefix(3).enumerated() {
                let iv = PassImage(image: appIcon(id))
                iv.frame = NSRect(x: W - 76 - CGFloat(k + 1) * 16, y: y + 3, width: 15, height: 15)
                v.addSubview(iv)
            }
            let more = ActionButton(title: "", symbol: "ellipsis.circle") { [unowned self] b in
                presetMenu(pr) { pop.close() }.popUp(positioning: nil, at: NSPoint(x: 0, y: b.bounds.height), in: b)
            }
            more.isBordered = false
            more.contentTintColor = .secondaryLabelColor
            more.toolTip = "현재 상태 저장 · 자동으로 쓸 앱 · 이름 · 지우기"
            more.frame = NSRect(x: W - 34, y: y + 1, width: 22, height: 20)
            v.addSubview(more)
            // ✥ 자리 정하기: 앱을 열지 않고 플레이어 · YouTube · Netflix 자리를 화면에 놓기
            let mv = ActionButton(title: "", symbol: "arrow.up.and.down.and.arrow.left.and.right") { [unowned self] _ in
                pop.close()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.startPlacing(pr.id) }
            }
            mv.isBordered = false
            mv.contentTintColor = .secondaryLabelColor
            mv.toolTip = "자리 정하기 — 앱을 열지 않고 화면에 놓기"
            mv.frame = NSRect(x: W - 56, y: y + 1, width: 22, height: 20)
            v.addSubview(mv)
            y += rowH
        }
        separator()
        // ── 투명도: 밀대 두 개 (평소 · 조작할 때) + 창을 뚫고 뒤쪽 클릭
        header("투명도")
        func slider(_ name: String, value: CGFloat, set: @escaping (CGFloat) -> Void) {
            let l = NSTextField(labelWithString: name)
            l.font = .systemFont(ofSize: 11); l.textColor = .labelColor
            l.frame = NSRect(x: 12, y: y + 2, width: 64, height: 15)
            v.addSubview(l)
            let pct = NSTextField(labelWithString: Self.alphaText(value))
            pct.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium); pct.alignment = .right
            pct.frame = NSRect(x: W - 48, y: y + 2, width: 36, height: 15)
            v.addSubview(pct)
            let sl = ActionSlider(value: Double(value), min: 0.2, max: 1) { x in
                set(CGFloat(x)); pct.stringValue = Self.alphaText(CGFloat(x))
            }
            sl.controlSize = .small
            sl.frame = NSRect(x: 76, y: y, width: W - 76 - 52, height: 20)
            v.addSubview(sl)
            y += 24
        }
        slider("평소", value: playerAlpha) { [unowned self] x in
            playerAlpha = x; applyClickThrough(); if !playerActive { playerPanel?.alphaValue = x; setPlayerOpaque(x) }
        }
        slider("조작할 때", value: playerAlphaActive) { [unowned self] x in
            playerAlphaActive = x; applyClickThrough(); if playerActive { playerPanel?.alphaValue = x; setPlayerOpaque(x) }
        }
        let ct = NSButton(checkboxWithTitle: "창을 뚫고 뒤쪽 클릭", target: nil, action: nil)
        ct.font = .systemFont(ofSize: 12)
        ct.state = playerClickThrough ? .on : .off
        ct.toolTip = "켜 두면 맨 위 🔒 를 눌러 풀어야 조작해요 (창 밖으로 나가면 다시 잠김)\n마우스를 올리면 '조작할 때', 떼면 '평소' 투명도"
        ct.frame = NSRect(x: 10, y: y, width: W - 20, height: 18)
        let ctAction = ActionTarget { [unowned self, weak ct] in playerClickThrough = ct?.state == .on }
        ct.target = ctAction; ct.action = #selector(ActionTarget.fire)
        objc_setAssociatedObject(ct, "act", ctAction, .OBJC_ASSOCIATION_RETAIN)
        v.addSubview(ct)
        y += 20
        separator()
        // 큰 아이콘 칸 한 줄: (아이콘 칸, 이름)
        func cellRow(_ cells: [(ActionButton, String)]) {
            for (i, c) in cells.enumerated() {
                let cell = c.0
                cell.imagePosition = .imageOnly
                cell.isBordered = false
                cell.wantsLayer = true
                cell.layer?.cornerRadius = 8
                cell.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.07).cgColor
                cell.frame = NSRect(x: 12 + CGFloat(i) * 54, y: y, width: 48, height: 36)
                v.addSubview(cell)
                let l = NSTextField(labelWithString: c.1)
                l.font = .systemFont(ofSize: 10); l.alignment = .center; l.textColor = .secondaryLabelColor
                l.lineBreakMode = .byTruncatingTail
                l.frame = NSRect(x: 12 + CGFloat(i) * 54 - 4, y: y + 39, width: 56, height: 14)
                v.addSubview(l)
            }
            y += 56
        }
        // ── 다른 프로그램 (Netflix · YouTube · 쇼츠 · YouTube Music 창 접기) — 누르면 판도 닫힘
        header("다른 프로그램")
        let names = ["Netflix", "YouTube", "쇼츠", "창 접기"]
        var sites: [(ActionButton, String)] = []
        for (i, sb) in makePlayerSiteButtons().enumerated() {
            guard let ab = sb as? ActionButton, i < names.count else { continue }
            let cell = ActionButton(title: "", symbol: nil) { _ in pop.close(); ab.performClick(nil) }
            cell.image = ab.image.map { img -> NSImage in let c = img.copy() as! NSImage; c.size = NSSize(width: 22, height: 22); return c }
            if ab.symbolConfiguration != nil { cell.image = ab.image; cell.symbolConfiguration = .init(pointSize: 18, weight: .semibold); cell.contentTintColor = ab.contentTintColor }
            cell.toolTip = ab.toolTip
            sites.append((cell, names[i]))
        }
        cellRow(sites)
        separator()
        // ── 가림막 · 비추기 (Windows 와 같음): ＋ 가림막 · ＋ 영역 비추기, 하나라도 있으면 잠금 · 숨기기
        header("가림막 · 비추기")
        var cov: [(ActionButton, String)] = []
        func covCell(_ sym: String, _ label: String, _ tip: String, _ act: @escaping () -> Void) {
            let c = ActionButton(title: "", symbol: sym) { _ in pop.close(); act() }
            c.symbolConfiguration = .init(pointSize: 16, weight: .semibold)
            c.contentTintColor = .labelColor
            c.toolTip = tip
            cov.append((c, label))
        }
        covCell("rectangle.fill", "＋ 가림막", "새 가림막 — 끌어서 옮기고 오른쪽 아래로 크기를 맞춘 뒤 🔒 잠그기") { Covers.add() }
        covCell("rectangle.dashed", "＋ 비추기", "영역 비추기 — 화면에서 영역(예: 채팅창)을 끌어 고르면 그 부분을 항상 위 작은 창에 실시간으로 띄워요 (보기 전용)") { Covers.pick() }
        if Covers.any {
            covCell(Covers.locked ? "lock.open" : "lock.fill", Covers.locked ? "잠금 풀기" : "잠그기",
                    Covers.locked ? "가림막 · 비추기 잠금 풀기 — 옮기고 크기 · 색 · 투명도를 바꿀 수 있어요" : "가림막 · 비추기 잠그기 — 클릭이 아래 창(게임)으로 통과해요") { Covers.set(locked: !Covers.locked) }
            covCell(Covers.hidden ? "eye" : "eye.slash", Covers.hidden ? "보이기" : "숨기기", "가림막 · 비추기 모두 숨기기 / 다시 보이기") { Covers.set(hidden: !Covers.hidden) }
        }
        cellRow(cov)
        separator()
        // ── 도구: 메일 · 창 정리 · Finder · 업데이트
        header("도구")
        let unread = MailWatch.shared.unreadCount
        let up = SelfUpdate.shared
        let tools: [(String, String, NSColor, String?, (NSView) -> Void)] = [
            ("envelope.fill", unread > 0 ? "메일 \(unread)" : "메일", unread > 0 ? .launcherAccent : .labelColor, nil, { [unowned self] _ in
                pop.close(); MailWatch.shared.configured ? MailWindow.shared.show() : openSettingsTab("메일") }),
            ("rectangle.stack", "창 정리", .labelColor, nil, { b in BulkWindows.menu().popUp(positioning: nil, at: NSPoint(x: 0, y: b.bounds.height), in: b) }),
            ("folder.fill", "Finder", .labelColor, nil, { [unowned self] _ in pop.close(); launch("com.apple.finder") }),
            up.available != nil
                ? ("arrow.down.circle.fill", up.status.isEmpty ? "\(up.available!.version) 받기" : up.status, .systemOrange,
                   "새 버전 \(up.available!.version)으로 업데이트 — 받아서 바꿔 끼운 뒤 다시 켜요", { _ in pop.close(); if up.status.isEmpty { up.install() } })
                : ("arrow.down.circle", "업데이트", .labelColor,
                   "새 버전이 있는지 확인 (지금 \(up.current))", { _ in pop.close(); up.check(manual: true) }),
        ]
        cellRow(tools.map { t in
            let cell = ActionButton(title: "", symbol: t.0) { b in t.4(b) }
            cell.symbolConfiguration = .init(pointSize: 16, weight: .semibold)
            cell.contentTintColor = t.2
            cell.toolTip = t.3
            return (cell, t.1)
        })
        y += 2
        v.frame.size.height = y
        let vc = NSViewController(); vc.view = v
        pop.contentViewController = vc
        pop.behavior = .transient
        pop.show(relativeTo: b.bounds, of: b, preferredEdge: .maxY)
    }
    /// 플레이어 창 높이 (앱 창과 따로): 0 다른 창 뒤(바탕화면) · 1 일반 창처럼 · 2 다른 창 위 · -1 도구함 설정 따라감
    var playerLevelChoice: Int {
        get { d.object(forKey: "playerLevelChoice") as? Int ?? -1 }
        set { d.set(newValue, forKey: "playerLevelChoice") }
    }
    var playerLevel: NSWindow.Level {
        let c = playerLevelChoice
        if c >= 0, c < widgetLevels.count { return widgetLevels[c].1 }
        return widget ? widgetLevels[widgetLevel].1 : .floating
    }
    /// 고르는 칸: (아이콘, 이름) — macOS 창 메뉴처럼 그림으로
    static let levelChoices: [(String, String)] = [
        ("square.2.layers.3d.bottom.filled", "다른 창 뒤"),
        ("square.2.layers.3d", "일반 창처럼"),
        ("square.2.layers.3d.top.filled", "다른 창 위"),
    ]
    lazy var pinButton: ActionButton = {
        let b = ActionButton(title: "", symbol: "square.2.layers.3d") { [unowned self] b in showLevelPicker(from: b) }
        b.isBordered = false
        b.symbolConfiguration = .init(pointSize: 11, weight: .semibold)
        return b
    }()
    /// 플레이어 창 투명도 (0.2 ~ 1)
    var playerAlpha: CGFloat {
        get { let v = d.double(forKey: "playerAlpha"); return v >= 0.2 && v <= 1 ? CGFloat(v) : 0.99 }
        set { d.set(Double(newValue), forKey: "playerAlpha") }
    }
    lazy var alphaButton: ActionButton = {
        let b = ActionButton(title: "", symbol: "circle.lefthalf.filled") { [unowned self] b in showAlphaPicker(from: b) }
        b.isBordered = false
        b.symbolConfiguration = .init(pointSize: 11, weight: .semibold)
        b.contentTintColor = .secondaryLabelColor
        return b
    }()
    /// 조작할 때 투명도 (마우스를 올렸을 때 · 뒤쪽 클릭이면 🔒 를 풀었을 때) — 평소는 playerAlpha
    var playerAlphaActive: CGFloat {
        get { let v = d.double(forKey: "playerAlphaActive"); return v >= 0.2 && v <= 1 ? CGFloat(v) : 0.99 }
        set { d.set(Double(newValue), forKey: "playerAlphaActive") }
    }
    /// 지금 조작 중인지 (마우스가 창 위 · 뒤쪽 클릭이면 🔒 를 풀었을 때)
    private var playerActive: Bool {
        guard let p = playerPanel, p.isVisible else { return false }
        let inside = NSMouseInRect(NSEvent.mouseLocation, p.frame, false)
        return inside && (!playerClickThrough || playerUnlocked)
    }
    /// 창을 뚫고 뒤쪽 클릭 (맨 위 🔒 를 눌러 풀어야 조작 — 키를 쓰면 게임(Wine)이 Alt 등으로 받아서 키 없이)
    var playerClickThrough: Bool {
        get { d.bool(forKey: "playerClickThrough") }
        set { d.set(newValue, forKey: "playerClickThrough"); applyClickThrough() }
    }
    private var clickTimer: Timer?
    /// 투명도 글자: 100% 는 '불투명'
    static func alphaText(_ a: CGFloat) -> String { a >= 0.995 ? "불투명" : "\(Int((a * 100).rounded()))%" }
    /// 투명도 100% = 바탕까지 불투명 (유리처럼 비치는 배경을 단색으로 덮음) · 99% 아래는 예전 모양 (Windows 0.4.3 과 같게)
    func setPlayerOpaque(_ a: CGFloat) {
        guard let fx = playerPanel?.contentView else { return }
        let on = a >= 0.995
        let id = NSUserInterfaceItemIdentifier("opaqueBG")
        var bg = fx.subviews.first { $0.identifier == id }
        if bg == nil && on {
            let v = NSView(frame: fx.bounds)
            v.identifier = id
            v.autoresizingMask = [.width, .height]
            v.wantsLayer = true
            v.layer?.cornerRadius = Theme.playerRadius
            fx.addSubview(v, positioned: .below, relativeTo: fx.subviews.first)
            bg = v
        }
        guard let bg else { return }
        var c = NSColor.windowBackgroundColor.cgColor
        (playerPanel?.effectiveAppearance ?? NSApp.effectiveAppearance).performAsCurrentDrawingAppearance { c = NSColor.windowBackgroundColor.cgColor }
        bg.layer?.backgroundColor = c
        bg.frame = fx.bounds
        bg.isHidden = !on
    }
    /// 뒤쪽 클릭 중 🔒 를 눌러 잠깐 풀었는지 (마우스가 창 밖으로 나가면 다시 잠금) — 키를 안 써서 게임에 아무 신호도 안 감
    var playerUnlocked = false
    /// 🔒 손잡이: 마우스를 통과시키는 플레이어 창 위에 얹는 작은 창 (이것만 눌림) — 맨 위 줄 가운데 막대 자리
    private lazy var unlockPanel: NSPanel = {
        let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 44, height: 20), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.collectionBehavior = [.canJoinAllSpaces, .ignoresCycle]
        let b = ActionButton(title: "", symbol: "lock.fill") { [unowned self] _ in
            playerUnlocked = true
            playerPanel?.ignoresMouseEvents = false
            syncUnlockHandle()
        }
        b.isBordered = false
        b.symbolConfiguration = .init(pointSize: 11, weight: .semibold)
        b.contentTintColor = .launcherAccent
        b.toolTip = "눌러서 잠깐 풀기 — 플레이어를 조작할 수 있어요 (마우스가 창 밖으로 나가면 다시 잠겨요)"
        b.wantsLayer = true
        b.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.35).cgColor
        b.layer?.cornerRadius = 9
        b.frame = NSRect(x: 0, y: 0, width: 44, height: 20)
        p.contentView = b
        return p
    }()
    /// 🔒 손잡이 보이기 · 자리 (잠겨 있을 때만, 맨 위 줄 가운데)
    func syncUnlockHandle() {
        guard let pp = playerPanel else { return }
        let show = playerClickThrough && !playerUnlocked && pp.isVisible
        if show {
            let f = pp.frame
            unlockPanel.setFrame(NSRect(x: f.midX - 22, y: f.maxY - 23, width: 44, height: 20), display: false)
            if unlockPanel.parent !== pp { unlockPanel.parent?.removeChildWindow(unlockPanel); pp.addChildWindow(unlockPanel, ordered: .above) }
            unlockPanel.level = pp.level
            if !unlockPanel.isVisible { unlockPanel.orderFront(nil) }
        } else if unlockPanel.isVisible {
            pp.removeChildWindow(unlockPanel)
            unlockPanel.orderOut(nil)
        }
    }
    /// 켜져 있으면 0.1초마다 풀림 · 마우스 위치를 보고 마우스를 받을지 정함
    /// 뒤쪽 클릭 · 평소/조작할 때 투명도가 필요할 때만 0.1초마다 확인
    func applyClickThrough() {
        clickTimer?.invalidate(); clickTimer = nil
        if !playerClickThrough { playerPanel?.ignoresMouseEvents = false; playerUnlocked = false; syncUnlockHandle() }
        guard playerClickThrough || abs(playerAlpha - playerAlphaActive) > 0.01 else { playerPanel?.alphaValue = playerAlpha; setPlayerOpaque(playerAlpha); return }
        var shown: CGFloat = -1
        let update = { [weak self] in
            guard let self, let p = self.playerPanel else { return }
            if self.playerClickThrough {
                // 잠겨 있으면 마우스를 통과, 🔒 로 풀었으면 조작 — 마우스가 창 밖으로 나가면 다시 잠금
            let inside = NSMouseInRect(NSEvent.mouseLocation, p.frame.insetBy(dx: -6, dy: -6), false)
            if self.playerUnlocked && !inside { self.playerUnlocked = false }
            let pass = !self.playerUnlocked
            self.syncUnlockHandle()
                if p.ignoresMouseEvents != pass { p.ignoresMouseEvents = pass }
            }
            // 조작할 때 ↔ 평소 투명도 (부드럽게)
            let want = self.playerActive ? self.playerAlphaActive : self.playerAlpha
            if abs(want - shown) > 0.005 {
                shown = want
                self.setPlayerOpaque(want)
                NSAnimationContext.runAnimationGroup { c in c.duration = 0.18; p.animator().alphaValue = want }
            }
        }
        update()
        let t = Timer(timeInterval: 0.1, repeats: true) { _ in MainActor.assumeIsolated { update() } }
        RunLoop.main.add(t, forMode: .common)
        clickTimer = t
    }
    /// 작은 판: 투명도 밀대 두 개 (평소 · 조작할 때) + 창을 뚫고 뒤쪽 클릭
    func showAlphaPicker(from b: NSView) {
        let W: CGFloat = 250, H: CGFloat = 150
        let v = NSView(frame: NSRect(x: 0, y: 0, width: W, height: H))
        let t = NSTextField(labelWithString: "플레이어 창 투명도")
        t.font = .systemFont(ofSize: 11, weight: .semibold); t.textColor = .secondaryLabelColor
        t.frame = NSRect(x: 12, y: H - 22, width: W - 24, height: 15)
        v.addSubview(t)
        // 줄 하나: 이름 · 밀대 · %
        func row(_ name: String, y: CGFloat, value: CGFloat, set: @escaping (CGFloat) -> Void) {
            let l = NSTextField(labelWithString: name)
            l.font = .systemFont(ofSize: 11); l.textColor = .labelColor
            l.frame = NSRect(x: 12, y: y + 2, width: 70, height: 15)
            v.addSubview(l)
            let pct = NSTextField(labelWithString: Self.alphaText(value))
            pct.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium); pct.alignment = .right
            pct.frame = NSRect(x: W - 48, y: y + 2, width: 36, height: 15)
            v.addSubview(pct)
            let sl = ActionSlider(value: Double(value), min: 0.2, max: 1) { x in
                set(CGFloat(x)); pct.stringValue = Self.alphaText(CGFloat(x))
            }
            sl.controlSize = .small
            sl.frame = NSRect(x: 82, y: y, width: W - 82 - 52, height: 20)
            v.addSubview(sl)
        }
        row("평소", y: H - 50, value: playerAlpha) { [unowned self] x in
            playerAlpha = x; applyClickThrough(); if !playerActive { playerPanel?.alphaValue = x; setPlayerOpaque(x) }
        }
        row("조작할 때", y: H - 76, value: playerAlphaActive) { [unowned self] x in
            playerAlphaActive = x; applyClickThrough(); if playerActive { playerPanel?.alphaValue = x; setPlayerOpaque(x) }
        }
        let note = NSTextField(labelWithString: "마우스를 올리면 '조작할 때', 떼면 '평소'로 바뀌어요")
        note.font = .systemFont(ofSize: 10); note.textColor = .tertiaryLabelColor
        note.frame = NSRect(x: 12, y: H - 96, width: W - 24, height: 14)
        v.addSubview(note)
        // 창을 뚫고 뒤쪽 클릭 (투명하게 겹쳐 두고 뒤 창으로 일할 때)
        let ct = NSButton(checkboxWithTitle: "창을 뚫고 뒤쪽 클릭", target: nil, action: nil)
        ct.font = .systemFont(ofSize: 12)
        ct.state = playerClickThrough ? .on : .off
        ct.frame = NSRect(x: 10, y: 28, width: W - 20, height: 18)
        let ctAction = ActionTarget { [unowned self, weak ct] in playerClickThrough = ct?.state == .on }
        ct.target = ctAction; ct.action = #selector(ActionTarget.fire)
        objc_setAssociatedObject(ct, "act", ctAction, .OBJC_ASSOCIATION_RETAIN)
        v.addSubview(ct)
        let hint = NSTextField(labelWithString: "켜 두면 맨 위 🔒 를 눌러 풀어야 조작해요 (창 밖으로 나가면 다시 잠김)")
        hint.font = .systemFont(ofSize: 10); hint.textColor = .tertiaryLabelColor
        hint.frame = NSRect(x: 28, y: 10, width: W - 36, height: 14)
        v.addSubview(hint)
        let vc = NSViewController(); vc.view = v
        let pop = NSPopover()
        pop.contentViewController = vc
        pop.behavior = .transient
        pop.show(relativeTo: b.bounds, of: b, preferredEdge: .maxY)
    }
    func syncPinButton() {
        let c = playerLevelChoice >= 0 ? playerLevelChoice : (widget ? widgetLevel : 2)
        pinButton.image = NSImage(systemSymbolName: Self.levelChoices[c].0, accessibilityDescription: Self.levelChoices[c].1)
        pinButton.contentTintColor = c == 2 ? .launcherAccent : .secondaryLabelColor
        pinButton.toolTip = "플레이어 창 위치: \(Self.levelChoices[c].1) — 누르면 고르기"
    }
    /// 작은 판: [다른 창 뒤] [일반 창처럼] [다른 창 위]
    /// 작은 판: 창 위치 세 칸 + 배치 프리셋 (누르면 적용 · ⋯ 로 덮어쓰기 / 자동으로 쓸 앱 / 이름 / 지우기)
    func showLevelPicker(from b: NSView) {
        let cur = playerLevelChoice >= 0 ? playerLevelChoice : (widget ? widgetLevel : 2)
        let vc = NSViewController()
        let list = playerPresets
        let rowH: CGFloat = 28
        let W: CGFloat = 228, H: CGFloat = 92 + 26 + CGFloat(list.count) * rowH + 34
        let v = FlippedView(frame: NSRect(x: 0, y: 0, width: W, height: H))
        let t = NSTextField(labelWithString: "플레이어 창 위치")
        t.font = .systemFont(ofSize: 11, weight: .semibold); t.textColor = .secondaryLabelColor
        t.frame = NSRect(x: 12, y: 9, width: W - 24, height: 15)
        v.addSubview(t)
        let pop = NSPopover()
        for (i, c) in Self.levelChoices.enumerated() {
            let btn = ActionButton(title: "", symbol: c.0) { [unowned self] _ in
                playerLevelChoice = i
                syncPinButton()
                if let p = playerPanel { p.level = playerLevel; p.orderFrontRegardless() }
                pop.close()
            }
            btn.symbolConfiguration = .init(pointSize: 20, weight: .regular)
            btn.isBordered = false
            btn.wantsLayer = true
            btn.layer?.cornerRadius = 8
            btn.layer?.backgroundColor = (i == cur ? NSColor.launcherAccent.withAlphaComponent(0.25) : NSColor.labelColor.withAlphaComponent(0.07)).cgColor
            btn.contentTintColor = i == cur ? .launcherAccent : .labelColor
            btn.toolTip = c.1
            btn.frame = NSRect(x: 12 + CGFloat(i) * 70, y: 30, width: 64, height: 36)
            v.addSubview(btn)
            let l = NSTextField(labelWithString: c.1)
            l.font = .systemFont(ofSize: 10); l.alignment = .center; l.textColor = i == cur ? .launcherAccent : .secondaryLabelColor
            l.frame = NSRect(x: 12 + CGFloat(i) * 70, y: 70, width: 64, height: 14)
            v.addSubview(l)
        }
        // 배치 프리셋
        let sep = NSBox(frame: NSRect(x: 12, y: 92, width: W - 24, height: 1)); sep.boxType = .separator
        v.addSubview(sep)
        let pt = NSTextField(labelWithString: "배치 프리셋 · 앱이 앞에 오면 자동")
        pt.font = .systemFont(ofSize: 11, weight: .semibold); pt.textColor = .secondaryLabelColor
        pt.frame = NSRect(x: 12, y: 99, width: W - 24, height: 15)
        v.addSubview(pt)
        var y: CGFloat = 118
        for pr in list {
            let row = HoverButton(title: "", symbol: nil) { [unowned self] _ in applyPreset(pr); pop.close() }
            row.onEnter = { [unowned self] in PresetPreview.later { self.previewPreset(pr) } }
            row.onExit = { PresetPreview.hide() }
            row.isBordered = false
            row.wantsLayer = true
            row.layer?.cornerRadius = 6
            row.layer?.backgroundColor = ((activePresetID ?? autoActive) == pr.id ? NSColor.launcherAccent.withAlphaComponent(0.2) : NSColor.labelColor.withAlphaComponent(0.06)).cgColor
            row.toolTip = "누르면 이 배치로" + (pr.apps.isEmpty ? "" : " · 자동: " + pr.apps.map { appName($0) }.joined(separator: ", "))
            row.frame = NSRect(x: 10, y: y, width: W - 68, height: rowH - 4)
            v.addSubview(row)
            let name = PassLabel(labelWithString: pr.name)
            name.font = .systemFont(ofSize: 12); name.lineBreakMode = .byTruncatingTail
            name.frame = NSRect(x: 18, y: y + 4, width: W - 86 - CGFloat(min(3, pr.apps.count)) * 16, height: 16)
            v.addSubview(name)
            // 자동으로 쓰는 앱 아이콘 (최대 3)
            for (k, id) in pr.apps.prefix(3).enumerated() {
                let iv = PassImage(image: appIcon(id))
                iv.frame = NSRect(x: W - 76 - CGFloat(k + 1) * 16, y: y + 4, width: 15, height: 15)
                v.addSubview(iv)
            }
            let more = ActionButton(title: "", symbol: "ellipsis.circle") { [unowned self] b in
                presetMenu(pr) { pop.close() }.popUp(positioning: nil, at: NSPoint(x: 0, y: b.bounds.height), in: b)
            }
            more.isBordered = false
            more.contentTintColor = .secondaryLabelColor
            more.toolTip = "현재 상태 저장 · 자동으로 쓸 앱 · 이름 · 지우기"
            more.frame = NSRect(x: W - 34, y: y + 2, width: 22, height: 20)
            v.addSubview(more)
            let mv = ActionButton(title: "", symbol: "arrow.up.and.down.and.arrow.left.and.right") { [unowned self] _ in
                pop.close()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.startPlacing(pr.id) }
            }
            mv.isBordered = false
            mv.contentTintColor = .secondaryLabelColor
            mv.toolTip = "자리 정하기 — 앱을 열지 않고 화면에 놓기"
            mv.frame = NSRect(x: W - 56, y: y + 2, width: 22, height: 20)
            v.addSubview(mv)
            y += rowH
        }
        let save = ActionButton(title: "＋ 지금 배치 저장", symbol: nil) { [unowned self] _ in
            pop.close()
            PlaylistPane.askName(title: "배치 프리셋 이름", initial: "배치 \(playerPresets.count + 1)", button: "저장") { [unowned self] name in
                var all = playerPresets
                all.append(capturePreset(name: name))
                playerPresets = all
            }
        }
        save.bezelStyle = .rounded; save.controlSize = .small; save.font = .systemFont(ofSize: 11)
        save.frame = NSRect(x: 10, y: y + 4, width: W - 20, height: 24)
        v.addSubview(save)
        vc.view = v
        pop.contentViewController = vc
        pop.behavior = .transient
        pop.show(relativeTo: b.bounds, of: b, preferredEdge: .maxY)
    }

    // MARK: 배치 프리셋 (플레이어 창 자리 · 크기 · 크게/작게 · 위치 · 투명도 · 뒤쪽 클릭) — 앱이 앞에 오면 자동

    struct PlayerPreset: Codable, Equatable {
        var id = UUID().uuidString
        var name: String
        var apps: [String] = []          // 이 앱(번들 ID)이 앞에 오면 자동
        var x: CGFloat, top: CGFloat     // 창 왼쪽 · 위 끝 (높이가 바뀌어도 위 끝 기준)
        var width: CGFloat
        var big: Bool
        var bigH: CGFloat
        var level: Int
        var alpha: CGFloat, alphaActive: CGFloat
        var clickThrough: Bool
        /// 모양별 자리: 이 프리셋이 켜진 동안 작게 ↔ 크게 보기를 바꾸면 그 모양 자리로 (없으면 그 자리 그대로)
        var smallSlot: Slot? = nil
        var bigSlot: Slot? = nil
        struct Slot: Codable, Equatable { var x: CGFloat, top: CGFloat, width: CGFloat, bigH: CGFloat; var h: CGFloat? = nil }   // h = 저장할 때 창 높이 (미리보기용)
        mutating func setSlot(_ s: Slot, big: Bool) { if big { bigSlot = s } else { smallSlot = s } }
        /// YouTube · Netflix 창 자리 (큰 창 · 작은 창). 저장할 때 꺼져 있던 창은 nil → 적용할 때 그 창은 그대로
        var yt: Video? = nil
        var nf: Video? = nil
        struct Video: Codable, Equatable {
            var main: CGRect? = nil
            var mini: CGRect? = nil
            var inMini = false
        }
        /// 예전 프리셋(모양별 자리 없음)은 저장한 모양 하나만 그 자리
        func slot(big: Bool) -> Slot? {
            (big ? bigSlot : smallSlot) ?? (self.big == big ? Slot(x: x, top: top, width: width, bigH: bigH) : nil)
        }
    }
    var playerPresets: [PlayerPreset] {
        get { (d.data(forKey: "playerPresets")).flatMap { try? JSONDecoder().decode([PlayerPreset].self, from: $0) } ?? [] }
        set { d.set(try? JSONEncoder().encode(newValue), forKey: "playerPresets") }
    }
    func capturePreset(name: String) -> PlayerPreset {
        let f = playerPanel?.frame ?? .zero
        var p = PlayerPreset(name: name, x: f.minX, top: f.maxY, width: detachedWidth ?? f.width, big: BigPlayerView.enabled,
                             bigH: BigPlayerView.userHeight, level: playerLevelChoice, alpha: playerAlpha, alphaActive: playerAlphaActive,
                             clickThrough: playerClickThrough)
        p.setSlot(.init(x: p.x, top: p.top, width: p.width, bigH: p.bigH, h: f.height), big: p.big)
        p.yt = VideoWindow.shared.presetFrames.map { .init(main: $0.main, mini: $0.mini, inMini: $0.inMini) }
        p.nf = VideoWindow.netflix.presetFrames.map { .init(main: $0.main, mini: $0.mini, inMini: $0.inMini) }
        return p
    }
    /// 지금 켜져 있는 프리셋 (자동이든 눌러서든) — 모양을 바꿀 때 그 모양 자리를 찾으려고
    var activePresetID: String? {   // 껐다 켜도 기억
        get { d.string(forKey: "activePresetID") }
        set { d.set(newValue, forKey: "activePresetID") }
    }
    var activePreset: PlayerPreset? { activePresetID.flatMap { id in playerPresets.first { $0.id == id } } }
    /// 작게 ↔ 크게 보기 바꾸기: 켜진 프리셋에 그 모양 자리가 있으면 그 자리 · 폭 · 높이로
    func setPlayerBig(_ on: Bool) {
        BigPlayerView.enabled = on; playerBar.big = on
        guard let s = activePreset?.slot(big: on) else { refresh(); return }
        detachedWidth = s.width; d.set(Double(s.width), forKey: "detachedWidth")
        if on { BigPlayerView.userHeight = s.bigH }
        refresh()
        if let w = playerPanel { w.setFrameOrigin(NSPoint(x: s.x, y: s.top - w.frame.height)); EdgeDock.dock(for: w)?.settle() }
    }
    /// 프리셋 줄에 마우스를 올리면: 누르면 갈 자리(진하게) · 다른 모양으로 바꾸면 갈 자리(점선)
    func previewPreset(_ pr: PlayerPreset) {
        let cur = playerPanel?.frame
        var boxes: [(frame: NSRect, title: String, now: Bool, color: NSColor)] = []
        for big in [false, true] {
            guard let s = pr.slot(big: big) else { continue }
            let guess = big ? s.bigH + 120 : ((!BigPlayerView.enabled ? cur?.height : nil) ?? 110)
            let h = s.h ?? guess
            let label = big ? "크게 보기" : "작게 보기"
            boxes.append((NSRect(x: s.x, y: s.top - h, width: s.width, height: h),
                          big == pr.big ? "누르면 여기 · \(label)" : "\(label)로 바꾸면 여기", big == pr.big, PlaceColor.player))
        }
        for (v, name, c) in [(pr.yt, "YouTube", PlaceColor.youtube), (pr.nf, "Netflix", PlaceColor.netflix)] {
            guard let v else { continue }
            if let m = v.main { boxes.append((m, "\(name) 큰 창", !v.inMini, c)) }
            if let m = v.mini { boxes.append((m, "\(name) 작은 창", v.inMini, c)) }
        }
        PresetPreview.show(boxes)
    }
    func applyPreset(_ p: PlayerPreset) {
        PresetPreview.hide()
        activePresetID = playerPresets.contains { $0.id == p.id } ? p.id : nil
        if BigPlayerView.enabled != p.big { BigPlayerView.enabled = p.big; playerBar.big = p.big }
        detachedWidth = p.width; d.set(Double(p.width), forKey: "detachedWidth")
        if p.big { BigPlayerView.userHeight = p.bigH }
        playerLevelChoice = p.level
        playerAlpha = p.alpha; playerAlphaActive = p.alphaActive
        playerClickThrough = p.clickThrough
        refresh()
        if let w = playerPanel {
            w.setFrameOrigin(NSPoint(x: p.x, y: p.top - w.frame.height))
            EdgeDock.dock(for: w)?.settle()
            w.level = playerLevel
            w.alphaValue = playerAlpha
        }
        syncPinButton()
        applyClickThrough()
        if let v = p.yt { VideoWindow.shared.place(main: v.main, mini: v.mini) }
        if let v = p.nf { VideoWindow.netflix.place(main: v.main, mini: v.mini) }
    }
    /// 자동으로 바꿔 둔 프리셋 · 그 전의 배치 (연결 안 된 앱으로 돌아가면 되돌림)
    var autoActive: String?
    private var autoBase: PlayerPreset?
    private var presetWatch: NSObjectProtocol?
    func startPresetWatch() {
        guard presetWatch == nil else { return }
        VideoWindow.presetFrame = { [weak self] v, mini in
            let p = self?.activePreset
            let vv = v === VideoWindow.shared ? p?.yt : v === VideoWindow.netflix ? p?.nf : nil   // 쇼츠 창은 프리셋에 자리 없음
            return mini ? vv?.mini : vv?.main
        }
        presetWatch = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] n in
            let id = (n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier ?? ""
            MainActor.assumeIsolated { self?.appActivated(id) }
        }
    }
    private func appActivated(_ id: String) {
        guard !id.isEmpty, id != Bundle.main.bundleIdentifier, playerPanel?.isVisible == true else { return }
        if let pr = playerPresets.first(where: { $0.apps.contains(id) }) {
            guard autoActive != pr.id else { return }
            if autoBase == nil { autoBase = capturePreset(name: "원래") }
            autoActive = pr.id
            applyPreset(pr)
        } else if let base = autoBase {
            autoBase = nil; autoActive = nil
            applyPreset(base)
        }
    }
    /// ⋯ 메뉴: 지금 배치로 덮어쓰기 · 자동으로 쓸 앱 · 이름 바꾸기 · 지우기
    func presetMenu(_ pr: PlayerPreset, close: @escaping () -> Void) -> NSMenu {
        let m = NSMenu()
        func update(_ f: (inout PlayerPreset) -> Void) {
            var all = playerPresets
            guard let i = all.firstIndex(where: { $0.id == pr.id }) else { return }
            f(&all[i]); playerPresets = all
        }
        let nowBig = BigPlayerView.enabled
        m.addItem(MenuAction("현재 상태 저장 (\(nowBig ? "크게" : "작게") 보기 자리)") { [unowned self] in
            let now = capturePreset(name: pr.name)
            update { p in
                // 다른 모양 자리는 그대로 두고, 예전 프리셋이면 그 모양 자리를 먼저 옮겨 둠
                if p.big != now.big, p.slot(big: p.big) != nil, (p.big ? p.bigSlot : p.smallSlot) == nil { p.setSlot(p.slot(big: p.big)!, big: p.big) }
                p.x = now.x; p.top = now.top; p.width = now.width; p.big = now.big; p.bigH = now.bigH
                p.level = now.level; p.alpha = now.alpha; p.alphaActive = now.alphaActive; p.clickThrough = now.clickThrough
                if let ns = now.slot(big: now.big) { p.setSlot(ns, big: now.big) }
                // 켜져 있는 YouTube · Netflix 창만 새 자리로 (꺼진 창은 예전 자리 그대로)
                if let v = now.yt { p.yt = v }
                if let v = now.nf { p.nf = v }
            }
            close()
        })
        m.addItem(MenuAction("자리 직접 놓기… (앱을 안 열어도 돼요)") { [unowned self] in
            close()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.startPlacing(pr.id) }   // ☰ 판이 닫힌 뒤
        })
        // 모양별 자리: 저장했는지 보여 주고 지울 수 있게
        for big in [false, true] {
            let label = big ? "크게" : "작게"
            if pr.slot(big: big) != nil, pr.slot(big: !big) == nil {
                let i = NSMenuItem(title: "    ✓ \(label) 보기 자리 저장됨", action: nil, keyEquivalent: ""); i.isEnabled = false
                m.addItem(i)
            } else if pr.slot(big: big) != nil {
                m.addItem(MenuAction("    ✓ \(label) 보기 자리 저장됨 · 지우기") { [unowned self] in
                    update { p in
                        if big { p.bigSlot = nil } else { p.smallSlot = nil }
                        // 예전 방식 자리(저장한 모양)도 남지 않게: 다른 모양 자리가 있으면 그 모양을 기본으로
                        if p.big == big, let o = p.slot(big: !big), (big ? p.smallSlot : p.bigSlot) != nil {
                            p.big = !big; p.x = o.x; p.top = o.top; p.width = o.width; p.bigH = o.bigH
                        }
                    }
                    close()
                })
            } else {
                let i = NSMenuItem(title: "    \(label) 보기 자리 없음 — \(label) 보기로 바꾼 뒤 현재 상태 저장", action: nil, keyEquivalent: "")
                i.isEnabled = false
                m.addItem(i)
            }
        }
        m.addItem(.separator())
        // 자동으로 쓸 앱: 켜져 있는 앱 + 이미 고른 앱
        let apps = NSMenuItem(title: "이 앱이 앞에 오면 자동", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        var ids = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }.compactMap(\.bundleIdentifier)
            .filter { $0 != Bundle.main.bundleIdentifier }
        for a in pr.apps where !ids.contains(a) { ids.append(a) }
        for id in ids.sorted(by: { appName($0).localizedCompare(appName($1)) == .orderedAscending }) {
            let i = MenuAction(appName(id)) { [unowned self] in
                update { p in if let k = p.apps.firstIndex(of: id) { p.apps.remove(at: k) } else { p.apps.append(id) } }
                // 같은 앱은 프리셋 하나에만 (다른 프리셋에선 뺌)
                var all = playerPresets
                for k in all.indices where all[k].id != pr.id { all[k].apps.removeAll { $0 == id } }
                playerPresets = all
                close()
            }
            i.state = pr.apps.contains(id) ? .on : .off
            let ic = appIcon(id); ic.size = NSSize(width: 16, height: 16); i.image = ic
            sub.addItem(i)
        }
        apps.submenu = sub
        m.addItem(apps)
        m.addItem(MenuAction("이름 바꾸기…") { [unowned self] in
            close()
            PlaylistPane.askName(title: "프리셋 이름 바꾸기", initial: pr.name, button: "바꾸기") { [unowned self] n in update { $0.name = n }; _ = self }
        })
        m.addItem(.separator())
        m.addItem(MenuAction("지우기") { [unowned self] in
            playerPresets = playerPresets.filter { $0.id != pr.id }
            if autoActive == pr.id { autoActive = nil }
            if activePresetID == pr.id { activePresetID = nil }
            close()
        })
        return m
    }
    // MARK: 자리 정하기 도구판 (앱을 열지 않고 프리셋 자리 놓기)
    struct PlaceTarget { let title: String; let size: NSSize; let min: NSSize; let saved: Bool; var color = PlaceColor.player; let save: (inout PlayerPreset, NSRect) -> Void }
    func placeTargets(_ pr: PlayerPreset) -> [[PlaceTarget]] {
        let smallNow = pr.slot(big: false), bigNow = pr.slot(big: true)
        let bigOff = bigNow.flatMap { b in b.h.map { $0 - b.bigH } } ?? 120     // 크게 보기 창 높이 − 아래 칸 높이
        var groups: [[PlaceTarget]] = [[
            PlaceTarget(title: "음악 플레이어 · 작게 보기", size: NSSize(width: smallNow?.width ?? detachedWidth ?? 360, height: smallNow?.h ?? 110),
                        min: NSSize(width: 200, height: 60), saved: smallNow != nil) { p, f in
                p.setSlot(.init(x: f.minX, top: f.maxY, width: f.width, bigH: p.bigH, h: f.height), big: false)
                if !p.big { p.x = f.minX; p.top = f.maxY; p.width = f.width }
            },
            PlaceTarget(title: "음악 플레이어 · 크게 보기", size: NSSize(width: bigNow?.width ?? 900, height: bigNow?.h ?? BigPlayerView.userHeight + bigOff),
                        min: NSSize(width: BigPlayerView.minWidth, height: BigPlayerView.height + bigOff), saved: bigNow != nil) { p, f in
                let bh = max(BigPlayerView.height, f.height - bigOff)
                p.setSlot(.init(x: f.minX, top: f.maxY, width: f.width, bigH: bh, h: f.height), big: true)
                if p.big { p.x = f.minX; p.top = f.maxY; p.width = f.width; p.bigH = bh }
            },
        ]]
        for (isYT, name) in [(true, "YouTube"), (false, "Netflix")] {
            let cur = isYT ? pr.yt : pr.nf
            groups.append([
                PlaceTarget(title: "\(name) 큰 창", size: cur?.main?.size ?? NSSize(width: 1100, height: 720), min: NSSize(width: 480, height: 300),
                            saved: cur?.main != nil, color: isYT ? PlaceColor.youtube : PlaceColor.netflix) { p, f in
                    var v = (isYT ? p.yt : p.nf) ?? .init(); v.main = f
                    if isYT { p.yt = v } else { p.nf = v }
                },
                PlaceTarget(title: "\(name) 작은 창 (PIP)", size: cur?.mini?.size ?? NSSize(width: 480, height: 270), min: NSSize(width: 200, height: 112),
                            saved: cur?.mini != nil, color: isYT ? PlaceColor.youtube : PlaceColor.netflix) { p, f in
                    var v = (isYT ? p.yt : p.nf) ?? .init(); v.mini = f
                    if isYT { p.yt = v } else { p.nf = v }
                },
            ])
        }
        return groups
    }
    func updatePreset(_ id: String, _ f: (inout PlayerPreset) -> Void) {
        var all = playerPresets
        guard let i = all.firstIndex(where: { $0.id == id }) else { return }
        f(&all[i]); playerPresets = all
    }
    private static var placePalette: NSPanel?
    private static var placeKeyMon: Any?
    /// 도구판을 띄움: 항목을 누르면 상자가 마우스를 따라다니고, 화면을 누르면 그 자리로. 도구판은 남아서 바로 다음 항목
    func startPlacing(_ id: String) {
        guard let pr = playerPresets.first(where: { $0.id == id }) else { endPlacing(); return }
        Self.placePalette?.orderOut(nil)
        let W: CGFloat = 230
        let v = FlippedView()
        var y: CGFloat = 12
        let t = NSTextField(labelWithString: "\(pr.name) · 자리 정하기")
        t.font = .systemFont(ofSize: 13, weight: .semibold)
        t.frame = NSRect(x: 14, y: y, width: W - 28, height: 18); v.addSubview(t); y += 20
        let hint = NSTextField(wrappingLabelWithString: "고른 뒤 화면을 누르면 그 자리로 · 휠로 크기 · Esc 취소")
        hint.font = .systemFont(ofSize: 11); hint.textColor = .secondaryLabelColor
        hint.frame = NSRect(x: 14, y: y, width: W - 28, height: 30); v.addSubview(hint); y += 36
        for (gi, g) in placeTargets(pr).enumerated() {
            if gi > 0 {
                let line = NSBox(frame: NSRect(x: 14, y: y + 3, width: W - 28, height: 1)); line.boxType = .separator; v.addSubview(line); y += 8
            }
            for target in g {
                let b = ActionButton(title: (target.saved ? "✓  " : "○  ") + target.title, symbol: nil) { [unowned self] _ in
                    PlacePicker.start(title: "\(pr.name) · \(target.title)", size: target.size, minSize: target.min, color: target.color) { [unowned self] f in
                        updatePreset(id) { target.save(&$0, f.integral) }
                        startPlacing(id)   // ✓ 표시 · 미리보기 새로
                    }
                    Self.placePalette?.orderFrontRegardless()   // 어두운 판 위로
                }
                b.isBordered = false
                b.alignment = .left
                b.font = .systemFont(ofSize: 12)
                b.contentTintColor = target.saved ? .labelColor : .secondaryLabelColor
                let at = NSMutableAttributedString(string: target.saved ? "●  " : "○  ", attributes: [.foregroundColor: target.color, .font: NSFont.systemFont(ofSize: 12)])
                at.append(NSAttributedString(string: target.title, attributes: [.foregroundColor: target.saved ? NSColor.labelColor : .secondaryLabelColor, .font: NSFont.systemFont(ofSize: 12)]))
                b.attributedTitle = at
                b.wantsLayer = true; b.layer?.cornerRadius = 6
                b.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.06).cgColor
                b.frame = NSRect(x: 10, y: y, width: W - 20, height: 26); v.addSubview(b); y += 30
            }
        }
        y += 4
        let ok = ActionButton(title: "완료", symbol: nil) { [unowned self] _ in endPlacing() }
        ok.bezelStyle = .rounded; ok.keyEquivalent = "\r"
        ok.frame = NSRect(x: W - 90, y: y, width: 80, height: 28); v.addSubview(ok); y += 40
        let fx = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: W, height: y))
        fx.material = .hudWindow; fx.blendingMode = .behindWindow; fx.state = .active
        fx.wantsLayer = true; fx.layer?.cornerRadius = 12; fx.layer?.masksToBounds = true
        v.frame = fx.bounds; fx.addSubview(v)
        let p = Self.placePalette ?? {
            let p = KeyablePanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = true
            p.level = NSWindow.Level(rawValue: NSWindow.Level.popUpMenu.rawValue + 2)
            p.collectionBehavior = [.canJoinAllSpaces, .transient, .fullScreenAuxiliary]
            p.isMovableByWindowBackground = true
            // 처음 자리: 마우스가 있는 화면 위쪽 가운데
            let sc = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main!
            p.setFrame(NSRect(x: sc.visibleFrame.midX - W / 2, y: sc.visibleFrame.maxY - 20 - y, width: W, height: y), display: false)
            return p
        }()
        let top = p.frame.maxY
        p.contentView = fx
        p.setFrame(NSRect(x: p.frame.minX, y: top - y, width: W, height: y), display: true)
        p.orderFrontRegardless()
        Self.placePalette = p
        // 저장된 자리 미리보기는 도구판이 떠 있는 동안 계속
        if let now = playerPresets.first(where: { $0.id == id }) { previewPreset(now) }
        if Self.placeKeyMon == nil {
            Self.placeKeyMon = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] e in
                if e.keyCode == 53, !PlacePicker.active { MainActor.assumeIsolated { self?.endPlacing() }; return nil }
                return e
            }
        }
        NSApp.activate(ignoringOtherApps: true)
    }
    func endPlacing() {
        PlacePicker.cancel()
        PresetPreview.hide()
        Self.placePalette?.orderOut(nil); Self.placePalette = nil
        if let m = Self.placeKeyMon { NSEvent.removeMonitor(m) }; Self.placeKeyMon = nil
    }
    func appName(_ id: String) -> String {
        if let u = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) { return FileManager.default.displayName(atPath: u.path).replacingOccurrences(of: ".app", with: "") }
        return id
    }
    func appIcon(_ id: String) -> NSImage {
        if let u = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) { return NSWorkspace.shared.icon(forFile: u.path) }
        return NSImage(systemSymbolName: "app", accessibilityDescription: nil) ?? NSImage()
    }
    /// 플레이어 창 맨 위 손잡이 줄 오른쪽 끝 단추: Netflix · YouTube · YouTube Music(이 창 접기)
    func makePlayerSiteButtons() -> [NSView] {
        let red = NSColor(red: 0.9, green: 0.04, blue: 0.08, alpha: 1)
        let nf = ActionButton(title: "", symbol: nil) { _ in VideoWindow.netflix.show() }
        nf.isBordered = false
        // N 도 그림으로 (글자면 다른 아이콘보다 떠 보였음) — 다른 아이콘과 같은 14 칸 가운데
        nf.image = NSImage(size: NSSize(width: 14, height: 14), flipped: false) { r in
            let a = NSAttributedString(string: "N", attributes: [.font: NSFont.systemFont(ofSize: 13, weight: .heavy), .foregroundColor: red])
            let sz = a.size()
            a.draw(at: NSPoint(x: (r.width - sz.width) / 2, y: (r.height - sz.height) / 2))
            return true
        }
        nf.imagePosition = .imageOnly
        nf.toolTip = "Netflix 열기 (영상을 작은 창으로 띄울 수 있어요)"
        let yt = ActionButton(title: "", symbol: "play.rectangle.fill") { _ in
            YouTubeWindow.shared.show(YouTubeWindow.shared.isOpen ? nil : YouTubeWindow.clipboardLink())
        }
        yt.isBordered = false
        yt.symbolConfiguration = .init(pointSize: 12, weight: .semibold)
        yt.contentTintColor = .systemRed
        yt.toolTip = "YouTube 열기 (영상을 PIP 로 띄울 수 있어요)"
        // 쇼츠: 세로로 긴 빨간 칸 안에 ▶ (가로 모양 YouTube 단추와 구분) — 누르면 쇼츠 피드로
        let sh = ActionButton(title: "", symbol: nil) { _ in VideoWindow.shorts.show() }
        sh.isBordered = false
        sh.image = NSImage(size: NSSize(width: 14, height: 14), flipped: false) { r in
            let box = NSRect(x: r.midX - 4.5, y: r.minY + 0.5, width: 9, height: 13)
            NSColor.systemRed.setFill()
            NSBezierPath(roundedRect: box, xRadius: 2.5, yRadius: 2.5).fill()
            let tri = NSBezierPath()
            tri.move(to: NSPoint(x: box.midX - 1.8, y: box.midY + 2.6))
            tri.line(to: NSPoint(x: box.midX - 1.8, y: box.midY - 2.6))
            tri.line(to: NSPoint(x: box.midX + 2.6, y: box.midY))
            tri.close()
            NSColor.white.setFill(); tri.fill()
            return true
        }
        sh.imagePosition = .imageOnly
        sh.toolTip = "YouTube 쇼츠 열기"
        let ym = ActionButton(title: "", symbol: nil) { [unowned self] _ in togglePlayerWindow() }
        ym.isBordered = false
        ym.image = Self.ytMusicIcon(14)
        ym.imagePosition = .imageOnly
        ym.toolTip = "플레이어 창 접기 (음악은 계속 나와요 · 메뉴 막대 🧰 에서 다시 열기)"
        // ⌄: 아래로 쏙 내려가며 접힘 (Dock 대신 막대의 ⌃ 로 다시 올림)
        let dn = ActionButton(title: "", symbol: "chevron.down") { [unowned self] _ in slidePlayer(open: false) }
        dn.isBordered = false
        dn.symbolConfiguration = .init(pointSize: 11, weight: .bold)
        dn.toolTip = "아래로 접기 (음악은 계속 나와요 · 화면 아래 막대의 ⌃ 로 다시 올려요)"
        return [nf, yt, sh, ym, dn]
    }
    func syncMusicItem() {
        let open = showPlayer && playerDetached && !playerHidden
        // 열려 있으면 또렷하게, 닫혀 있으면 흐리게
        musicButton.image = Self.ytMusicIcon(14, dim: !open)
    }

    /// 플레이어 창이 열려 있고 화면에 보이는지 (다른 창 뒤에 완전히 가려져 있으면 false)
    var playerOnScreen: Bool {
        guard showPlayer && playerDetached && !playerHidden, let p = playerPanel else { return false }
        return p.isVisible && p.occlusionState.contains(.visible)
    }
    /// Dock 대신 막대의 올리기 / 접기: 보이면 접고, 닫혀 있거나 다른 창 뒤에 가려져 있으면 맨 앞으로
    /// (막대는 도구함을 앞으로 가져오지 않아서, 그냥 열면 잠깐 떴다가 앞 앱 창 뒤로 깔렸음)
    func dockTogglePlayer() {
        if playerOnScreen { slidePlayer(open: false); return }
        slidePlayer(open: true)
    }

    /// 플레이어 창을 아래로 쏙 내리며 접기 / 아래에서 쑥 올리며 열기
    /// 창 자체를 움직이면(창 위치 애니메이션) 웹 화면까지 매번 다시 그려져서 뚝뚝 끊겼음 →
    /// 창은 그대로 두고 안의 그림(레이어)만 GPU 로 밀어 내리고 흐리게 (창 테두리 밖은 잘려서 '쏙 들어가는' 모양)
    private var sliding = false
    func slidePlayer(open: Bool) {
        guard !sliding else { return }
        if !open {
            guard let p = playerPanel, p.isVisible, let v = p.contentView else { togglePlayerWindow(); return }
            v.wantsLayer = true
            guard let layer = v.layer else { togglePlayerWindow(); return }
            sliding = true
            let shadow = p.hasShadow
            p.hasShadow = false
            CATransaction.begin()
            CATransaction.setCompletionBlock { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if self.showPlayer && self.playerDetached && !self.playerHidden { self.togglePlayerWindow() }
                    layer.removeAnimation(forKey: "slide")
                    p.hasShadow = shadow
                    self.sliding = false
                }
            }
            layer.add(Self.slideAnim(height: v.bounds.height, open: false), forKey: "slide")
            CATransaction.commit()
            return
        }
        if !(showPlayer && playerDetached && !playerHidden) { togglePlayerWindow() }
        NSApp.activate(ignoringOtherApps: true)
        guard let p = playerPanel, let v = p.contentView else { return }
        v.wantsLayer = true
        p.orderFrontRegardless()
        guard let layer = v.layer else { return }
        sliding = true
        let shadow = p.hasShadow
        p.hasShadow = false
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            MainActor.assumeIsolated {
                layer.removeAnimation(forKey: "slide")
                p.hasShadow = shadow
                p.invalidateShadow()
                self?.sliding = false
            }
        }
        layer.add(Self.slideAnim(height: v.bounds.height, open: true), forKey: "slide")
        CATransaction.commit()
    }

    private static func slideAnim(height: CGFloat, open: Bool) -> CAAnimationGroup {
        let dy = min(220, height * 0.45)
        let move = CABasicAnimation(keyPath: "transform.translation.y")
        move.fromValue = open ? -dy : 0
        move.toValue = open ? 0 : -dy
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = open ? 0 : 1
        fade.toValue = open ? 1 : 0
        let g = CAAnimationGroup()
        g.animations = [move, fade]
        g.duration = open ? 0.26 : 0.22
        g.timingFunction = CAMediaTimingFunction(name: open ? .easeOut : .easeIn)
        g.fillMode = .forwards
        g.isRemovedOnCompletion = false
        return g
    }

    func togglePlayerWindow() {
        let open = showPlayer && playerDetached && !playerHidden
        if open {
            playerHidden = true
            refresh()
            return
        }
        playerHidden = false
        if !music.isActive { music.start() }
        if !playerDetached { toggleDetach(.player) }
        refresh()
        // 화면 끝에 접혀 있었으면 펴서 보이게
        if let p = playerPanel {
            if let dock = EdgeDock.dock(for: p), dock.collapsed { dock.expand() }
            p.orderFrontRegardless()
            HoverRaise.raiseWhileHovered(p)
        }
    }
    var settings: NSPanel?
    var colsField: NSTextField!, rowsField: NSTextField!
    var colsStepper: NSStepper!, rowsStepper: NSStepper!
    var sizeSlider: NSSlider!, sizeLabel: NSTextField!
    var widgetCheck: NSButton!
    var dockCheck: NSButton!
    var hideDock = false
    // 검색 · 위쪽 줄 (창을 다시 그려도 검색칸은 그대로 유지해 입력이 끊기지 않게)
    var query = ""
    var root: NSView?
    lazy var searchField: NSSearchField = {
        let f = NSSearchField(frame: .zero)
        f.placeholderString = "앱 찾기"
        f.delegate = self
        f.sendsSearchStringImmediately = true
        f.focusRingType = .none
        return f
    }()
    lazy var finderButton: ActionButton = {
        // 글자 없이 Finder 아이콘만, 다른 아이콘 버튼들과 같은 크기로
        let b = ActionButton(title: "", symbol: nil) { [unowned self] _ in launch("com.apple.finder") }
        let img = NSWorkspace.shared.icon(forFile: "/System/Library/CoreServices/Finder.app")
        img.size = NSSize(width: 18, height: 18)
        b.image = img
        b.imagePosition = .imageOnly
        b.isBordered = false
        b.toolTip = "Finder 열기"
        b.frame.size = NSSize(width: 24, height: 24)
        return b
    }()
    lazy var youtubeButton: ActionButton = {
        // YouTube 영상 창 (PIP 버튼이 있음). 누르면 창, 클립보드에 YouTube 링크가 있으면 바로 그 영상
        let b = ActionButton(title: "", symbol: "play.rectangle.fill") { _ in
            YouTubeWindow.shared.show(YouTubeWindow.shared.isOpen ? nil : YouTubeWindow.clipboardLink())
        }
        b.isBordered = false
        b.symbolConfiguration = .init(pointSize: 13, weight: .semibold)
        b.contentTintColor = .systemRed
        b.toolTip = "YouTube 열기 (영상을 PIP 로 띄울 수 있어요)"
        b.frame.size = NSSize(width: 24, height: 24)
        return b
    }()
    lazy var netflixButton: ActionButton = {
        // Netflix 영상 창 (YouTube 와 같은 작은 창 PIP)
        let b = ActionButton(title: "N", symbol: nil) { _ in VideoWindow.netflix.show() }
        b.isBordered = false
        b.font = .systemFont(ofSize: 15, weight: .heavy)
        b.contentTintColor = NSColor(red: 0.9, green: 0.04, blue: 0.08, alpha: 1)
        b.attributedTitle = NSAttributedString(string: "N", attributes: [
            .font: NSFont.systemFont(ofSize: 15, weight: .heavy),
            .foregroundColor: NSColor(red: 0.9, green: 0.04, blue: 0.08, alpha: 1)])
        b.toolTip = "Netflix 열기 (영상을 작은 창으로 띄울 수 있어요)"
        b.frame.size = NSSize(width: 24, height: 24)
        return b
    }()
    /// 메일 (안 읽은 수 배지 · 누르면 최근 메일)
    lazy var mailButton: MailButton = {
        let b = MailButton()
        // 아직 연결 전이면 누르면 바로 메일 설정으로
        // 누르면 메일 창 (왼쪽 목록 · 오른쪽 본문), 오른쪽 클릭은 짧은 목록 메뉴
        b.onClick = { [unowned self] _ in MailWatch.shared.configured ? MailWindow.shared.show() : openSettingsTab("메일") }
        b.onRightClick = { [unowned self] b in MailWatch.shared.configured ? showMailMenu(from: b) : openSettingsTab("메일") }
        return b
    }()
    func showMailMenu(from b: NSView) {
        let w = MailWatch.shared
        let m = NSMenu()
        if let e = w.lastError {
            let i = NSMenuItem(title: "⚠︎ " + e, action: nil, keyEquivalent: "")
            m.addItem(i)
            m.addItem(.separator())
        }
        let head = NSMenuItem(title: w.unreadCount > 0 ? "안 읽은 메일 \(w.unreadCount)개" : "안 읽은 메일 없음", action: nil, keyEquivalent: "")
        m.addItem(head)
        let df = DateFormatter()
        for it in w.unread {
            df.dateFormat = Calendar.current.isDateInToday(it.date ?? .distantPast) ? "HH:mm" : "M/d"
            let when = it.date.map { df.string(from: $0) } ?? ""
            let uid = it.uid
            let i = Item("\(it.from) — \(it.subject)") { MailWindow.shared.show(); MailWindow.shared.box.selected = uid }
            let t = NSMutableAttributedString(string: it.from, attributes: [.font: NSFont.systemFont(ofSize: 13, weight: .semibold)])
            t.append(NSAttributedString(string: "  \(when)\n", attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor]))
            let subj = it.subject.count > 46 ? String(it.subject.prefix(46)) + "…" : it.subject
            t.append(NSAttributedString(string: subj, attributes: [.font: NSFont.systemFont(ofSize: 12)]))
            i.attributedTitle = t
            m.addItem(i)
        }
        if w.unreadCount > w.unread.count { m.addItem(NSMenuItem(title: "… 외 \(w.unreadCount - w.unread.count)개", action: nil, keyEquivalent: "")) }
        m.addItem(.separator())
        m.addItem(Item("메일 창 열기") { MailWindow.shared.show() })
        m.addItem(Item("메일함 열기 (웹)") { MailWatch.shared.openWeb() })
        m.addItem(Item(w.checking ? "확인하는 중…" : "지금 확인") { MailWatch.shared.check() })
        let all = Item("모두 읽음으로…") { MailWatch.shared.confirmMarkAllRead() }
        all.isEnabled = w.unreadCount > 0
        m.addItem(all)
        m.addItem(Item("메일 설정…") { [unowned self] in openSettingsTab("메일") })
        m.popUp(positioning: nil, at: NSPoint(x: 0, y: b.bounds.height + 4), in: b)
    }
    func updateMailButton() {
        let w = MailWatch.shared
        mailButton.count = w.unreadCount
        mailButton.failed = w.lastError != nil
    }
    // 앱 목록 접기 (전체 / 카테고리별)
    var listCollapsed = false
    /// 앱 목록 탭: 0 전체 · 1 실행 중 · 2 개발자 앱
    var tab = 0
    lazy var devApps: DevApps = {
        let a = DevApps()
        a.onChange = { [unowned self] in refresh() }
        return a
    }()
    var foldedCats: Set<String> = []
    /// 카테고리 보기: 모두 펼치기(세로) / 모두 접기(가로 탭)
    var catTabMode = false
    var catTabSel = 0
    var runTabSel = 0
    var devTabSel = 0
    var deskTabSel = 0
    /// 데스크탑 탭: 마지막으로 읽은 데스크탑 목록
    var desks: [Spaces.Desk] = []
    /// 지금 탭에서 왼쪽 세로 목록에 고른 항목 (탭마다 따로 기억)
    var curSel: Int {
        get { tab == 1 ? runTabSel : (tab == 2 ? devTabSel : (tab == 3 ? deskTabSel : catTabSel)) }
        set {
            switch tab {
            case 1: runTabSel = newValue; d.set(newValue, forKey: "runTabSel")
            case 2: devTabSel = newValue; d.set(newValue, forKey: "devTabSel")
            case 3: deskTabSel = newValue; d.set(newValue, forKey: "deskTabSel")
            default: catTabSel = newValue; d.set(newValue, forKey: "catTabSel")
            }
        }
    }
    var sideCount = 0
    /// 지금 화면에 놓인 앱 칸들 (스크롤 포커스 이동용) · 강조된 앱
    var visibleTiles: [(id: String, tile: Tile)] = []
    var focusedID: String?
    private var focusAcc: CGFloat = 0
    /// 끝까지 스크롤하면 다음 카테고리로 넘어가기 (설정)
    var scrollCrossesCategory = true
    var crossCheck: NSButton!
    /// ⓧ 로 끌 때 물어보기 (설정)
    // MARK: 앱별 메모리 (2초마다 다시 잼, 화면에 숫자가 있을 때만)
    var memTimer: Timer?
    private var memBusy = false
    func startMemoryWatch() {
        memTimer?.invalidate()
        let t = Timer(timeInterval: 2, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.updateMemory() } }
        RunLoop.main.add(t, forMode: .common)
        memTimer = t
        updateMemory()
    }
    func updateMemory() {
        guard Tile.showMemory, !memBusy, window?.isVisible == true else { return }
        let tiles = Tile.memTiles.allObjects
        let pids = Set(tiles.map(\.memPID).filter { $0 > 0 })
        guard !pids.isEmpty else { return }
        memBusy = true
        DispatchQueue.global(qos: .utility).async {
            let m = AppMemory.snapshot(apps: pids)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.memBusy = false
                    Tile.memCache = m
                    Tile.memTiles.allObjects.forEach { $0.setMemory(m[$0.memPID]) }
                    self.resortIfNeeded()
                }
            }
        }
    }
    /// 실행 중 탭: 메모리를 많이 쓰는 앱부터 (아직 못 잰 앱은 원래 순서대로 뒤에)
    func memSorted(_ ids: [String]) -> [String] {
        guard Tile.showMemory else { return ids }
        let mem = ids.map { id in running(id).flatMap { Tile.memCache[$0.processIdentifier] } ?? 0 }
        return ids.indices.sorted { mem[$0] != mem[$1] ? mem[$0] > mem[$1] : $0 < $1 }.map { ids[$0] }
    }
    /// 지금 실행 중 탭에 보이는 순서 · 마지막으로 다시 정렬한 때
    var runOrder: [String] = []
    private var lastMemSort = Date.distantPast
    /// 메모리를 새로 잰 뒤 순서가 달라졌으면 다시 그림 (너무 자주 흔들리지 않게 8초에 한 번까지)
    private func resortIfNeeded() {
        guard tab == 1, Tile.showMemory, query.trimmingCharacters(in: .whitespaces).isEmpty,
              Date().timeIntervalSince(lastMemSort) > 8 else { return }
        let run = runningIDs()
        let now = memSorted(allIds.filter { run.contains($0) }) + memSorted(run.filter { locate($0) == nil })
        guard now != runOrder else { return }
        lastMemSort = Date()
        refresh()
    }
    var memoryCheck: NSButton!
    @objc func memoryChecked(_ b: NSButton) {
        Tile.showMemory = b.state == .on
        d.set(Tile.showMemory, forKey: "showMemory")
        refresh()
        updateMemory()
    }

    var confirmQuit: Bool = UserDefaults.standard.object(forKey: "confirmQuit") as? Bool ?? true
    var confirmCheck: NSButton!
    /// 도구함 다시 시작: 1초 뒤 다시 켜도록 맡겨 두고 끔
    @objc func restartSelf() {
        let path = Bundle.main.bundlePath
        let sh = Process()
        sh.executableURL = URL(fileURLWithPath: "/bin/sh")
        sh.arguments = ["-c", "sleep 1; open \"\(path)\""]
        try? sh.run()
        NSApp.terminate(nil)
    }

    /// 앱 다시 시작: 정상 종료 → 완전히 꺼지면 다시 켬 (10초 안에 안 꺼지면 그만둠)
    func restartApp(_ r: NSRunningApplication) {
        guard let url = r.bundleURL else { return }
        r.terminate()
        var tries = 0
        Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { t in
            tries += 1
            if r.isTerminated {
                t.invalidate()
                let cfg = NSWorkspace.OpenConfiguration()
                cfg.activates = true
                NSWorkspace.shared.openApplication(at: url, configuration: cfg)
            } else if tries > 40 {
                t.invalidate()   // 저장할지 묻는 중이거나 응답 없음
            }
        }
    }

    /// 데스크탑 탭: 앱 창을 다른 데스크탑으로 (제목 막대 잡고 넘기는 방식이라 잠깐 화면이 넘어감)
    func moveToDesk(_ id: String, _ k: Int) {
        guard desks.indices.contains(k), let r = running(id) else { return }
        Spaces.move(pid: r.processIdentifier, to: desks[k], desks: desks) { [weak self] msg in
            if let msg {
                Notice.show(msg)
            }
            // 창 정보가 늦게 바뀌는 앱도 있어 한 번 더
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { self?.refresh() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { self?.refresh() }
        }
    }

    func setConfirmQuit(_ on: Bool) {
        confirmQuit = on
        d.set(on, forKey: "confirmQuit")
        if settings != nil { syncSettings() }
    }
    @objc func confirmChecked(_ b: NSButton) { setConfirmQuit(b.state == .on) }
    enum FocusEdge { case first, last }
    var pendingFocusEdge: FocusEdge?
    var lastTabMode = false

    func setFocus(_ id: String?, reveal: Bool = false) {
        focusedID = id
        for (tid, t) in visibleTiles { t.focused = tid == id }
        if reveal, let t = visibleTiles.first(where: { $0.id == id })?.tile {
            // 강조가 화면 밖이면 목록을 따라 스크롤
            t.scrollToVisible(t.bounds.insetBy(dx: 0, dy: -10))
        }
    }

    /// 앱 영역에서 스크롤: 아래 · 왼쪽으로 쓸면 다음 앱, 위 · 오른쪽이면 이전 앱으로 강조를 옮김
    func focusScroll(_ e: NSEvent) {
        guard !visibleTiles.isEmpty, e.momentumPhase.isEmpty else { return }
        if e.phase == .began { focusAcc = 0 }
        let dx = e.scrollingDeltaX, dy = e.scrollingDeltaY
        let delta = abs(dx) > abs(dy) ? dx : dy
        var steps = 0
        if isWheelNotch(e) {
            // 마우스 휠: 한 칸 굴리면 한 칸 (값이 작게 들어오는 첫 칸도 바로 반응)
            if delta != 0 { steps = delta < 0 ? 1 : -1 }
            focusAcc = 0
        } else {
            // 트랙패드: 손가락 움직인 만큼
            focusAcc += delta
            let unit: CGFloat = 16
            while abs(focusAcc) >= unit { steps += focusAcc < 0 ? 1 : -1; focusAcc += focusAcc < 0 ? unit : -unit }
        }
        guard steps != 0 else { return }
        let cur = visibleTiles.firstIndex { $0.id == focusedID } ?? (steps > 0 ? -1 : visibleTiles.count)
        let want = cur + steps
        // 끝을 넘어서 스크롤하면 다음 · 이전 카테고리로 (설정에서 켜고 끔, 왼쪽 목록 보기일 때)
        if scrollCrossesCategory, lastTabMode, want >= visibleTiles.count || want < 0 {
            let to = curSel + (want < 0 ? -1 : 1)
            if to >= 0 && to < sideCount {
                curSel = to
                pendingFocusEdge = want < 0 ? .last : .first
                focusAcc = 0
                refresh()
                if let t = visibleTiles.first(where: { $0.id == focusedID })?.tile { t.scrollToVisible(t.bounds.insetBy(dx: 0, dy: -10)) }
                return
            }
        }
        let next = min(visibleTiles.count - 1, max(0, want))
        setFocus(visibleTiles[next].id, reveal: true)
    }
    /// 탭 모드에서 카테고리 탭들이 놓인 자리 (끌어다 놓기용)
    var pillRects: [(cat: Int, rect: NSRect)] = []
    private var tabScrollAcc: CGFloat = 0
    private var tabScrollAt = Date.distantPast

    /// 마우스 휠 한 칸인지 (트랙패드 · 매직 마우스는 phase 가 붙어 옴). 휠은 값 크기와 상관없이 한 칸 = 한 칸
    func isWheelNotch(_ e: NSEvent) -> Bool { e.phase.isEmpty && e.momentumPhase.isEmpty }

    /// 카테고리 탭 줄 위에서 스크롤: 아래 · 왼쪽으로 쓸면 다음, 위 · 오른쪽이면 이전
    func tabScroll(_ e: NSEvent) {
        guard e.momentumPhase.isEmpty else { return }          // 관성 스크롤은 무시
        if e.phase == .began { tabScrollAcc = 0 }
        let dx = e.scrollingDeltaX, dy = e.scrollingDeltaY
        let delta = abs(dx) > abs(dy) ? dx : dy
        if isWheelNotch(e) {
            // 마우스 휠: 한 칸에 하나씩 (첫 칸도 바로)
            guard delta != 0, Date().timeIntervalSince(tabScrollAt) > 0.08 else { return }
            tabScrollAcc = delta
        } else {
            tabScrollAcc += delta
            guard abs(tabScrollAcc) >= 28, Date().timeIntervalSince(tabScrollAt) > 0.18 else { return }
        }
        let step = tabScrollAcc < 0 ? 1 : -1
        tabScrollAcc = 0
        tabScrollAt = Date()
        let next = min(sideCount - 1, max(0, curSel + step))
        guard next != curSel else { return }
        curSel = next
        refresh()
    }

    /// 위치 고정 자물쇠 (🔒 고정 · 🔓 풀림)
    lazy var lockButton: ActionButton = {
        let b = ActionButton(title: "", symbol: "lock.open") { [unowned self] _ in toggleLocked() }
        b.isBordered = false
        b.symbolConfiguration = .init(pointSize: 12, weight: .semibold)
        b.frame.size = NSSize(width: 24, height: 24)
        return b
    }()
    func updateLockButton() {
        lockButton.image = NSImage(systemSymbolName: locked ? "lock.fill" : "lock.open", accessibilityDescription: nil)
        lockButton.contentTintColor = locked ? .launcherAccent : nil
        lockButton.toolTip = locked ? "창 위치 고정됨 — 누르면 풀려요" : "누르면 창 위치를 고정해요"
    }
    lazy var bulkButton: ActionButton = {
        let b = ActionButton(title: "", symbol: "rectangle.stack.badge.minus") { b in popUp(BulkWindows.menu(), under: b) }
        b.isBordered = false
        b.symbolConfiguration = .init(pointSize: 12, weight: .semibold)
        b.toolTip = "열린 창 모두 닫기 · 최소화 · 앱 모두 종료"
        b.frame.size = NSSize(width: 24, height: 24)
        return b
    }()
    lazy var topBar: NSView = {
        let v = DragArea(frame: .zero)
        v.isLocked = { [unowned self] in locked }
        v.addSubview(searchField)
        v.addSubview(finderButton)
        // Netflix · YouTube · YouTube Music 단추는 플레이어 창 위쪽 줄로 옮김
        v.addSubview(mailButton)
        v.addSubview(bulkButton)
        v.addSubview(lockButton)
        return v
    }()
    var installed: [(id: String, name: String)]?
    // YouTube Music 미니 플레이어
    var playerEnabled = true
    var playerCheck: NSButton!
    var playerH: CGFloat { PlayerBar.height }
    /// 도구함 글자 크기 배율 (앱 이름 · 카테고리 제목 · 플레이어 곡 정보)
    var uiScale: CGFloat = 1 {
        didSet { Tile.fontScale = uiScale; PlayerBar.fontScale = uiScale }
    }
    var lockCheck: NSButton!
    var uiScaleLabel: NSTextField!
    var lastSong = ""
    lazy var music: YTMusic = {
        let m = YTMusic()
        YTMusic.shared = m
        m.onFoundChange = { [unowned self] in refresh() }
        m.onUpdate = { [unowned self] st, art in
            playerBar.update(st, art: art)
            lyrics.playerUpdated(st)
            if d.bool(forKey: "ytmDebug") {   // 진단용: 읽은 상태를 파일로
                let line = "title=\(st.title) | byline=\(st.byline) | time=\(st.time) | pos=\(st.position)/\(st.duration) | playing=\(String(describing: st.playing)) | like=\(st.liked) | repeat=\(st.repeatLabel) | vol=\(st.volume) | muted=\(st.muted) | page=\(st.pageOpen) | art=\(art != nil) | artURL=\(st.artURL)\n"
                try? line.write(toFile: NSHomeDirectory() + "/MyLauncher/ytm-status.txt", atomically: true, encoding: .utf8)
            }
            // 곡이 바뀌면 메뉴바 메뉴의 곡 제목도 새로
            if st.title != lastSong { lastSong = st.title; buildStatusMenu() }
        }
        return m
    }()
    // ⧉ 떼어 낸 창: 플레이어 · 가사 줄
    enum Part { case player, lyrics }
    /// 플레이어 · 가사 줄은 늘 따로 (도구함 창에 다시 합치지 않음 — 위쪽 줄 ≡ 로 크게 ↔ 작게만)
    var playerDetached = true
    var lyricsDetached = true
    var playerPanel: NSWindow?
    var lyricsPanel: NSWindow?

    /// 플레이어와 가사 줄은 늘 함께 떼어 내고 함께 합침 (어느 쪽 ⧉ 를 눌러도)
    func toggleDetach(_ part: Part) {
        // 늘 따로: 합치기는 안 함 (예전 설정 값만 정리)
        guard !(playerDetached && lyricsDetached) else { return }
        let on = true
        playerDetached = on; lyricsDetached = on
        d.set(on, forKey: "playerDetached"); d.set(on, forKey: "lyricsDetached")
        playerBar.detached = on
        lyrics.model.stripDetached = on
        lyricsPanel?.orderOut(nil)
        if !on { EdgeDock.player.windowShown() }   // 합치면 접힌 손잡이도 정리
        refresh()
    }

    /// 떼어 낸 창 하나 (위젯과 같은 카드 모양, 맨 위 손잡이로 옮김, 위치 기억)
    func detachedPanel(_ part: Part) -> NSWindow {
        if let p = part == .player ? playerPanel : lyricsPanel { return p }
        let p = WidgetWindow(contentRect: NSRect(x: 0, y: 0, width: 340, height: 120), styleMask: [.borderless], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.isReleasedWhenClosed = false
        p.isMovableByWindowBackground = false
        let name = part == .player ? "DetachedPlayer" : "DetachedLyrics"
        let first = d.string(forKey: "NSWindow Frame \(name)") == nil
        p.setFrameAutosaveName(name)
        if first, let main = window {
            // 처음엔 도구함 창 옆에
            let off: CGFloat = part == .player ? 0 : 140
            p.setFrameTopLeftPoint(NSPoint(x: main.frame.maxX + 12, y: main.frame.maxY - off))
        }
        if part == .player {
            playerPanel = p
            // 떼어 낸 플레이어도 화면 끝에 붙이고 접을 수 있게
            EdgeDock.player.present = { $0.orderFrontRegardless() }
            EdgeDock.player.attach(p)
        } else { lyricsPanel = p }
        return p
    }

    /// 떼어 낸 창에 그 부분을 넣고 크기 · 높이를 맞춤
    func showDetached(_ part: Part, view: NSView, width: CGFloat, height: CGFloat, below: (NSView, CGFloat)? = nil) {
        let p = detachedPanel(part)
        let handle: CGFloat = 20
        // 맨 아래 여백 (가사 칸 아래가 양옆보다 좁아 보이지 않게)
        let bottomPad: CGFloat = 6
        let belowH = below?.1 ?? 0
        let size = NSSize(width: width, height: height + belowH + handle + bottomPad)
        let fx: NSVisualEffectView
        if let cur = p.contentView as? NSVisualEffectView { fx = cur } else {
            fx = NSVisualEffectView(frame: NSRect(origin: .zero, size: size))
            fx.material = .hudWindow
            fx.blendingMode = .behindWindow
            fx.state = .active
            fx.maskImage = roundedMask(Theme.playerRadius)
            p.contentView = fx
        }
        let top = p.frame.maxY
        p.setFrame(NSRect(x: p.frame.minX, y: top - size.height, width: size.width, height: size.height), display: false)
        fx.frame = NSRect(origin: .zero, size: size)
        p.appearance = Theme.appearance
        Theme.attach(to: fx, corner: Theme.playerRadius, sticker: false)
        let grip = fx.subviews.first(where: { $0 is DragHandle }) as? DragHandle ?? {
            let g = DragHandle(frame: .zero)
            g.isLocked = { [unowned self] in locked }
            fx.addSubview(g)
            return g
        }()
        // 플레이어는 위에 자체 여백(6)이 있어서, 손잡이 줄을 그만큼 아래로 넓혀 단추 · 막대가 창 위 끝과 내용 위 끝의 딱 가운데에 오게
        let stripH: CGFloat = part == .player ? handle + 6 : handle
        let stripMid = size.height - stripH / 2
        grip.frame = NSRect(x: 0, y: size.height - stripH, width: size.width, height: stripH)
        // 맨 위 손잡이 줄 왼쪽 끝: ☰ 하나 (창 위치 · 투명도 · 다른 프로그램은 그 안에) — 줄엔 손잡이 막대만 남아 깔끔하게
        if part == .player {
            for b in [pinButton, alphaButton] + playerSiteButtons { b.removeFromSuperview() }
            if hubButton.superview !== fx { fx.addSubview(hubButton) }
            hubButton.frame = NSRect(x: 16, y: stripMid - 9, width: 22, height: 18)
            if foldButton.superview !== fx { fx.addSubview(foldButton) }
            foldButton.frame = NSRect(x: size.width - 16 - 22, y: stripMid - 9, width: 22, height: 18)
            hubButton.contentTintColor = playerClickThrough ? .launcherAccent : .secondaryLabelColor
            // 안 읽은 메일이 있으면 ☰ 옆에 작은 점
            if hubDot.superview !== fx { fx.addSubview(hubDot) }
            hubDot.frame = NSRect(x: hubButton.frame.maxX - 3, y: hubButton.frame.maxY - 7, width: 7, height: 7)
            hubDot.isHidden = MailWatch.shared.unreadCount == 0 && SelfUpdate.shared.available == nil
            if clickTimer == nil { p.alphaValue = playerAlpha; applyClickThrough() }
        }
        if view.superview !== fx { fx.addSubview(view) }
        view.frame = NSRect(x: 0, y: belowH + bottomPad, width: width, height: height)
        view.needsLayout = true
        // 아래에 같이 붙일 것 (플레이어 밑의 가사 줄)
        if let (bv, bh) = below {
            if bv.superview !== fx { fx.addSubview(bv) }
            bv.frame = NSRect(x: 0, y: bottomPad, width: width, height: bh)
        }
        // 왼쪽 · 오른쪽 테두리로 폭 조절 (맨 위에 얹음)
        for (r, x) in [(detachedLeft, 0), (detachedRight, size.width - 6)] as [(EdgeResizer, CGFloat)] {
            r.removeFromSuperview()
            r.frame = NSRect(x: x, y: 0, width: 6, height: size.height)
            fx.addSubview(r)
        }
        // 크게 보기면 아래 가장자리로 높이 조절
        detachedBottom.removeFromSuperview()
        if let (bv, _) = below, bv === bigPlayer {
            detachedBottom.frame = NSRect(x: 6, y: 0, width: size.width - 12, height: 6)
            fx.addSubview(detachedBottom)
        }
        // 아래 두 모서리 (대각선) — 가장자리 손잡이보다 위에
        for (r, x) in zip(detachedCorners, [0, size.width - 14] as [CGFloat]) {
            r.removeFromSuperview()
            r.frame = NSRect(x: x, y: 0, width: 14, height: 14)
            fx.addSubview(r)
        }
        Theme.chrome(fx, radius: Theme.playerRadius)
        // 맨 위 줄 단추는 플레이어 위로 (아래쪽 몇 칸이 플레이어 여백과 겹쳐도 눌리게)
        if part == .player, hubButton.superview === fx { hubButton.removeFromSuperview(); fx.addSubview(hubButton) }
        if part == .player, foldButton.superview === fx { foldButton.removeFromSuperview(); fx.addSubview(foldButton) }
        if widget { hoverRaise(fx, base: { [unowned self] in part == .player ? playerLevel : widgetLevels[widgetLevel].1 }) }
        // 마우스를 올려 잠깐 맨 앞으로 나와 있는 중이면 그대로 둠
        if !(p.level == .floating && NSMouseInRect(NSEvent.mouseLocation, p.frame, false)) {
            p.level = part == .player ? playerLevel : (widget ? widgetLevels[widgetLevel].1 : .floating)
        }
        p.collectionBehavior = widget ? [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenNone] : []
        // 화면 끝에 접어 둔 상태면 다시 띄우지 않음
        // 이미 떠 있으면 다시 '맨 앞으로' 보내지 않음 (게임(Wine) 등이 포커스가 바뀐 줄 알고 키 상태를 다시 읽던 문제)
        if EdgeDock.dock(for: p)?.collapsed != true, !p.isVisible { p.orderFrontRegardless() }
    }

    lazy var lyrics: LyricsController = {
        let c = LyricsController(music: music)
        c.model.onStripToggle = { [unowned self] in refresh() }   // 가사 줄 펼치기/접기 → 창 높이 다시
        c.model.onDetach = nil   // 늘 따로라 합치기 단추 없음
        // 작게 보기 다음 곡 줄을 누르면 크게 보기
        c.model.onNextTap = { [unowned self] in
            if !BigPlayerView.enabled { setPlayerBig(true) }
        }
        c.model.stripDetached = lyricsDetached
        return c
    }()
    lazy var playerBar: PlayerBar = {
        let b = PlayerBar(music: music)
        b.onLyrics = { [unowned self] in lyrics.toggle() }
        b.onDetach = { [unowned self] in toggleDetach(.player) }
        b.onBig = { [unowned self] in
            setPlayerBig(!BigPlayerView.enabled)
        }
        b.big = BigPlayerView.enabled
        b.detached = playerDetached
        DispatchQueue.main.async { [unowned self] in startPresetWatch() }
        return b
    }()
    lazy var bigPlayer: BigPlayerView = {
        let v = BigPlayerView(music: music, lyricsView: lyrics.tabView, sideLyrics: lyrics.sideView)
        v.onLyricsWindow = { [unowned self] in lyrics.show() }
        lyrics.onSideDetach = { [weak v] d in v?.sideDetached = d }
        v.onSideReattach = { [unowned self] in lyrics.attachSide() }
        v.onVolume = { [unowned self] b in playerBar.showVolume(from: b) }
        v.onNudge = { [unowned self] d in playerBar.nudgeVolume(d) }
        return v
    }()
    var showPlayer: Bool { playerEnabled && music.isActive }
    /// 위쪽 줄 높이 (위젯이면 맨 위 손잡이 자리만큼 더)
    let barRowH: CGFloat = 40
    var handleH: CGFloat { widget ? 20 : 0 }
    var topH: CGFloat { barRowH + handleH }
    /// 사용자가 아래 손잡이로 정한 앱 목록 높이 (nil 이면 내용에 맞춤)
    var userListH: CGFloat? = {
        let v = UserDefaults.standard.double(forKey: "userListH")
        return v > 0 ? CGFloat(v) : nil
    }()
    var lastViewH: CGFloat = 0
    var lastDocH: CGFloat = 0
    private var resizeStartH: CGFloat = 0
    let gripH: CGFloat = 12
    lazy var resizeHandle: ResizeHandle = {
        let r = ResizeHandle(frame: .zero)
        r.onBegin = { [unowned self] in resizeStartH = lastViewH }
        r.onDrag = { [unowned self] dy in
            let v = max(40, min(lastDocH, resizeStartH + dy)).rounded()
            guard abs(v - (userListH ?? lastViewH)) >= 2 else { return }
            userListH = v
            d.set(Double(v), forKey: "userListH")
            refresh()
        }
        r.onReset = { [unowned self] in
            userListH = nil
            d.removeObject(forKey: "userListH")
            refresh()
        }
        return r
    }()
    /// 테두리로 줄일 수 있는 가장 좁은 폭 (좁은 배치가 찌그러지지 않고 다 들어가는 폭)
    static let minWidth: CGFloat = 276
    /// 모서리 대각선 크기 조절 칸 크기
    static let cornerGrab: CGFloat = 32
    /// 사용자가 테두리로 정한 창 폭 (nil 이면 기본 폭)
    var userWidth: CGFloat? = {
        let v = UserDefaults.standard.double(forKey: "userWidth")
        return v > 0 ? CGFloat(v) : nil
    }()
    private var widthStart: (w: CGFloat, left: CGFloat, right: CGFloat) = (0, 0, 0)
    /// 떼어 낸 플레이어 창 폭 (테두리로 정함, nil 이면 도구함 창 폭)
    var detachedWidth: CGFloat? = {
        let v = UserDefaults.standard.double(forKey: "detachedWidth")
        return v > 0 ? CGFloat(v) : nil
    }()
    private func detachedResizer(left: Bool) -> EdgeResizer {
        let r = EdgeResizer(frame: .zero)
        r.onBegin = { [unowned self] in
            let f = playerPanel?.frame ?? .zero
            widthStart = (f.width, f.minX, f.maxX)
        }
        r.onEnd = { [unowned self] in showLimit(false) }
        r.onDrag = { [unowned self] dx in
            let raw = (widthStart.w + (left ? -dx : dx)).rounded()
            showLimit(raw < (BigPlayerView.enabled ? max(Self.minWidth, BigPlayerView.minWidth) : Self.minWidth))
            let v = max(Self.minWidth, raw)
            guard abs(v - (detachedWidth ?? widthStart.w)) >= 3 else { return }
            detachedWidth = v
            d.set(Double(v), forKey: "detachedWidth")
            refresh()
            if left, let p = playerPanel { p.setFrameOrigin(NSPoint(x: widthStart.right - p.frame.width, y: p.frame.minY)) }
        }
        r.onReset = { [unowned self] in
            detachedWidth = nil
            d.removeObject(forKey: "detachedWidth")
            refresh()
        }
        return r
    }
    /// 크게 보기 플레이어: 아래 가장자리를 끌어서 높이 조절 (위 끝은 그대로, 아래로 늘어남)
    private var bigHStart: CGFloat = 0
    lazy var detachedBottom: EdgeResizer = {
        let r = EdgeResizer(frame: .zero)
        r.vertical = true
        r.onBegin = { [unowned self] in bigHStart = BigPlayerView.userHeight }
        r.onEnd = { [unowned self] in showLimit(false) }
        r.onDrag = { [unowned self] dy in
            showLimit((bigHStart + dy).rounded() < BigPlayerView.height)
            // 화면 아래를 넘지 않게
            let room = (playerPanel.flatMap { p in (p.screen ?? NSScreen.main).map { p.frame.minY - $0.visibleFrame.minY } } ?? 0)
            let maxH = BigPlayerView.userHeight + max(0, room)
            let v = max(BigPlayerView.height, min(maxH, (bigHStart + dy).rounded()))
            guard abs(v - BigPlayerView.userHeight) >= 2 else { return }
            BigPlayerView.userHeight = v
            refresh()
        }
        r.onReset = { [unowned self] in
            UserDefaults.standard.removeObject(forKey: "bigPlayerH")
            refresh()
        }
        return r
    }()
    lazy var detachedLeft = detachedResizer(left: true)
    lazy var detachedRight = detachedResizer(left: false)
    /// 최소 크기에 닿으면 플레이어 창 테두리를 붉게 (손을 떼면 사라짐)
    private lazy var limitBorder: NSView = {
        let v = PassView()
        v.wantsLayer = true
        v.layer?.borderColor = NSColor.systemRed.withAlphaComponent(0.85).cgColor
        v.layer?.borderWidth = 2.5
        v.layer?.cornerRadius = Theme.playerRadius
        v.isHidden = true
        return v
    }()
    func showLimit(_ on: Bool) {
        guard let fx = playerPanel?.contentView else { return }
        if limitBorder.superview !== fx { fx.addSubview(limitBorder) }
        limitBorder.frame = fx.bounds
        guard limitBorder.isHidden == on else { return }
        if on { limitBorder.removeFromSuperview(); fx.addSubview(limitBorder) }   // 맨 위에
        limitBorder.isHidden = !on
        if on { NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now) }
    }
    /// 아래 두 모서리: 대각선으로 끌어 폭 · 높이를 한 번에 (높이는 크게 보기일 때만 — 작게 보기는 내용에 맞춤)
    lazy var detachedCorners: [FrameResizer] = [true, false].map { detachedCorner(left: $0) }
    private func detachedCorner(left: Bool) -> FrameResizer {
        let r = FrameResizer(left ? [.bottom, .left] : [.bottom, .right])
        r.onBegin = { [unowned self] in
            let f = playerPanel?.frame ?? .zero
            widthStart = (f.width, f.minX, f.maxX)
            bigHStart = BigPlayerView.userHeight
        }
        r.onEnd = { [unowned self] in showLimit(false) }
        r.onDrag = { [unowned self] dx, dy in
            var changed = false
            let rawW = (widthStart.w + (left ? -dx : dx)).rounded()
            let minW = BigPlayerView.enabled ? max(Self.minWidth, BigPlayerView.minWidth) : Self.minWidth
            var atMin = rawW < minW
            if BigPlayerView.enabled, (bigHStart - dy).rounded() < BigPlayerView.height { atMin = true }
            showLimit(atMin)
            let w = max(Self.minWidth, rawW)
            if abs(w - (detachedWidth ?? widthStart.w)) >= 3 { detachedWidth = w; d.set(Double(w), forKey: "detachedWidth"); changed = true }
            if BigPlayerView.enabled {
                let room = (playerPanel.flatMap { p in (p.screen ?? NSScreen.main).map { p.frame.minY - $0.visibleFrame.minY } } ?? 0)
                let maxH = BigPlayerView.userHeight + max(0, room)
                let h = max(BigPlayerView.height, min(maxH, (bigHStart - dy).rounded()))
                if abs(h - BigPlayerView.userHeight) >= 2 { BigPlayerView.userHeight = h; changed = true }
            }
            guard changed else { return }
            refresh()
            if left, let p = playerPanel { p.setFrameOrigin(NSPoint(x: widthStart.right - p.frame.width, y: p.frame.minY)) }
        }
        r.onReset = { [unowned self] in
            detachedWidth = nil; d.removeObject(forKey: "detachedWidth")
            UserDefaults.standard.removeObject(forKey: "bigPlayerH")
            refresh()
        }
        return r
    }
    /// 도구함 창 테두리 · 모서리 (왼 · 오른 · 위 · 네 모서리, 아래는 손잡이 줄)
    lazy var frameResizers: [FrameResizer] = [
        [.left], [.right], [.top], [.top, .left], [.top, .right], [.bottom, .left], [.bottom, .right],
    ].map { mainResizer($0) }
    private var frameStart = NSRect.zero
    private func mainResizer(_ e: FrameResizer.Edges) -> FrameResizer {
        let r = FrameResizer(e)
        r.onBegin = { [unowned self] in frameStart = window.frame; resizeStartH = lastViewH }
        r.onDrag = { [unowned self] dx, dy in
            var changed = false
            if e.contains(.left) || e.contains(.right) {
                let v = max(Self.minWidth, (frameStart.width + (e.contains(.left) ? -dx : dx)).rounded())
                if abs(v - (userWidth ?? window.frame.width)) >= 3 { userWidth = v; d.set(Double(v), forKey: "userWidth"); changed = true }
            }
            if e.contains(.top) || e.contains(.bottom), lastDocH > 0, resizeHandle.superview != nil {
                let v = max(40, min(lastDocH, resizeStartH + (e.contains(.top) ? dy : -dy))).rounded()
                if abs(v - (userListH ?? lastViewH)) >= 2 { userListH = v; d.set(Double(v), forKey: "userListH"); changed = true }
            }
            guard changed else { return }
            refresh()
            // 잡은 반대쪽 변은 그대로
            let f = window.frame
            let x = e.contains(.left) ? frameStart.maxX - f.width : frameStart.minX
            let y = e.contains(.top) ? frameStart.minY : f.minY
            if abs(f.minX - x) > 0.5 || abs(f.minY - y) > 0.5 { window.setFrameOrigin(NSPoint(x: x, y: y)) }
        }
        r.onReset = { [unowned self] in
            if e.contains(.left) || e.contains(.right) { userWidth = nil; d.removeObject(forKey: "userWidth") }
            if e.contains(.top) || e.contains(.bottom) { userListH = nil; d.removeObject(forKey: "userListH") }
            refresh()
        }
        return r
    }
    lazy var dragHandle: DragHandle = {
        let h = DragHandle(frame: .zero)
        h.isLocked = { [unowned self] in locked }
        h.onDoubleClick = { [unowned self] in
            guard !locked, let s = (window.screen ?? NSScreen.main)?.visibleFrame else { return }
            window.setFrameTopLeftPoint(NSPoint(x: s.midX - window.frame.width / 2, y: s.maxY - 8))
        }
        return h
    }()

    let gap: CGFloat = 4, barH: CGFloat = 44
    /// 컴팩트 창 (옵션, 처음엔 켬): 창 폭 · 여백 · 묶음 간격을 줄임
    var compactUI: Bool { d.object(forKey: "compactUI") as? Bool ?? true }
    /// 앱 영역에서 스크롤하면 강조가 앱을 하나씩 옮겨 감 (기본 끔 — 끄면 보통 스크롤)
    var scrollFocusApps: Bool { d.object(forKey: "scrollFocusApps") as? Bool ?? false }
    /// 좁은 창 (폭 약 270): 플레이어 두 줄 · 탭 이름 짧게 · 앱 2~3칸
    var narrowUI: Bool { d.object(forKey: "narrowUI") as? Bool ?? false }
    var pad: CGFloat { compactUI ? 10 : 14 }
    var headerH: CGFloat { compactUI ? 24 : 28 }
    var sectionGap: CGFloat { compactUI ? 6 : 10 }

    func applicationDidFinishLaunching(_ n: Notification) {
        // 가림막 · 비추기: 잠금 · 숨기기가 바뀌면 🧰 메뉴 다시, 기억해 둔 것 되살리기 (잠긴 채로)
        Covers.onChange = { [unowned self] in buildStatusMenu() }
        DispatchQueue.main.async { Covers.restoreAll() }
        YouTubeWindow.shared.onChange = { [unowned self] in buildStatusMenu() }
        // 새 버전 확인: 있으면 🧰 옆에 점 · 메뉴 맨 위 · 빠른 막대에 ⬇︎
        SelfUpdate.shared.onChange = { [unowned self] in
            buildStatusMenu()
            statusItem?.button?.title = SelfUpdate.shared.available != nil ? "🧰•" : "🧰"
            statusItem?.button?.toolTip = SelfUpdate.shared.available.map { "도구함 새 버전 \($0.version) — 눌러서 업데이트" }
            hubDot.isHidden = MailWatch.shared.unreadCount == 0 && SelfUpdate.shared.available == nil
        }
        SelfUpdate.shared.start()
        // 새로 재생한 재생기만 남기고 나머지는 일시정지 (Windows 판과 같게)
        MediaHub.shared.start(music: music)
        // 플레이어 창에서 스페이스 = 지금 재생기 재생 / 일시정지 (글자를 쓰는 칸에 있을 땐 그대로 띄어쓰기)
        // (떼어 낸 플레이어 · 가사 줄, 플레이어가 붙어 있는 도구함 창)
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard let self, e.keyCode == 49,
                  e.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty else { return e }
            let w = e.window ?? NSApp.keyWindow
            let ours = (w != nil && w === self.playerPanel) || (w != nil && w === self.lyricsPanel) || (w != nil && w === self.window && self.showPlayer && !self.playerDetached)
            if UserDefaults.standard.bool(forKey: "spaceLog") {
                let line = "\(Date()) win=\(w.map { "\(type(of: $0)) \($0.title)" } ?? "nil") ours=\(ours) fr=\(w?.firstResponder.map { "\(type(of: $0))" } ?? "nil")\n"
                if let h = FileHandle(forWritingAtPath: NSHomeDirectory() + "/MyLauncher/space-log.txt") { h.seekToEndOfFile(); h.write(line.data(using: .utf8)!); h.closeFile() }
                else { try? line.write(toFile: NSHomeDirectory() + "/MyLauncher/space-log.txt", atomically: true, encoding: .utf8) }
            }
            guard ours, !(w?.firstResponder is NSText) else { return e }
            MediaHub.shared.toggle()   // 지금 재생기(YouTube Music · YouTube · Netflix) 재생 / 멈춤
            return nil
        }

        VideoWindow.netflix.onChange = { [unowned self] in buildStatusMenu() }
        VideoWindow.shorts.onChange = { [unowned self] in buildStatusMenu() }
        startMemoryWatch()
        OnScreen.start()
        MailWatch.shared.onChange = { [unowned self] in
            // 켜지는 중엔 창이 아직 없을 수 있어서 한 박자 뒤에, 창이 생긴 뒤에만
            DispatchQueue.main.async { [unowned self] in
                guard root != nil else { return }
                updateMailButton()
            }
        }
        MailWatch.shared.onNew = { [unowned self] in mailButton.pulse(); MailWindow.shared.refreshIfOpen() }
        // 새 메일 토스트: 누르면 메일 창에서 그 메일
        MailWatch.shared.onNewItems = { items in if MailWatch.toast { MailToast.shared.show(items) } }
        MailToast.shared.onOpen = { uid in
            MailWindow.shared.show()
            if uid >= 0 { MailWindow.shared.select(uid) }
        }
        DispatchQueue.main.async { MailWatch.shared.start() }
        FavBar.shared.open = { [unowned self] id in launch(id) }
        DockBar.shared.open = { [unowned self] id in launch(id) }
        DockBar.shared.onToggleWindow = { [unowned self] in dockTogglePlayer() }
        DockBar.shared.isWindowOpen = { [unowned self] in playerOnScreen }
        DockBar.shared.start()
        FavBar.shared.launcherApps = { [unowned self] in allIds }
        FavBar.shared.onChange = { [weak self] in DispatchQueue.main.async { self?.rebuildStatusMenuIfReady() } }
        FavBar.shared.start()
        if let data = d.data(forKey: "categories"), let c = try? JSONDecoder().decode([Category].self, from: data), !c.isEmpty {
            cats = c
        } else {
            // 예전 버전(카테고리 없음)에서 넘어오면 전부 "기본" 카테고리로
            cats = [Category(name: "기본", ids: d.stringArray(forKey: "apps") ?? defaultApps)]
        }
        listMode = d.bool(forKey: "listMode")
        scrollCrossesCategory = d.object(forKey: "scrollCross") as? Bool ?? true
        if d.object(forKey: "cols") != nil {
            cols = 4   // 열은 4칸으로 고정 (예전에 바꿔 둔 값은 쓰지 않음)
            rows = max(1, d.integer(forKey: "rows"))
            iconSize = CGFloat(d.double(forKey: "iconSize"))
        }
        widget = d.bool(forKey: "widget")
        widgetShowsInDock = d.object(forKey: "widgetShowsInDock") as? Bool ?? true
        widgetLevel = min(d.integer(forKey: "widgetLevel"), widgetLevels.count - 1)
        locked = d.bool(forKey: "locked")
        // 글자 크기: 기본은 '자동'(화면 · 아이콘 크기에 맞춤). 직접 정한 적이 있을 때만 그 값
        uiScaleAuto = d.object(forKey: "uiScaleAuto") as? Bool ?? true
        if !uiScaleAuto, d.object(forKey: "uiScale") != nil { uiScale = CGFloat(d.double(forKey: "uiScale")) }

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.title = "🧰"
        // 🧰 누르면 아이콘 줄 팝업, 오른쪽 클릭이면 예전 메뉴
        statusItem.button?.target = self
        statusItem.button?.action = #selector(statusClicked)
        statusItem.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])

        // 앱이 켜지거나 꺼지면 초록 점을 바로 갱신
        let nc = NSWorkspace.shared.notificationCenter
        // 진단: 설정값 spaceMoveTest 에 "pid,데스크탑순번" 을 넣으면 그 앱 창을 옮겨 봄
        Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.d.bool(forKey: "mcDump") { self.d.removeObject(forKey: "mcDump"); Spaces.dumpMissionControl() }
                // 진단: 메뉴 막대 ♪ 누른 것처럼
                if self.d.bool(forKey: "togglePlayerTest") { self.d.removeObject(forKey: "togglePlayerTest"); self.togglePlayerWindow() }
                if self.d.bool(forKey: "quickBarTest") {
                    self.d.removeObject(forKey: "quickBarTest")
                    let p = NSPopover(); p.behavior = .transient; p.contentViewController = QuickBarVC(app: self)
                    if let b = self.statusItem.button { p.show(relativeTo: b.bounds, of: b, preferredEdge: .minY) }
                    self.quickPopover = p
                }
                guard let v = self.d.string(forKey: "spaceMoveTest") else { return }
                self.d.removeObject(forKey: "spaceMoveTest")
                let parts = v.split(separator: ",").compactMap { Int($0) }
                guard parts.count == 2 else { return }
                let ds = Spaces.load()
                guard ds.indices.contains(parts[1]) else { return }
                Spaces.move(pid: pid_t(parts[0]), to: ds[parts[1]], desks: ds) { msg in
                    try? ((msg ?? "ok") + "\n").write(toFile: NSHomeDirectory() + "/MyLauncher/space-test.txt", atomically: true, encoding: .utf8)
                }
            }
        }
        // 데스크탑을 옮기면 데스크탑 탭을 새로
        nc.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if self?.tab == 3 { self?.refresh() } }
        }
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.refresh() } }
        }

        // 창을 다른 모니터로 옮기거나 화면 설정이 바뀌면 글자 크기 자동 다시 맞춤
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        NotificationCenter.default.addObserver(forName: NSWindow.didChangeScreenNotification, object: nil, queue: .main) { [weak self] n in
            MainActor.assumeIsolated {
                guard let self, (n.object as? NSWindow) === self.window else { return }
                self.refreshAfterDrag()
            }
        }

        makeWindow()

        if d.object(forKey: "player") != nil { playerEnabled = d.bool(forKey: "player") }
        listCollapsed = d.bool(forKey: "listCollapsed")
        tab = d.integer(forKey: "listTab")
        catTabMode = d.bool(forKey: "catTabMode")
        catTabSel = d.integer(forKey: "catTabSel")
        runTabSel = d.integer(forKey: "runTabSel")
        devTabSel = d.integer(forKey: "devTabSel")
        deskTabSel = d.integer(forKey: "deskTabSel")
        devApps.load()
        foldedCats = Set(d.stringArray(forKey: "foldedCats") ?? [])
        if playerEnabled { music.start(); lyrics.start() }
        hideDock = d.bool(forKey: "hideDock")
        if hideDock {
            applyDockHiding()
        } else {
            restoreDock()   // 지난번에 비정상 종료돼 못 되돌린 경우
        }
        buildStatusMenu()
    }

    // MARK: 창 / 위젯 모드

    /// 모드에 맞는 창을 새로 만든다. 일반 창과 위젯은 각자 마지막 위치를 따로 기억
    func makeWindow() {
        // 모드를 바꿀 때는 새 창을 직전 창의 왼쪽 위 자리에 띄움 (위젯이 엉뚱한 모니터에 뜨지 않게)
        var carryTopLeft: NSPoint?
        if let old = window {
            carryTopLeft = NSPoint(x: old.frame.minX, y: old.frame.maxY)
            old.setFrameAutosaveName("")
            old.orderOut(nil)
        }
        let autosave = "LauncherWindow"
        let firstRun = carryTopLeft == nil && d.string(forKey: "NSWindow Frame \(autosave)") == nil
        let rect = NSRect(x: 0, y: 0, width: 300, height: 150)
        let w: NSWindow
        if widget {
            w = WidgetWindow(contentRect: rect, styleMask: [.borderless], backing: .buffered, defer: false)
            w.isOpaque = false
            w.backgroundColor = .clear
            w.hasShadow = false   // 그림자를 켜면 가장자리에 검은 테두리 선이 생김
            w.isMovableByWindowBackground = !locked
            w.isMovable = !locked
            w.level = widgetLevels[widgetLevel].1
            w.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenNone]
        } else {
            w = NSWindow(contentRect: rect, styleMask: [.titled, .closable, .miniaturizable],
                         backing: .buffered, defer: false)
            w.title = "도구함"
            w.isMovable = !locked      // 위치 고정이면 제목 막대를 끌어도 안 움직임
        }
        w.isReleasedWhenClosed = false
        w.setFrameAutosaveName(autosave)
        window = w
        topBar.removeFromSuperview()
        resizeHandle.removeFromSuperview()
        frameResizers.forEach { $0.removeFromSuperview() }
        root = nil

        // 위젯은 Dock 에 안 보이게, 일반 창은 Dock 에 보이게
        // 위젯이어도 '표시' 옵션이 켜져 있으면 Dock 아이콘 · 메뉴 막대에 도구함이 뜸 (누르면 앞에 있는 앱이 됨)
        NSApp.setActivationPolicy(widget && !widgetShowsInDock ? .accessory : .regular)
        refresh()
        if let p = carryTopLeft {
            w.setFrameTopLeftPoint(p)
        } else if firstRun {
            w.center()
        }
        // 도구함 창은 띄우지 않음 (없앰)
        EdgeDock.shared.present = { [unowned self] w in if widget { w.orderFrontRegardless() } else { showWindow() } }
        EdgeDock.shared.appSize = { [unowned self] in listMode ? Tile.listIcon(iconSize) : iconSize }
        EdgeDock.shared.onChange = { [weak self] in DispatchQueue.main.async { self?.rebuildStatusMenuIfReady() } }
        EdgeDock.shared.attach(w)
    }

    func setWidget(_ on: Bool) {
        widget = on
        editing = false
        d.set(widget, forKey: "widget")
        makeWindow()
        if settings != nil { syncSettings() }
    }

    @objc func toggleWidgetAction() { setWidget(!widget) }

    /// 카드에 '마우스 올리면 잠깐 맨 앞' 판을 깔기
    func hoverRaise(_ v: NSView, base: (() -> NSWindow.Level)? = nil) {
        let h = v.subviews.first { $0 is HoverRaise } as? HoverRaise ?? {
            let h = HoverRaise(frame: v.bounds)
            h.autoresizingMask = [.width, .height]
            h.base = base ?? { [unowned self] in widgetLevels[widgetLevel].1 }
            v.addSubview(h, positioned: .below, relativeTo: v.subviews.first)
            return h
        }()
        h.frame = v.bounds
    }

    func setWidgetLevel(_ l: Int) {
        widgetLevel = l
        d.set(l, forKey: "widgetLevel")
        window.level = widgetLevels[l].1
        if let p = playerPanel, p.isVisible { p.level = playerLevel; p.orderFrontRegardless() }   // 떼어 낸 플레이어도 같이 (📌 면 항상 위 그대로)
        buildStatusMenu()
    }

    /// 글자 크기 자동: 창이 있는 화면이 작을수록, 아이콘이 작을수록 글자도 작게
    var uiScaleAuto = true

    func autoUIScale() -> CGFloat {
        let h = (window?.screen ?? NSScreen.main)?.frame.height ?? 1080
        var s: CGFloat = h <= 900 ? 0.8 : (h <= 1000 ? 0.85 : (h <= 1200 ? 0.95 : 1.05))
        if iconSize <= 32 { s -= 0.05 } else if iconSize >= 80 { s += 0.1 }
        return min(1.4, max(0.8, (s * 20).rounded() / 20))
    }

    /// 자동이면 지금 화면에 맞는 값으로 (화면이 바뀌거나 아이콘 크기를 바꿀 때마다)
    func applyAutoScale() {
        guard uiScaleAuto else { return }
        let v = autoUIScale()
        if v != uiScale { uiScale = v; playerBar.needsLayout = true }
    }

    func setUIScaleAuto() {
        uiScaleAuto = true
        d.set(true, forKey: "uiScaleAuto")
        applyAutoScale()
        if settings != nil { syncSettings() }
        refresh()
    }

    func setUIScale(_ v: CGFloat) {
        uiScaleAuto = false
        d.set(false, forKey: "uiScaleAuto")
        uiScale = min(1.4, max(0.8, (v * 10).rounded() / 10))
        d.set(Double(uiScale), forKey: "uiScale")
        if settings != nil { syncSettings() }
        playerBar.needsLayout = true
        refresh()
    }

    @objc func crossChecked(_ b: NSButton) {
        scrollCrossesCategory = b.state == .on
        d.set(scrollCrossesCategory, forKey: "scrollCross")
    }

    @objc func lockChecked(_ b: NSButton) { if (b.state == .on) != locked { toggleLocked() } }

    func toggleLocked() {
        locked.toggle()
        updateLockButton()
        dragHandle.needsDisplay = true
        if settings != nil { syncSettings() }
        d.set(locked, forKey: "locked")
        window.isMovableByWindowBackground = !locked
        window.isMovable = !locked
        buildStatusMenu()
    }

    /// 위젯 관련 메뉴 항목들 (메뉴바 메뉴와 위젯 우클릭 메뉴에서 같이 씀)
    func widgetItems() -> [NSMenuItem] {
        var items: [NSMenuItem] = []
        let toggle = Item(widget ? "위젯 모드 끄기 (일반 창으로)" : "위젯 모드로 바꾸기") { [unowned self] in setWidget(!widget) }
        items.append(toggle)
        if widget {
            for (i, l) in widgetLevels.enumerated() {
                let it = Item("    " + l.0) { [unowned self] in setWidgetLevel(i) }
                it.state = i == widgetLevel ? .on : .off
                items.append(it)
            }
        }
        if widget {
            let dock = Item("    Dock · 메뉴 막대에 표시") { [unowned self] in
                widgetShowsInDock.toggle()
                d.set(widgetShowsInDock, forKey: "widgetShowsInDock")
                NSApp.setActivationPolicy(widgetShowsInDock ? .regular : .accessory)
                buildStatusMenu()
            }
            dock.state = widgetShowsInDock ? .on : .off
            items.append(dock)
        }
        let lock = Item(widget ? "    위치 고정" : "창 위치 고정") { [unowned self] in toggleLocked() }
        lock.state = locked ? .on : .off
        items.append(lock)
        return items
    }

    /// 위젯 빈 곳을 우클릭했을 때 나오는 메뉴 (위젯엔 아래 버튼 줄이 없으므로)
    /// 열 때마다 새로 만들어서 체크 표시(위젯 높이 · 위치 고정 등)가 늘 지금 상태와 맞게
    func backgroundMenu() -> NSMenu {
        LiveMenu { [unowned self] m in fillBackgroundMenu(m) }
    }

    func fillBackgroundMenu(_ m: NSMenu) {
        if cats.count == 1 {
            m.addItem(Item("앱 추가…") { [unowned self] in addApp(to: 0) })
        } else {
            let add = NSMenuItem(title: "앱 추가", action: nil, keyEquivalent: "")
            let sub = NSMenu()
            for (c, cat) in cats.enumerated() { sub.addItem(Item(cat.name) { [unowned self] in addApp(to: c) }) }
            add.submenu = sub
            m.addItem(add)
        }
        m.addItem(Item("Dock 앱 가져오기") { [unowned self] in importDock() })
        m.addItem(DockBar.shared.menuItem())
        m.addItem(Item(editing ? "빼기 끝내기" : "앱 빼기 (편집)") { [unowned self] in editing.toggle(); refresh() })
        let cat = NSMenuItem(title: "카테고리", action: nil, keyEquivalent: "")
        cat.submenu = categoriesMenu()
        m.addItem(cat)
        m.addItem(Item("옵션…") { [unowned self] in openSettings() })
        let bulk = NSMenuItem(title: "창 정리", action: nil, keyEquivalent: "")
        bulk.submenu = BulkWindows.menu()
        m.addItem(bulk)
        m.addItem(.separator())
        widgetItems().forEach(m.addItem)
        m.addItem(.separator())
        m.addItem(Item("도구함 다시 시작") { [unowned self] in restartSelf() })
    }

    func categoriesMenu() -> NSMenu {
        let m = NSMenu()
        m.autoenablesItems = false
        m.addItem(Item("새 카테고리…") { [unowned self] in newCategory() })
        m.addItem(Item("Dock 앱 가져오기") { [unowned self] in importDock() })
        m.addItem(.separator())
        for (c, cat) in cats.enumerated() {
            let i = NSMenuItem(title: cat.name, action: nil, keyEquivalent: "")
            i.submenu = categoryMenu(c)
            m.addItem(i)
        }
        return m
    }

    // MARK: Dock 가리기 (도구함이 켜져 있는 동안만 Dock 자동 가리기)

    /// 시스템 Dock 의 "자동으로 가리기" 를 읽고/바꿈. 처음 한 번 macOS 가 System Events 제어 허용을 물어봄
    @discardableResult
    func dockAutohide(set value: Bool? = nil) -> Bool? {
        let src = value.map { "tell application \"System Events\" to set autohide of dock preferences to \($0)" }
            ?? "tell application \"System Events\" to get autohide of dock preferences"
        var err: NSDictionary?
        let r = NSAppleScript(source: src)?.executeAndReturnError(&err)
        if err != nil { return nil }
        return value ?? r?.booleanValue
    }

    func applyDockHiding() {
        guard hideDock else { return }
        // 원래 설정을 한 번만 기억해 두고(앱이 비정상 종료돼도 다음에 되돌릴 수 있게) 자동 가리기 켜기
        if d.object(forKey: "dockWasAutohide") == nil {
            guard let was = dockAutohide() else { dockPermissionFailed(); return }
            d.set(was, forKey: "dockWasAutohide")
        }
        if dockAutohide(set: true) == nil { dockPermissionFailed() }
    }

    func restoreDock() {
        guard d.object(forKey: "dockWasAutohide") != nil else { return }
        let was = d.bool(forKey: "dockWasAutohide")
        if !was { dockAutohide(set: false) }
        d.removeObject(forKey: "dockWasAutohide")
    }

    func dockPermissionFailed() {
        hideDock = false
        d.set(false, forKey: "hideDock")
        d.removeObject(forKey: "dockWasAutohide")
        if settings != nil { syncSettings() }
        buildStatusMenu()
        alert("Dock 을 가리지 못했어요.\n시스템 설정 → 개인정보 보호 및 보안 → 자동화 에서 ‘도구함’이 ‘System Events’를 제어하도록 허용한 뒤 다시 켜 주세요.")
    }

    func setHideDock(_ on: Bool) {
        hideDock = on
        d.set(on, forKey: "hideDock")
        if on { applyDockHiding() } else { restoreDock() }
        if settings != nil { syncSettings() }
        buildStatusMenu()
    }

    @objc func dockChecked(_ b: NSButton) { setHideDock(b.state == .on) }

    func setPlayer(_ on: Bool) {
        playerEnabled = on
        d.set(on, forKey: "player")
        if on {
            music.showWindow()     // 처음 켜면 YouTube Music 창을 열어 로그인할 수 있게
            lyrics.start()
        } else {
            music.stop()
            lyrics.stop()
        }
        refresh()
        if settings != nil { syncSettings() }
    }

    @objc func playerChecked(_ b: NSButton) { setPlayer(b.state == .on) }

    func applicationWillTerminate(_ notification: Notification) {
        if hideDock { restoreDock() }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showWindow()
        return true
    }

    /// 도구함 창은 없앰: Dock 아이콘을 누르는 등 '도구함 열기' 는 플레이어 창을 앞으로
    func showWindow() {
        guard showPlayer else { return }
        if playerHidden || playerPanel?.isVisible != true { togglePlayerWindow(); return }
        if let p = playerPanel {
            if let dock = EdgeDock.dock(for: p), dock.collapsed { dock.expand() }
            p.orderFrontRegardless()
        }
    }

    // MARK: 앱 정보

    var allIds: [String] { cats.flatMap(\.ids) }
    func url(_ id: String) -> URL? { NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) }
    func running(_ id: String) -> NSRunningApplication? {
        mainApp(id)
    }
    func name(_ id: String) -> String {
        guard let u = url(id) else { return devApps.app(id)?.name ?? id }
        return FileManager.default.displayName(atPath: u.path).replacingOccurrences(of: ".app", with: "")
    }
    func icon(_ id: String) -> NSImage {
        if let u = url(id) { return NSWorkspace.shared.icon(forFile: u.path) }
        if devApps.app(id) != nil { return NSImage(systemSymbolName: "arrow.down.app", accessibilityDescription: nil) ?? NSImage() }
        return NSImage(systemSymbolName: "questionmark.app", accessibilityDescription: nil) ?? NSImage()
    }
    func locate(_ id: String) -> (Int, Int)? {
        for (c, cat) in cats.enumerated() {
            if let i = cat.ids.firstIndex(of: id) { return (c, i) }
        }
        return nil
    }

    // MARK: 앱 동작

    /// Dock 아이콘 클릭과 같은 동작: 꺼져 있으면 실행, 켜져 있으면 "다시 열기" 신호를 보내
    /// 닫았거나 최소화·가린 창을 다시 보여 주고 앞으로 가져옴
    func launch(_ id: String) {
        let r = running(id)
        r?.unhide()
        // 지금 화면에 그 앱 창이 하나도 안 보이고 Dock 으로 내려 둔 창이 있으면 그 창을 다시 올림
        // (macOS 는 다른 데스크탑에 보통 창이 하나라도 있으면 앱만 앞으로 하고 내려 둔 창은 그대로 둬서, 눌러도 안 올라왔음)
        if let r, restoreMinimized(r) { return }
        // 창 없는 앱 대신 고른 자식 앱(예: 롤 LeagueClient → LeagueClientUx)이면 부모를 다시 여는 대신 그 앱을 앞으로
        if let r, r.bundleIdentifier != id { Spaces.bringToFront(r); return }
        guard let u = url(id) ?? r?.bundleURL else {
            alert("\(id) 앱을 찾을 수 없어요. 앱을 다시 설치하거나 런처에서 빼 주세요.")
            return
        }
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.activates = true
        NSWorkspace.shared.openApplication(at: u, configuration: cfg) { [weak self] _, err in
            if let err { DispatchQueue.main.async { self?.alert("실행하지 못했어요: \(err.localizedDescription)") } }
        }
    }

    /// 내려 둔 창 올리기: 지금 화면에 보이는 그 앱 창이 없을 때만. 올렸으면 true
    func restoreMinimized(_ r: NSRunningApplication) -> Bool {
        guard AXIsProcessTrusted() else { return false }
        let pid = r.processIdentifier
        let wins = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        let visible = wins.contains { w in
            (w[kCGWindowOwnerPID as String] as? pid_t) == pid && (w[kCGWindowLayer as String] as? Int) == 0
                && ((w[kCGWindowBounds as String] as? [String: CGFloat])?["Height"] ?? 0) > 150
        }
        guard !visible else { return false }
        let ax = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(ax, 0.3)
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(ax, kAXWindowsAttribute as CFString, &v) == .success,
              let w = (v as? [AXUIElement])?.first(where: { w in
                  var m: CFTypeRef?
                  return AXUIElementCopyAttributeValue(w, kAXMinimizedAttribute as CFString, &m) == .success && (m as? Bool) == true
              }) else { return false }
        AX.focus(window: w, pid: pid)   // 내림 풀기 · 맨 앞으로
        Spaces.bringToFront(r)
        return true
    }

    func quit(_ id: String) { running(id)?.terminate() }

    func remove(_ id: String) {
        guard let (c, i) = locate(id) else { return }
        cats[c].ids.remove(at: i)
        save()
    }

    func move(_ id: String, by delta: Int) {
        guard let (c, i) = locate(id) else { return }
        let j = i + delta
        guard cats[c].ids.indices.contains(j) else { return }
        cats[c].ids.swapAt(i, j)
        save()
    }

    func moveApp(_ id: String, toCategory target: Int) {
        guard let (c, _) = locate(id), c != target else { return }
        moveApp(id, toCategory: target, at: cats[target].ids.count)
    }

    /// 끌어다 놓기: target 카테고리의 index 자리에 넣기 (같은 카테고리면 순서만 바뀜)
    func moveApp(_ id: String, toCategory target: Int, at index: Int) {
        guard let (c, i) = locate(id) else { return }
        var dest = index
        if c == target {
            if dest == i || dest == i + 1 { return }   // 제자리
            if i < dest { dest -= 1 }
        }
        cats[c].ids.remove(at: i)
        cats[target].ids.insert(id, at: min(max(0, dest), cats[target].ids.count))
        save()
    }

    /// 마우스 위치 → 어느 카테고리의 몇 번째 자리인지
    func dropTarget(at p: NSPoint, left: CGFloat, gridW: CGFloat, tile: NSSize, cols: Int) -> DropTarget? {
        if let pill = pillRects.first(where: { $0.rect.insetBy(dx: -3, dy: -3).contains(p) }) {
            return DropTarget(cat: pill.cat, index: cats[pill.cat].ids.count, section: pill.rect.insetBy(dx: -3, dy: -3),
                              caret: NSRect(x: pill.rect.maxX + 2, y: pill.rect.minY, width: 3, height: pill.rect.height))
        }
        guard !sectionYs.isEmpty else { return nil }
        let sec = sectionYs.first { p.y < $0.bottom + sectionGap / 2 } ?? sectionYs.last!
        let count = cats[sec.cat].ids.count
        let stepX = tile.width + gap, stepY = tile.height + gap
        let section = NSRect(x: left - 8, y: sec.top - 2, width: gridW - pad * 2 + 16, height: sec.bottom - sec.top + 6)
        if cols == 1 {
            // 목록 보기: 줄과 줄 사이에 가로선
            let index = min(count, max(0, Int(((p.y - sec.tilesTop) / stepY).rounded())))
            let caret = NSRect(x: left + 4, y: sec.tilesTop + CGFloat(index) * stepY - gap / 2 - 1.5, width: tile.width - 8, height: 3)
            return DropTarget(cat: sec.cat, index: index, section: section, caret: caret)
        }
        let row = max(0, Int((p.y - sec.tilesTop) / stepY))
        let col = min(cols, max(0, Int(((p.x - left) / stepX).rounded())))
        let index = min(count, row * cols + col)
        // 막대 위치: 줄 오른쪽 끝에 놓을 땐 다음 줄 맨 앞 대신 그 줄 끝에 그림
        let atRowEnd = index > 0 && index % cols == 0 && (col == cols || index == count)
        let r = atRowEnd ? (index - 1) / cols : index / cols
        let cIn = atRowEnd ? cols : index % cols
        let caretX = left + CGFloat(cIn) * stepX - gap / 2 - 1.5
        let caret = NSRect(x: caretX, y: sec.tilesTop + CGFloat(r) * stepY + 4, width: 3, height: tile.height - 8)
        return DropTarget(cat: sec.cat, index: index, section: section, caret: caret)
    }

    func add(_ urls: [URL], to c: Int) {
        var skipped: [String] = []
        for u in urls {
            guard let id = Bundle(url: u)?.bundleIdentifier else { skipped.append(u.lastPathComponent); continue }
            if locate(id) == nil { cats[c].ids.append(id) }
        }
        save()
        if !skipped.isEmpty { alert("앱 정보를 읽지 못해 추가하지 못했어요: \(skipped.joined(separator: ", "))") }
    }

    func addApp(to c: Int) {
        let p = NSOpenPanel()
        p.title = "‘\(cats[c].name)’에 넣을 앱 고르기"
        p.allowedContentTypes = [.application]
        p.allowsMultipleSelection = true
        p.directoryURL = URL(fileURLWithPath: "/Applications")
        NSApp.activate(ignoringOtherApps: true)
        guard p.runModal() == .OK else { return }
        add(p.urls, to: c)
    }

    // MARK: 검색

    /// /Applications 등에 설치된 앱 목록 (처음 검색할 때 한 번 읽음)
    func installedApps() -> [(id: String, name: String)] {
        if let installed { return installed }
        let fm = FileManager.default
        let dirs = ["/Applications", "/Applications/Utilities", "/System/Applications",
                    "/System/Applications/Utilities", NSHomeDirectory() + "/Applications"]
        var seen = Set<String>()
        var list: [(String, String)] = []
        for dir in dirs {
            guard let items = try? fm.contentsOfDirectory(atPath: dir) else { continue }
            for item in items where item.hasSuffix(".app") {
                let path = dir + "/" + item
                guard let id = Bundle(path: path)?.bundleIdentifier, !seen.contains(id) else { continue }
                seen.insert(id)
                list.append((id, fm.displayName(atPath: path).replacingOccurrences(of: ".app", with: "")))
            }
        }
        list.sort { $0.1.localizedStandardCompare($1.1) == .orderedAscending }
        installed = list
        return list
    }

    func matches(_ id: String, _ q: String) -> Bool {
        name(id).localizedCaseInsensitiveContains(q) || id.localizedCaseInsensitiveContains(q)
    }

    /// 화면에 보여 줄 묶음들. 검색 중이면 "도구함에서" + "설치된 앱"
    /// 실행 중인 일반 앱 (도구함 자신은 빼고)
    func runningIDs() -> [String] {
        var seen = Set<String>()
        return NSWorkspace.shared.runningApplications.compactMap { a in
            guard a.activationPolicy == .regular, a.processIdentifier != ProcessInfo.processInfo.processIdentifier,
                  let id = a.bundleIdentifier, seen.insert(id).inserted else { return nil }
            return id
        }
    }

    func displaySections() -> [(title: String, cat: Int?, ids: [String])] {
        let q = query.trimmingCharacters(in: .whitespaces)
        if q.isEmpty && tab == 3 {
            // 데스크탑 탭: 데스크탑마다 창이 열려 있는 앱
            guard Spaces.available else { return [("데스크탑 정보를 읽을 수 없어요", nil, [])] }
            desks = Spaces.load()
            let me = ProcessInfo.processInfo.processIdentifier
            return desks.map { dk in
                var seen = Set<String>()
                let ids = dk.pids.compactMap { pid -> String? in
                    guard pid != me, let id = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier, seen.insert(id).inserted else { return nil }
                    return id
                }
                return (dk.label, nil, ids)
            }
        }
        if q.isEmpty && tab == 2 {
            return [("GitHub 앱", nil, devApps.ids)]
        }
        if q.isEmpty && tab == 1 {
            // 실행 중 탭: 도구함 앱 중 켜진 것 + 그 밖에 켜진 앱
            let run = runningIDs()
            let mine = memSorted(allIds.filter { run.contains($0) })
            let others = memSorted(run.filter { locate($0) == nil })
            runOrder = mine + others
            return [("도구함 앱", nil, mine), ("다른 앱", nil, others)]
        }
        if q.isEmpty { return cats.enumerated().map { ($0.element.name, $0.offset, $0.element.ids) } }
        let mine = allIds.filter { matches($0, q) }
        let others = installedApps().filter { locate($0.id) == nil && ($0.name.localizedCaseInsensitiveContains(q) || $0.id.localizedCaseInsensitiveContains(q)) }
            .prefix(40).map(\.id)
        var out: [(String, Int?, [String])] = [("도구함에서", nil, mine)]
        if !others.isEmpty { out.append(("설치된 앱", nil, Array(others))) }
        return out
    }

    /// 도구함에 없는 실행 중 앱: Dock 처럼 [창 · 앱 메뉴] + 도구함에 넣기 + 가리기 · 종료
    func otherRunningMenu(_ id: String) -> NSMenu {
        LiveMenu { [unowned self] m in
            guard let r = running(id) else { return }
            fillAppMenu(m, pid: r.processIdentifier)
            let addTo = NSMenuItem(title: "도구함에 넣기", action: nil, keyEquivalent: "")
            let sub = NSMenu()
            for (c, cat) in cats.enumerated() {
                sub.addItem(Item(cat.name) { [unowned self] in if let u = url(id) { add([u], to: c) } })
            }
            addTo.submenu = sub
            m.addItem(addTo)
            m.addItem(FavBar.menuItem(for: id))
            if let u = url(id) { m.addItem(Item("Finder에서 보기") { NSWorkspace.shared.activateFileViewerSelecting([u]) }) }
            m.addItem(.separator())
            m.addItem(Item(r.isHidden ? "가리기 해제" : "가리기") { if r.isHidden { r.unhide() } else { r.hide() } })
            m.addItem(Item("다시 시작") { [unowned self] in restartApp(r) })
            m.addItem(Item("종료") { r.terminate() })
        }
    }

    func installedTileMenu(_ id: String) -> NSMenu {
        let m = NSMenu()
        m.addItem(Item("실행") { [unowned self] in launch(id) })
        let addTo = NSMenuItem(title: "도구함에 넣기", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        for (c, cat) in cats.enumerated() {
            sub.addItem(Item(cat.name) { [unowned self] in
                if let u = url(id) { add([u], to: c) }
            })
        }
        addTo.submenu = sub
        m.addItem(addTo)
        m.addItem(FavBar.menuItem(for: id))
        if let u = url(id) {
            m.addItem(Item("Finder에서 보기") { NSWorkspace.shared.activateFileViewerSelecting([u]) })
        }
        return m
    }

    // MARK: Dock 앱 가져오기

    /// Dock 에 고정된 앱들의 번들 ID (Dock 순서 그대로)
    func dockAppIDs() -> [String] {
        guard let items = CFPreferencesCopyAppValue("persistent-apps" as CFString, "com.apple.dock" as CFString)
                as? [[String: Any]] else { return [] }
        var result: [String] = []
        for item in items {
            guard let tile = item["tile-data"] as? [String: Any] else { continue }
            var id = tile["bundle-identifier"] as? String
            if id == nil, let file = tile["file-data"] as? [String: Any],
               let str = file["_CFURLString"] as? String, let u = URL(string: str) {
                id = Bundle(url: u)?.bundleIdentifier
            }
            if let id, !result.contains(id) { result.append(id) }
        }
        return result
    }

    /// Dock 앱들을 "Dock" 카테고리에 넣기. 이미 런처에 있는 앱은 건너뜀 (여러 번 눌러도 새로 생긴 것만 추가)
    func importDock() {
        let dock = dockAppIDs()
        guard !dock.isEmpty else { alert("Dock 앱 목록을 읽지 못했어요."); return }
        let c: Int
        if let i = cats.firstIndex(where: { $0.name == "Dock" }) {
            c = i
        } else {
            cats.append(Category(name: "Dock", ids: []))
            c = cats.count - 1
        }
        var added = 0, skipped = 0
        for id in dock {
            if locate(id) != nil { skipped += 1 } else { cats[c].ids.append(id); added += 1 }
        }
        if cats[c].ids.isEmpty && added == 0 { cats.remove(at: c) }
        save()
        alert("Dock 앱 \(added)개를 ‘Dock’ 카테고리에 넣었어요." + (skipped > 0 ? "\n이미 런처에 있던 \(skipped)개는 건너뛰었어요." : ""))
    }

    // MARK: 카테고리 동작

    func newCategory(thenMove id: String? = nil) {
        guard let n = ask("새 카테고리 이름", value: "") else { return }
        cats.append(Category(name: n, ids: []))
        if let id { moveApp(id, toCategory: cats.count - 1) } else { save() }
    }

    func renameCategory(_ c: Int) {
        guard let n = ask("카테고리 이름 바꾸기", value: cats[c].name) else { return }
        if foldedCats.remove(cats[c].name) != nil {   // 접어 둔 상태는 새 이름으로 옮김
            foldedCats.insert(n)
            d.set(Array(foldedCats), forKey: "foldedCats")
        }
        cats[c].name = n
        save()
    }

    /// 끌어다 놓기: from 카테고리를 to 자리(0…개수) 앞으로
    func moveCategory(from: Int, to: Int) {
        guard cats.indices.contains(from) else { return }
        var dest = to
        if dest == from || dest == from + 1 { return }
        if dest > from { dest -= 1 }
        let selName = cats.indices.contains(catTabSel) ? cats[catTabSel].name : nil
        let c = cats.remove(at: from)
        cats.insert(c, at: min(max(0, dest), cats.count))
        if let selName, let i = cats.firstIndex(where: { $0.name == selName }) { catTabSel = i; d.set(i, forKey: "catTabSel") }
        save()
    }

    /// 카테고리를 끌 때 놓일 자리: 왼쪽 목록이면 칸 사이, 펼친 목록이면 제목 줄 사이 가로선
    func categoryDropTarget(at p: NSPoint, left: CGFloat, width: CGFloat) -> DropTarget? {
        let rows: [(cat: Int, rect: NSRect)] = !pillRects.isEmpty
            ? pillRects
            : sectionYs.map { ($0.cat, NSRect(x: left, y: $0.top, width: width, height: $0.bottom - $0.top)) }
        guard !rows.isEmpty else { return nil }
        let k = rows.firstIndex { p.y < $0.rect.midY } ?? rows.count
        let index = k < rows.count ? rows[k].cat : cats.count
        let y = k < rows.count ? rows[k].rect.minY - 2 : rows[rows.count - 1].rect.maxY + 1
        let r = rows[min(k, rows.count - 1)].rect
        return DropTarget(cat: index, index: index, section: .zero,
                          caret: NSRect(x: r.minX + 4, y: y - 1, width: r.width - 8, height: 3))
    }

    func moveCategory(_ c: Int, by delta: Int) {
        let j = c + delta
        guard cats.indices.contains(j) else { return }
        cats.swapAt(c, j)
        save()
    }

    func deleteCategory(_ c: Int) {
        guard cats.count > 1 else { alert("카테고리는 최소 하나는 있어야 해요."); return }
        let dest = c == 0 ? 1 : c - 1
        if !cats[c].ids.isEmpty {
            let a = NSAlert()
            a.messageText = "‘\(cats[c].name)’ 카테고리를 삭제할까요?"
            a.informativeText = "안에 있는 앱 \(cats[c].ids.count)개는 ‘\(cats[dest].name)’로 옮겨져요. 앱 자체는 지워지지 않아요."
            a.addButton(withTitle: "삭제")
            a.addButton(withTitle: "취소")
            guard a.runModal() == .alertFirstButtonReturn else { return }
        }
        cats[dest].ids.append(contentsOf: cats[c].ids)
        cats.remove(at: c)
        save()
    }

    func categoryMenu(_ c: Int) -> NSMenu {
        let m = NSMenu()
        m.autoenablesItems = false
        m.addItem(Item("여기에 앱 추가…") { [unowned self] in addApp(to: c) })
        m.addItem(Item("이름 바꾸기…") { [unowned self] in renameCategory(c) })
        m.addItem(.separator())
        let up = Item("위로 옮기기") { [unowned self] in moveCategory(c, by: -1) }
        up.isEnabled = c > 0
        m.addItem(up)
        let down = Item("아래로 옮기기") { [unowned self] in moveCategory(c, by: 1) }
        down.isEnabled = c < cats.count - 1
        m.addItem(down)
        m.addItem(.separator())
        let del = Item("카테고리 삭제…") { [unowned self] in deleteCategory(c) }
        del.isEnabled = cats.count > 1
        m.addItem(del)
        return m
    }

    // MARK: 저장 · 알림

    func save() {
        if let data = try? JSONEncoder().encode(cats) { d.set(data, forKey: "categories") }
        d.set(cols, forKey: "cols")
        d.set(rows, forKey: "rows")
        d.set(Double(iconSize), forKey: "iconSize")
        refresh()
    }

    func alert(_ msg: String) {
        let a = NSAlert()
        a.messageText = msg
        a.runModal()
    }

    func ask(_ title: String, value: String) -> String? {
        let a = NSAlert()
        a.messageText = title
        let f = NSTextField(frame: NSRect(x: 0, y: 0, width: 220, height: 24))
        f.stringValue = value
        f.placeholderString = "예: 업무, 개인, 개발"
        a.accessoryView = f
        a.addButton(withTitle: "확인")
        a.addButton(withTitle: "취소")
        a.window.initialFirstResponder = f
        NSApp.activate(ignoringOtherApps: true)
        guard a.runModal() == .alertFirstButtonReturn else { return nil }
        let t = f.stringValue.trimmingCharacters(in: .whitespaces)
        return t.isEmpty ? nil : t
    }

    // MARK: 로그인 시 자동 실행

    var loginEnabled: Bool { SMAppService.mainApp.status == .enabled }

    func toggleLogin() {
        do {
            if loginEnabled { try SMAppService.mainApp.unregister() } else { try SMAppService.mainApp.register() }
        } catch {
            alert("로그인 항목을 바꾸지 못했어요: \(error.localizedDescription)\n시스템 설정 → 일반 → 로그인 항목에서 직접 추가할 수 있어요.")
        }
        refresh()
    }

    // MARK: 메인 창 그리기

    /// 앱 아이콘 우클릭: Dock 처럼 [열린 창들 · 새 창 · 앱 메뉴] + [도구함 정리] + [가리기 · 종료]
    func tileMenu(_ id: String) -> NSMenu {
        LiveMenu { [unowned self] m in
            let r = running(id)
            if let r { fillAppMenu(m, pid: r.processIdentifier) }
            else { m.addItem(Item("열기") { [unowned self] in launch(id) }); m.addItem(.separator()) }

            let tools = NSMenuItem(title: "도구함", action: nil, keyEquivalent: "")
            tools.submenu = launcherMenu(id)
            m.addItem(tools)
            m.addItem(FavBar.menuItem(for: id))
            if let u = url(id) {
                m.addItem(Item("Finder에서 보기") { NSWorkspace.shared.activateFileViewerSelecting([u]) })
            }
            if let r {
                m.addItem(.separator())
                    m.addItem(Item(r.isHidden ? "가리기 해제" : "가리기") { if r.isHidden { r.unhide() } else { r.hide() } })
                m.addItem(Item("다시 시작") { [unowned self] in restartApp(r) })
                m.addItem(Item("종료") { r.terminate() })
            }
        }
    }

    /// 도구함 안에서의 정리 (카테고리 · 순서 · 빼기)
    func launcherMenu(_ id: String) -> NSMenu {
        let m = NSMenu()
        m.autoenablesItems = false
        let moveTo = NSMenuItem(title: "카테고리 옮기기", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        let here = locate(id)?.0
        for (c, cat) in cats.enumerated() {
            let i = Item(cat.name) { [unowned self] in moveApp(id, toCategory: c) }
            i.state = c == here ? .on : .off
            sub.addItem(i)
        }
        sub.addItem(.separator())
        sub.addItem(Item("새 카테고리…") { [unowned self] in newCategory(thenMove: id) })
        moveTo.submenu = sub
        m.addItem(moveTo)
        m.addItem(Item("앞으로 옮기기") { [unowned self] in move(id, by: -1) })
        m.addItem(Item("뒤로 옮기기") { [unowned self] in move(id, by: 1) })
        m.addItem(.separator())
        m.addItem(Item("런처에서 빼기") { [unowned self] in remove(id) })
        return m
    }

    /// 도구함 창(앱 찾기 · 앱 목록)은 없앰 — 늘 숨김. 플레이어 창 · ☰ 판 · 데스크탑 막대가 대신 (1.10~)
    var launcherHidden: Bool {
        get { true }
        set { refresh() }
    }
    func refresh() {
        defer { if launcherHidden, window.isVisible { window.orderOut(nil) } }
        Tile.hideRunDot = tab == 1 && query.trimmingCharacters(in: .whitespaces).isEmpty
        applyAutoScale()
        // 위젯에선 아래 버튼 줄을 숨기고(빼기 편집 중일 때만 보임) 우클릭 메뉴로 대신함
        let searching = !query.trimmingCharacters(in: .whitespaces).isEmpty
        // 전체 접기: 검색 중이 아니면 앱 목록과 아래 버튼 줄을 숨겨 검색 줄 + 플레이어만
        let allFolded = listCollapsed && !searching && !editing
        let showBar = (!widget || editing) && !allFolded
        let bottom = showBar ? barH : 0
        // 모두 접기 = 탭 모드: 왼쪽에 카테고리 세로 목록, 오른쪽에 고른 카테고리 앱
        let tabMode = catTabMode && query.trimmingCharacters(in: .whitespaces).isEmpty && !allFolded && (tab != 0 || cats.count > 1)
        // 왼쪽 목록 폭은 탭과 상관없이 같게 (탭을 바꿔도 창이 흔들리지 않게)
        let sideNames = cats.map(\.name) + ["도구함 앱", "다른 앱", "GitHub 앱", "데스크탑 10 (지금)"]
        let sbW: CGFloat = tabMode ? min(narrowUI ? 96 : compactUI ? 124 : 150, max(narrowUI ? 76 : 84, sideNames.map { name -> CGFloat in
            let l = NSTextField(labelWithString: name)
            l.font = .systemFont(ofSize: 13 * min(Tile.fontScale, 1.2), weight: .semibold)
            l.sizeToFit()
            return ceil(l.frame.width) + 44
        }.max() ?? 84)) : 0
        let side: CGFloat = tabMode ? sbW + 12 : 0
        // 좁은 창: 왼쪽 목록이 있으면 2칸, 없으면 3칸
        // 테두리로 폭을 정했으면 그 폭에 들어가는 만큼 칸 수
        let minW: CGFloat = narrowUI ? 276 : compactUI ? 380 : 440
        let tileW0 = Tile.size(icon: iconSize).width
        let cols: Int = {
            if let u = userWidth { return max(1, Int((u - side - pad * 2 + gap) / (tileW0 + gap))) }
            return narrowUI ? (tabMode ? 2 : 3) : self.cols
        }()
        let gridTile = Tile.size(icon: iconSize)
        let gridW = pad * 2 + CGFloat(cols) * gridTile.width + CGFloat(cols - 1) * gap
        // 목록 보기: 폭은 격자와 같게, 한 열로 한 줄씩
        let tile = listMode ? NSSize(width: gridW - pad * 2, height: Tile.rowHeight(icon: iconSize)) : gridTile
        let lc = listMode ? 1 : cols
        // 폭은 접든 펴든 같게 (접으면 높이만 줄어듦). 위쪽 줄 버튼들이 들어갈 최소 폭은 보장
        // 탭 줄(탭 + 아이콘 버튼들)이 늘 다 들어가는 폭은 보장 (좁으면 버튼이 사라져 되돌릴 수 없었음)
        let w = max(gridW + side, userWidth.map { max(Self.minWidth, $0) } ?? minW)
        // 폭이 좁으면 좁은 배치 (플레이어 두 줄 · 탭 이름 짧게)
        let narrowNow = w < 340 || (userWidth == nil && narrowUI)   // 테두리로 폭을 정했으면 폭만 보고
        PlayerBar.narrow = narrowNow
        let left = (w - gridW - side) / 2 + pad
        let tilesLeft = left + side
        let rowRight = tilesLeft + gridW - pad * 2
        var sections = allFolded ? [] : displaySections()
        let runningTab = (tab == 1 || tab == 2 || tab == 3) && !searching
        let devTab = tab == 2 && !searching
        // 탭 모드: 왼쪽 목록에서 고른 묶음 하나만, 제목 줄 없이
        let allSections = sections
        sideCount = allSections.count
        if tabMode, !allSections.isEmpty {
            if curSel < 0 || curSel >= allSections.count { curSel = 0 }
            sections = [allSections[curSel]]
        }
        let showHeaders = !tabMode && (searching || runningTab || cats.count > 1)
        pillRects = []
        visibleTiles = []

        // 1) 카테고리마다: 제목 줄 → 열 × 행 격자(앱이 많으면 행이 늘어남)
        var views: [NSView] = []
        sectionYs = []
        var y = pad
        // 위쪽 탭 줄은 스크롤 밖 고정 영역에 (목록을 내려도 그대로)
        var headerViews: [NSView] = []
        var hdrH: CGFloat = 0
        // 앱 목록 접기: 화면 끝 접기 손잡이와 같은 어두운 알약 모양을 목록 칸 위쪽 가운데에
        if !searching {
            let pill = FoldPill(folded: allFolded) { [unowned self] in
                listCollapsed.toggle()
                d.set(listCollapsed, forKey: "listCollapsed")
                refresh()
            }
            pill.frame = NSRect(x: (w - 44) / 2, y: y, width: 44, height: 14)
            headerViews.append(pill)
            y += 14 + 6
        }
        // 탭: [전체 | 실행 중 N]
        if !allFolded && !searching {
            let ups = devApps.updateCount
            let labels = narrowNow ? ["전체", "실행 \(runningIDs().count)", ups > 0 ? "개발 ●\(ups)" : "개발", "데스크"]
                                  : ["전체", "실행 중 \(runningIDs().count)", ups > 0 ? "개발자 앱 ●\(ups)" : "개발자 앱", "데스크탑"]
            let seg = NSSegmentedControl(labels: labels, trackingMode: .selectOne,
                                         target: self, action: #selector(tabChanged(_:)))
            seg.selectedSegment = tab
            seg.controlSize = .small
            seg.sizeToFit()
            // 탭 줄은 앱 격자 폭이 아니라 창 전체 폭을 씀
            let hdrLeft: CGFloat = 12, hdrRight = w - 12
            seg.setFrameOrigin(NSPoint(x: hdrLeft, y: y))
            headerViews.append(seg)
            // 오른쪽 끝에서부터 같은 모양의 아이콘 버튼: [탭별 버튼…] [접기/펼치기] [⊞/☰]
            var bx = hdrRight
            func iconButton(_ symbol: String, _ tip: String, tint: NSColor? = nil, _ action: @escaping () -> Void) {
                let b = ActionButton(title: "", symbol: symbol) { _ in action() }
                b.isBordered = false
                b.symbolConfiguration = .init(pointSize: 12, weight: .semibold)
                b.contentTintColor = tint ?? .secondaryLabelColor
                b.toolTip = tip
                b.frame = NSRect(x: bx - 22, y: y + (seg.frame.height - 22) / 2, width: 22, height: 22)
                guard b.frame.minX >= seg.frame.maxX + 4 else { return }
                headerViews.append(b)
                bx -= 26
            }
            iconButton(listMode ? "square.grid.2x2" : "list.bullet", listMode ? "아이콘 격자로 보기" : "세로 목록으로 보기") { [unowned self] in
                listMode.toggle()
                d.set(listMode, forKey: "listMode")
                refresh()
            }
            if tab != 0 || cats.count > 1 {
                // 같은 사이드바 아이콘, 켜져 있으면 파란색 (모양이 바뀌면 다른 버튼으로 착각하기 쉬워서)
                iconButton("sidebar.left",
                           catTabMode ? "왼쪽 목록 켜짐 — 누르면 끄고 모두 펼쳐 보기" : "왼쪽 목록으로 보기 (하나씩 골라 보기)",
                           tint: catTabMode ? .launcherAccent : nil) { [unowned self] in
                    catTabMode.toggle()
                    d.set(catTabMode, forKey: "catTabMode")
                    refresh()
                }
            }
            if tab == 1 {
                iconButton("power", "모두 종료 (도구함 · Finder 제외)") { BulkWindows.confirmAndRun(.quit) }
                iconButton("checklist", "골라서 종료…") { QuitPicker.shared.show() }
            }
            if tab == 2 {
                iconButton("arrow.clockwise", "새로 고침") { [unowned self] in devApps.load(force: true) }
                if ups > 0 {
                    iconButton("arrow.down.circle.fill", "모두 업데이트 (\(ups)개)", tint: .systemOrange) { [unowned self] in
                        // 도구함 자신은 맨 마지막에 (다시 시작되므로)
                        let me = Bundle.main.bundleIdentifier
                        devApps.ids.filter { devApps.hasUpdate($0) && $0 != me }.forEach { devApps.install($0) }
                        if let me, devApps.hasUpdate(me) { devApps.install(me) }
                    }
                }
            }
            y += seg.frame.height + 8
            if tabMode {
                // 위는 '보기 종류', 아래는 '카테고리' — 얇은 선과 여백으로 나눔
                let sep = NSBox(frame: NSRect(x: hdrLeft, y: y, width: hdrRight - hdrLeft, height: 1))
                sep.boxType = .separator
                sep.alphaValue = 0.6
                headerViews.append(sep)
                y += 9
            }
        }
        if !headerViews.isEmpty {
            hdrH = y
            y = 6       // 아래 스크롤 영역은 처음부터
        }
        // 왼쪽 세로 목록도 스크롤 밖 고정 영역에
        var sideViews: [NSView] = []
        var sidebarBottom: CGFloat = 0
        var sidebarTop: CGFloat = 0
        var sideCatcher: ScrollCatcher?
        if tabMode {
            // 왼쪽 세로 카테고리 목록 (스크롤로 위아래 이동, 앱을 끌어다 놓으면 그 카테고리로)
            let rowH = CategoryTab.height + 2
            let catcher = ScrollCatcher(frame: NSRect(x: left, y: y, width: sbW, height: CGFloat(allSections.count) * rowH))
            sideCatcher = catcher
            sidebarTop = y
            catcher.onScroll = { [unowned self] e in tabScroll(e) }
            sideViews.append(catcher)
            for (k, sec) in allSections.enumerated() {
                let t = CategoryTab(title: sec.title, count: sec.ids.count, selected: k == curSel,
                                    menu: sec.cat.map { categoryMenu($0) }, fontScale: Tile.fontScale, sidebarWidth: sbW)
                t.setFrameOrigin(NSPoint(x: left, y: y + CGFloat(k) * rowH))
                t.onClick = { [unowned self] in
                    curSel = k
                    refresh()
                }
                t.onScroll = { [unowned self] e in tabScroll(e) }
                t.dragCat = sec.cat
                t.toolTip = sec.cat != nil ? "누르면 ‘\(sec.title)’ 보기 · 끌어서 순서 바꾸기 · 스크롤로 위아래 이동 · 앱을 끌어다 놓으면 이 카테고리로"
                                           : "누르면 ‘\(sec.title)’ 보기 · 스크롤로 위아래 이동"
                sideViews.append(t)
                if let c = sec.cat { pillRects.append((c, t.frame)) }
                else if tab == 3 { pillRects.append((k, t.frame)) }   // 데스크탑: 앱을 끌어다 놓으면 그 데스크탑으로
            }
            sidebarBottom = y + CGFloat(allSections.count) * rowH
            // 목록과 앱 사이 세로 구분선
            let vline = NSBox(frame: NSRect(x: left + sbW + 5, y: y, width: 1, height: sidebarBottom - y))
            vline.boxType = .separator
            vline.alphaValue = 0.6
            sideViews.append(vline)
        }
        for sec in sections {
            let top = y
            if showHeaders {
                let hm = sec.cat.map { categoryMenu($0) } ?? NSMenu()
                let hv = HeaderView(frame: NSRect(x: 0, y: y, width: w, height: headerH),
                                    title: sec.title, count: sec.ids.count,
                                    menu: hm, lineStart: left)
                hv.dragCat = sec.cat
                if sec.cat != nil { hv.toolTip = "끌어서 카테고리 순서 바꾸기 · 우클릭: 이름 바꾸기 · 순서 · 삭제 · 여기에 앱 추가" }
                views.append(hv)
                y += headerH
            }
            let tilesTop = y
            let minRows = (searching || runningTab) ? 1 : rows
            let catRows = max(listMode ? 1 : minRows, Int(ceil(Double(sec.ids.count) / Double(lc))))
            for (i, id) in sec.ids.enumerated() {
                let mine = locate(id) != nil
                let t = Tile(name: name(id), icon: icon(id), iconSize: iconSize,
                             running: running(id) != nil, found: url(id) != nil,
                             editing: editing && mine && !devTab,
                             menu: devTab ? devTileMenu(id) : (mine ? tileMenu(id) : (running(id) != nil ? otherRunningMenu(id) : installedTileMenu(id))),
                             onRemove: { [unowned self] in remove(id) },
                             badge: devTab ? devApps.badge(id) : nil,
                             listWidth: listMode ? tile.width : nil)
                if let r = running(id) { t.trackMemory(pid: r.processIdentifier) }
                // 실행 중 탭: 마우스를 올리면 개별 종료 버튼
                if (tab == 1 || tab == 3) && !searching, let r = running(id), r.processIdentifier != ProcessInfo.processInfo.processIdentifier {
                    t.addQuitButton { [unowned self] force in
                        if confirmQuit {
                            let a = NSAlert()
                            a.messageText = "‘\(r.localizedName ?? "앱")’을(를) \(force ? "강제 종료" : "종료")할까요?"
                            a.informativeText = force ? "저장하지 않은 내용은 사라져요." : "저장 안 한 문서가 있으면 그 앱이 저장할지 물어봐요."
                            a.addButton(withTitle: force ? "강제 종료" : "종료")
                            a.addButton(withTitle: "취소")
                            let sup = NSButton(checkboxWithTitle: "다음부터 묻지 않기", target: nil, action: nil)
                            a.accessoryView = sup
                            NSApp.activate(ignoringOtherApps: true)
                            guard a.runModal() == .alertFirstButtonReturn else { return }
                            if sup.state == .on { setConfirmQuit(false) }
                        }
                        if force { r.forceTerminate() } else { r.terminate() }
                    }
                }
                if devTab, let a = devApps.app(id) {
                    let have = devApps.installedVersion(id).map { "설치된 버전 \($0)" } ?? "아직 안 받음"
                    let new = devApps.latest[id].map { " · 최신 \($0)" } ?? ""
                    t.toolTip = "\(a.name) — \(a.summary ?? a.repo)\n\(have)\(new)"
                }
                // GridView 는 위→아래 좌표라 칸의 위쪽 모서리 기준으로 놓음
                t.setFrameOrigin(NSPoint(x: tilesLeft + CGFloat(i % lc) * (tile.width + gap),
                                         y: y + CGFloat(i / lc) * (tile.height + gap)))
                t.onClick = { [unowned self] in
                    // 개발자 앱 탭에서 아직 안 받은 앱은 누르면 받기
                    if devTab && url(id) == nil { devApps.install(id) } else { launch(id) }
                }
                t.appID = ((mine || tab == 3) && !searching) ? id : ""   // 검색 결과에선 끌어 옮기기 안 함 (데스크탑 탭은 데스크탑 옮기기용)
                t.onHoverIn = { [unowned self] in setFocus(id) }
                t.focused = id == focusedID
                visibleTiles.append((id, t))
                views.append(t)
            }
            if sec.ids.isEmpty {
                let hint = NSTextField(labelWithString: searching ? "‘\(query)’와 맞는 앱이 없어요" : (devTab ? "목록이 비어 있어요 — 새로 고침을 눌러 보세요" : (runningTab ? (tab == 3 ? "이 데스크탑에는 열린 창이 없어요" : "실행 중인 \(sec.title)이 없어요") : "비어 있음 — 다른 카테고리의 앱을 여기로 끌어다 놓으세요")))
                hint.font = .systemFont(ofSize: 11)
                hint.textColor = .tertiaryLabelColor
                hint.frame = NSRect(x: tilesLeft, y: y + tile.height / 2 - 8, width: gridW - pad * 2, height: 16)
                hint.lineBreakMode = .byTruncatingTail
                views.append(hint)
            }
            y += CGFloat(catRows) * tile.height + CGFloat(catRows - 1) * gap
            if let c = sec.cat { sectionYs.append((c, top, tilesTop, y)) }
            y += sectionGap
        }
        if tabMode { y = max(y, sidebarBottom + sectionGap) }   // 사이드바가 앱보다 길면 그만큼
        let docH = allFolded ? 0 : y - sectionGap + pad

        // 2) 창 높이: 전부 보이게 하되 화면보다 크면 스크롤
        let screenH = (window.screen ?? NSScreen.main)?.visibleFrame.height ?? 800
        // 플레이어 + 그 아래 가사 줄
        // 플레이어 · 가사 줄 중 떼어 낸 건 원래 창에서 빠짐
        let pH = showPlayer && !playerDetached ? playerH : 0
        let lh = showPlayer && !lyricsDetached ? lyrics.stripHeight : 0
        let ph = pH + lh
        // 목록 높이: 내용에 맞추되 화면을 넘지 않게
        let maxViewH = screenH - bottom - topH - ph - gripH - hdrH - 80
        // 아래 손잡이로 정한 높이가 있으면 그대로 (내용보다 길면 아래가 비고, 카테고리를 바꿔도 창 크기가 유지됨)
        var viewH = min(docH, maxViewH)
        if let u = userListH, docH > 0 { viewH = min(maxViewH, max(40, u)) }
        // 왼쪽 목록이 잘리지 않을 만큼은 높게
        if tabMode { viewH = max(viewH, min(maxViewH, sidebarBottom + 6)) }
        lastViewH = viewH
        lastDocH = maxViewH
        let grip = allFolded ? 0 : gripH
        let h = viewH + bottom + topH + ph + grip + hdrH

        let grid = GridView(frame: NSRect(x: 0, y: 0, width: w, height: max(docH, viewH)))
        // 고정 영역들: 위 탭 줄, 왼쪽 세로 목록
        let headerBar = DragArea(frame: NSRect(x: 0, y: 0, width: w, height: hdrH))
        headerBar.flippedLayout = true
        headerBar.isLocked = { [unowned self] in locked }
        headerViews.forEach(headerBar.addSubview)
        if widget { headerBar.menu = backgroundMenu() }
        let sidePane = GridView(frame: NSRect(x: 0, y: 0, width: max(0, tilesLeft - 4), height: viewH))
        if tabMode {
            // 스크롤로 카테고리 넘기기: 왼쪽 칸 전체
            sideCatcher?.frame = NSRect(x: 0, y: sidebarTop, width: sidePane.frame.width, height: viewH - sidebarTop)
            sideViews.forEach(sidePane.addSubview)
            sidePane.onScrollFirst = { [unowned self] e in tabScroll(e); return true }
            // 왼쪽 목록 위에 놓기: 앱은 그 카테고리로, 카테고리는 순서 바꾸기
            sidePane.target = { [unowned self] p in
                if tab == 3 {
                    guard let pill = pillRects.first(where: { $0.rect.insetBy(dx: -3, dy: -3).contains(p) }) else { return nil }
                    return DropTarget(cat: pill.cat, index: 0, section: pill.rect.insetBy(dx: -3, dy: -3), caret: .zero)
                }
                return pillRects.contains { $0.rect.insetBy(dx: -3, dy: -3).contains(p) }
                    ? dropTarget(at: p, left: tilesLeft, gridW: gridW, tile: tile, cols: lc) : nil
            }
            sidePane.onDropApps = { [unowned self] urls, t in add(urls, to: t.cat) }
            sidePane.onMoveApp = { [unowned self] id, t in
                if tab == 3 { moveToDesk(id, t.cat) } else { moveApp(id, toCategory: t.cat, at: t.index) }
            }
            sidePane.categoryTarget = { [unowned self] p in categoryDropTarget(at: p, left: left, width: sbW) }
            sidePane.onMoveCategory = { [unowned self] from, to in moveCategory(from: from, to: to) }
        }
        lastTabMode = tabMode
        if let edge = pendingFocusEdge {
            pendingFocusEdge = nil
            let pick = edge == .first ? visibleTiles.first : visibleTiles.last
            focusedID = pick?.id
            for (tid, t) in visibleTiles { t.focused = tid == focusedID }
        }
        // 앱 영역에서 스크롤하면 강조(포커스)가 앱을 한 칸씩 옮겨 감 (필요하면 목록도 따라 스크롤)
        grid.onScrollFirst = { [unowned self] e in
            // 빈 카테고리에서는 그냥 카테고리를 넘김 (끝까지 스크롤 옵션이 켜져 있을 때)
            if visibleTiles.isEmpty {
                guard lastTabMode, scrollCrossesCategory else { return false }
                tabScroll(e)
                return true
            }
            // 앱 하나씩 훑기는 옵션 (기본 끔): 끄면 목록이 그냥 부드럽게 스크롤됨
            guard scrollFocusApps else { return false }
            focusScroll(e)
            return true
        }
        grid.target = { [unowned self] p in dropTarget(at: p, left: tilesLeft, gridW: gridW, tile: tile, cols: lc) }
        grid.onDropApps = { [unowned self] urls, t in add(urls, to: t.cat) }
        grid.onMoveApp = { [unowned self] id, t in moveApp(id, toCategory: t.cat, at: t.index) }
        if !tabMode { grid.categoryTarget = { [unowned self] p in categoryDropTarget(at: p, left: left, width: rowRight - left) } }
        grid.onMoveCategory = { [unowned self] from, to in moveCategory(from: from, to: to) }
        views.forEach(grid.addSubview)
        if widget { grid.menu = backgroundMenu() }

        let scroll = NSScrollView(frame: NSRect(x: 0, y: bottom + grip, width: w, height: viewH))
        scroll.documentView = grid
        scroll.hasVerticalScroller = docH > viewH
        scroll.drawsBackground = false
        scroll.borderType = .noBorder

        // 3) 아래쪽 버튼 줄
        let add = ActionButton(title: "추가", symbol: "plus") { [unowned self] b in
            let m = NSMenu()
            if cats.count == 1 {
                m.addItem(Item("앱 고르기…") { [unowned self] in addApp(to: 0) })
            } else {
                m.addItem(headerItem("어느 카테고리에 넣을까요?"))
                for (c, cat) in cats.enumerated() { m.addItem(Item(cat.name) { [unowned self] in addApp(to: c) }) }
            }
            m.addItem(.separator())
            m.addItem(Item("Dock 앱 가져오기") { [unowned self] in importDock() })
            popUp(m, under: b)
        }
        let edit = ActionButton(title: editing ? "완료" : "빼기", symbol: editing ? "checkmark" : "minus") { [unowned self] _ in
            editing.toggle()
            refresh()
        }
        if editing { edit.keyEquivalent = "\r" }
        let catBtn = ActionButton(title: "카테고리", symbol: "folder") { [unowned self] b in
            popUp(categoriesMenu(), under: b)
        }
        let gear = ActionButton(title: "", symbol: "gearshape") { [unowned self] _ in openSettings() }
        gear.toolTip = "열 · 행 · 아이콘 크기 설정 (⌘,)"
        let widgetBtn = ActionButton(title: widget ? "창으로" : "위젯", symbol: widget ? "macwindow" : "rectangle.on.rectangle") { [unowned self] _ in
            setWidget(!widget)
        }
        widgetBtn.toolTip = widget ? "일반 창으로 돌아가기" : "바탕화면 위젯으로 바꾸기 (⌘⇧W)"
        let total = allIds.count
        let info = NSTextField(labelWithString: editing ? "⊖ 를 눌러 빼기"
                               : "\(total)개" + (showHeaders ? " · \(cats.count)카테고리" : ""))
        info.textColor = .secondaryLabelColor
        info.font = .systemFont(ofSize: 11)
        info.sizeToFit()

        let bar = NSView(frame: NSRect(x: 0, y: grip, width: w, height: barH))
        let line = NSBox(frame: NSRect(x: 0, y: barH - 1, width: w, height: 1))
        line.boxType = .separator
        bar.addSubview(line)
        var x: CGFloat = 10
        for b in [add, edit, catBtn] {
            b.setFrameOrigin(NSPoint(x: x, y: (barH - b.frame.height) / 2))
            bar.addSubview(b)
            x += b.frame.width + 6
        }
        gear.setFrameOrigin(NSPoint(x: w - gear.frame.width - 10, y: (barH - gear.frame.height) / 2))
        bar.addSubview(gear)
        widgetBtn.setFrameOrigin(NSPoint(x: gear.frame.minX - widgetBtn.frame.width - 4, y: (barH - widgetBtn.frame.height) / 2))
        bar.addSubview(widgetBtn)
        info.setFrameOrigin(NSPoint(x: widgetBtn.frame.minX - info.frame.width - 8, y: (barH - info.frame.height) / 2))
        if info.frame.minX > x { bar.addSubview(info) }

        // 바깥 틀(위젯 카드/일반 창 배경)과 위쪽 검색 줄은 한 번만 만들고, 아이콘 영역만 갈아 끼움
        let content: NSView
        if let r = root {
            content = r
        } else if widget {
            // 위젯 카드: 뒤 배경이 비치는 반투명 + 둥근 모서리
            let fx = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: w, height: h))
            fx.material = .hudWindow
            fx.blendingMode = .behindWindow
            fx.state = .active
            fx.maskImage = roundedMask(Theme.cardRadius)
            content = fx
        } else {
            content = NSView(frame: NSRect(x: 0, y: 0, width: w, height: h))
        }
        if widget { content.menu = backgroundMenu() }
        content.subviews.filter { $0 !== topBar }.forEach { $0.removeFromSuperview() }

        // 창 크기를 먼저 맞춘 뒤 내용을 배치. 창 위쪽 위치는 그대로 유지
        let topEdge = window.frame.maxY
        var f = window.frameRect(forContentRect: NSRect(x: 0, y: 0, width: w, height: h))
        f.origin = NSPoint(x: window.frame.minX, y: topEdge - f.height)
        window.setFrame(f, display: false)
        if root == nil {
            window.contentView = content
            content.addSubview(topBar)
            root = content
        }
        content.frame = NSRect(x: 0, y: 0, width: w, height: h)
        window.appearance = Theme.appearance
        Theme.attach(to: content, corner: Theme.cardRadius, sticker: true)
        content.addSubview(scroll)
        if hdrH > 0 {
            headerBar.setFrameOrigin(NSPoint(x: 0, y: bottom + grip + viewH))
            content.addSubview(headerBar)
        }
        if tabMode {
            sidePane.setFrameOrigin(NSPoint(x: 0, y: bottom + grip))
            content.addSubview(sidePane)
        }
        if showBar { content.addSubview(bar) }
        // 맨 아래 손잡이 (목록을 접었을 땐 숨김)
        // 왼쪽 · 오른쪽 테두리로 폭 조절 (위젯 카드일 때)
        if widget {
            // 변 두께 · 모서리 크기. 창 모서리가 둥글게(20) 깎여 투명한 곳은 클릭이 뒤로 빠지므로
            // 모서리 칸을 둥근 선 안쪽까지 넉넉히
            let e: CGFloat = 6, c = Self.cornerGrab
            let canH = grip > 0
            for r in frameResizers {
                let s = r.edges
                if !canH && (s.contains(.top) || s.contains(.bottom)) && !(s.contains(.left) || s.contains(.right)) { r.removeFromSuperview(); continue }
                // 목록을 접어 둔 때도 모서리는 남김 (그땐 폭만 바뀜)
                switch s {
                case [.left]: r.frame = NSRect(x: 0, y: c, width: e, height: h - 2 * c)
                case [.right]: r.frame = NSRect(x: w - e, y: c, width: e, height: h - 2 * c)
                case [.top]: r.frame = NSRect(x: c, y: h - 4, width: w - 2 * c, height: 4)
                case [.top, .left]: r.frame = NSRect(x: 0, y: h - c, width: c, height: c)
                case [.top, .right]: r.frame = NSRect(x: w - c, y: h - c, width: c, height: c)
                case [.bottom, .left]: r.frame = NSRect(x: 0, y: 0, width: c, height: c)
                default: r.frame = NSRect(x: w - c, y: 0, width: c, height: c)
                }
                content.addSubview(r)
            }
        }
        if grip > 0 {
            // 양 끝은 모서리(대각선) 칸 자리로 비워 둠 (겹치면 아래 손잡이가 커서를 위아래로 덮어써서 모서리가 안 잡힌 것처럼 보였음)
            let c = widget ? Self.cornerGrab : 0
            resizeHandle.frame = NSRect(x: c, y: 0, width: w - 2 * c, height: grip)
            content.addSubview(resizeHandle)
            resizeHandle.needsDisplay = true
        }
        if pH > 0 {
            playerBar.frame = NSRect(x: 0, y: h - topH - pH, width: w, height: pH)
            content.addSubview(playerBar)
            playerBar.needsLayout = true
        }
        if lh > 0 {
            lyrics.stripView.frame = NSRect(x: 0, y: h - topH - ph, width: w, height: lh)
            content.addSubview(lyrics.stripView)
        }
        // 떼어 낸 창
        // 떼어 낸 음악 창: 위에 플레이어, 아래에 가사 줄
        if showPlayer && playerDetached && !playerHidden {
            // 테두리로 정한 폭이 있으면 그 폭, 좁으면 플레이어 두 줄
            var dw = detachedWidth.map { max(Self.minWidth, $0) } ?? max(300, w)
            let big = BigPlayerView.enabled
            if big { dw = max(dw, BigPlayerView.minWidth) }   // 크게 보기: 앨범 · 목록이 나란히 들어갈 폭
            // 작게 보기는 두 줄 (위: 사진 · 제목 · 재생기 단추 / 아래: 재생 단추) — 한 줄이면 제목이 많이 잘렸음
            PlayerBar.narrow = !big || dw < 340
            if !big { bigPlayer.removeFromSuperview() }
            // 크게 보기면 가사 줄은 안 씀 (가사 탭이 따로 있음) — 전에 붙어 있던 걸 떼어 냄 (겹쳐 보였음)
            else if let sv = lyrics.stripView.superview, sv === playerPanel?.contentView { lyrics.stripView.removeFromSuperview() }
            showDetached(.player, view: playerBar, width: dw, height: playerH,
                         below: big ? (bigPlayer, BigPlayerView.userHeight) : (lyrics.stripView, lyrics.stripHeight))
            bigPlayer.needsLayout = true
        } else { playerPanel?.orderOut(nil); bigPlayer.removeFromSuperview() }
        syncMusicItem()

        lyricsPanel?.orderOut(nil)

        // 테두리 폭 조절 띠는 맨 위에 (플레이어 · 목록에 가려지지 않게)
        for r in frameResizers where r.superview != nil { r.removeFromSuperview(); content.addSubview(r) }
        if widget {
            Theme.chrome(content, radius: Theme.cardRadius)
            hoverRaise(content)
        }
        // 위쪽 줄: [🔍 앱 찾기 ........] [Finder]
        topBar.frame = NSRect(x: 0, y: h - topH, width: w, height: topH)
        // 위젯: 맨 위 손잡이
        if widget {
            if dragHandle.superview !== topBar { topBar.addSubview(dragHandle) }
            dragHandle.frame = NSRect(x: 0, y: barRowH, width: w, height: handleH)
            dragHandle.needsDisplay = true
        } else {
            dragHandle.removeFromSuperview()
        }
        let fb = finderButton.frame.size
        finderButton.setFrameOrigin(NSPoint(x: w - fb.width - 8, y: (barRowH - fb.height) / 2))
        // ♪ 플레이어 창 열기 · 닫기 (Finder 바로 왼쪽)
        // ✉︎ 메일 (연결 전이면 누르면 설정으로) — Netflix · YouTube · YouTube Music 단추는 플레이어 창으로 옮김
        mailButton.setFrameOrigin(NSPoint(x: finderButton.frame.minX - 26, y: (barRowH - 24) / 2))
        bulkButton.setFrameOrigin(NSPoint(x: mailButton.frame.minX - 26, y: (barRowH - 24) / 2))
        updateLockButton()
        lockButton.setFrameOrigin(NSPoint(x: bulkButton.frame.minX - 26, y: (barRowH - 24) / 2))
        searchField.frame = NSRect(x: 10, y: (barRowH - 24) / 2, width: lockButton.frame.minX - 14, height: 24)
        scroll.contentView.scroll(to: .zero)

        buildStatusMenu()
    }

    // MARK: 메뉴바 메뉴

    /// 메뉴 막대 🧰 아이콘이 만들어진 뒤에만 메뉴를 다시 그림 (켜지는 도중에 불려도 안전하게)
    func rebuildStatusMenuIfReady() {
        guard statusItem != nil else { return }
        buildStatusMenu()
    }

    func buildStatusMenu() {
        let m = NSMenu()
        m.autoenablesItems = false
        // 맨 위: 버전 (누르면 그 커밋 페이지)
        let ver = Item("도구함 \(AppVersion.text)") {
            if !AppVersion.commit.isEmpty, let u = URL(string: "https://github.com/SsackTeun/my-launcher/commit/\(AppVersion.commit)") {
                NSWorkspace.shared.open(u)
            }
        }
        ver.toolTip = "빌드 번호 = 커밋 수 · 괄호 = 커밋 ID\(AppVersion.date.isEmpty ? "" : " · 빌드한 때 \(AppVersion.date)")\(AppVersion.dirty ? "\n+수정: 커밋하지 않은 수정이 들어 있는 빌드" : "")\n누르면 GitHub 에서 그 커밋을 열어요"
        m.addItem(ver)
        let up = SelfUpdate.shared
        if let a = up.available {
            let i = Item(up.status.isEmpty ? "⬆︎ 새 버전 \(a.version)으로 업데이트" : "⬆︎ \(up.status)") { up.install() }
            i.isEnabled = up.status.isEmpty
            i.toolTip = "받아서 바꿔 끼운 뒤 다시 켜요\(a.notes.isEmpty ? "" : "\n\n\(a.notes.prefix(300))")"
            m.addItem(i)
        } else {
            m.addItem(Item("업데이트 확인…") { up.check(manual: true) })
        }
        m.addItem(.separator())
        // 앱 목록은 뺌 (도구함 창 · 자주 쓰는 앱 막대에서 열면 돼서)
        m.addItem(Item("모두 실행") { [unowned self] in allIds.forEach(launch) })
        let bulk = NSMenuItem(title: "창 정리", action: nil, keyEquivalent: "")
        bulk.submenu = BulkWindows.menu()
        m.addItem(bulk)
        m.addItem(Item("Dock 앱 가져오기") { [unowned self] in importDock() })
        m.addItem(Item("옵션…") { [unowned self] in openSettings() })
        m.addItem(.separator())
        widgetItems().forEach(m.addItem)
        m.addItem(.separator())
        // 가림막 · 비추기가 있을 때만: 잠금 · 숨기기 (추가는 플레이어 ☰ 판에서)
        if Covers.any {
            let h = NSMenuItem(title: "가림막 · 비추기", action: nil, keyEquivalent: ""); h.isEnabled = false; m.addItem(h)
            let lk = Item("    잠금 (클릭이 아래 창으로 통과)") { Covers.set(locked: !Covers.locked) }
            lk.state = Covers.locked ? .on : .off
            m.addItem(lk)
            let hd = Item("    숨기기") { Covers.set(hidden: !Covers.hidden) }
            hd.state = Covers.hidden ? .on : .off
            m.addItem(hd)
        }
        // 지금 재생 중 곡 조작(재생 · 다음 · 이전 · 가사 · YouTube Music 창)은 플레이어 창에 있어서 뺌
        // YouTube · Netflix 열기 · 플레이어 창 접기 · 뒤쪽 클릭 · PIP 옵션은 플레이어 ☰ 판 · 각 창 · 설정에 있어서 뺌 (켜져 있는 창 조작만)
        let yt = YouTubeWindow.shared
        if yt.isOpen {
            let h = NSMenuItem(title: "YouTube", action: nil, keyEquivalent: ""); h.isEnabled = false; m.addItem(h)
            m.addItem(Item(yt.inMini ? "    큰 창으로 돌아가기" : "    작은 창으로 보기 (PIP)") { yt.toggleMini() })
            m.addItem(Item("    YouTube 끄기") { yt.quit() })
        }
        let ys = VideoWindow.shorts
        if ys.isOpen {
            let h = NSMenuItem(title: "YouTube 쇼츠", action: nil, keyEquivalent: ""); h.isEnabled = false; m.addItem(h)
            m.addItem(Item(ys.inMini ? "    큰 창으로 돌아가기" : "    작은 창으로 보기 (PIP)") { ys.toggleMini() })
            m.addItem(Item("    쇼츠 끄기") { ys.quit() })
        }
        let nf = VideoWindow.netflix
        if nf.isOpen {
            let h = NSMenuItem(title: "Netflix", action: nil, keyEquivalent: ""); h.isEnabled = false; m.addItem(h)
            m.addItem(Item(nf.inMini ? "    큰 창으로 돌아가기" : "    작은 창으로 보기 (PIP)") { nf.toggleMini() })
            m.addItem(Item("    Netflix 끄기") { nf.quit() })
        }
        let pl = Item("YouTube Music 미니 플레이어") { [unowned self] in setPlayer(!playerEnabled) }
        pl.state = playerEnabled ? .on : .off
        m.addItem(pl)
        // 접어 둔 플레이어 창은 ☰ 판이 안 보이니 여기서 다시 열기
        if playerEnabled && !(showPlayer && playerDetached && !playerHidden) {
            m.addItem(Item("    플레이어 창 열기") { [unowned self] in togglePlayerWindow() })
        }
        let ac = Item("도구함 창 자동 접기 (화면 끝에 붙였을 때)") { EdgeDock.shared.autoCollapse.toggle() }
        ac.state = EdgeDock.shared.autoCollapse ? .on : .off
        m.addItem(ac)
        let hv = Item("접힌 손잡이에 마우스를 대면 펴기 (도구함 · 막대)") { EdgeDock.hoverExpand.toggle() }
        hv.state = EdgeDock.hoverExpand ? .on : .off
        m.addItem(hv)
        let fav = Item("자주 쓰는 앱 막대") { FavBar.shared.enabled.toggle() }
        fav.state = FavBar.shared.enabled ? .on : .off
        m.addItem(fav)
        m.addItem(Item("    자주 쓰는 앱 막대 추가") { FavBar.addBar() })
        let dockItem = Item("켜져 있는 동안 Dock 가리기") { [unowned self] in setHideDock(!hideDock) }
        dockItem.state = hideDock ? .on : .off
        m.addItem(dockItem)
        let login = Item("로그인 시 자동 실행") { [unowned self] in toggleLogin() }
        login.state = loginEnabled ? .on : .off
        m.addItem(login)
        m.addItem(.separator())
        m.addItem(Item("도구함 다시 시작") { [unowned self] in restartSelf() })
        m.addItem(Item("도구함 종료") { NSApp.terminate(nil) })
        statusMenu = m
    }

    // MARK: 설정 창 (열 · 행 · 아이콘 크기)

    /// 개발자 앱 우클릭: 실행 · 받기/업데이트 · 다시 받기 · GitHub · 도구함에 넣기
    func devTileMenu(_ id: String) -> NSMenu {
        LiveMenu { [unowned self] m in
            let installed = url(id) != nil
            if installed { m.addItem(Item("실행") { [unowned self] in launch(id) }) }
            if !installed {
                m.addItem(Item("받기 (설치)") { [unowned self] in devApps.install(id) })
            } else if devApps.hasUpdate(id) {
                m.addItem(Item("업데이트 → \(devApps.latest[id] ?? "")") { [unowned self] in devApps.install(id) })
            } else {
                m.addItem(Item("다시 받기") { [unowned self] in devApps.install(id) })
            }
            m.addItem(.separator())
            m.addItem(Item("GitHub 에서 보기") { [unowned self] in devApps.openRepo(id) })
            if installed, locate(id) == nil {
                let addTo = NSMenuItem(title: "도구함에 넣기", action: nil, keyEquivalent: "")
                let sub = NSMenu()
                for (c, cat) in cats.enumerated() {
                    sub.addItem(Item(cat.name) { [unowned self] in if let u = url(id) { add([u], to: c) } })
                }
                addTo.submenu = sub
                m.addItem(addTo)
            }
            if let u = url(id) { m.addItem(Item("Finder 에서 보기") { NSWorkspace.shared.activateFileViewerSelecting([u]) }) }
        }
    }

    @objc func tabChanged(_ s: NSSegmentedControl) {
        tab = s.selectedSegment
        if tab == 2 { devApps.load(force: true) }
        d.set(tab, forKey: "listTab")
        refresh()
    }

    /// 옵션 창을 그 탭으로 열기
    func openSettingsTab(_ name: String) {
        openSettings()
        if let tabs = settingsTabs, let i = tabs.tabViewItems.firstIndex(where: { $0.label == name }) { tabs.selectTabViewItem(at: i) }
    }

    @objc func openSettings() {
        if settings == nil { buildSettings() }
        syncSettings()
        reloadOptionTabs()
        settings!.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func buildSettings() {
        let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 460, height: 540),
                        styleMask: [.titled, .closable], backing: .buffered, defer: false)
        p.title = "도구함 옵션 — \(AppVersion.text)"
        p.isReleasedWhenClosed = false
        // 탭: 기본 (예전 설정 화면) · 막대 · 접기 · 영상 · PIP
        let tabs = NSTabView(frame: p.contentView!.bounds.insetBy(dx: 6, dy: 6))
        tabs.autoresizingMask = [.width, .height]
        p.contentView!.addSubview(tabs)
        settingsTabs = tabs
        let basic = NSTabViewItem(identifier: "기본")
        basic.label = "기본"
        let holder = NSView(frame: NSRect(x: 0, y: 0, width: 440, height: 480))
        basic.view = holder
        tabs.addTabViewItem(basic)
        let v = NSView(frame: NSRect(x: 0, y: holder.bounds.height - 442, width: 360, height: 442))
        v.autoresizingMask = [.minYMargin, .maxXMargin]
        holder.addSubview(v)

        func label(_ t: String, y: CGFloat) {
            let l = NSTextField(labelWithString: t)
            l.alignment = .right
            l.frame = NSRect(x: 10, y: y, width: 90, height: 20)
            v.addSubview(l)
        }
        func numberRow(_ t: String, y: CGFloat, max: Int, note: String) -> (NSTextField, NSStepper) {
            label(t, y: y)
            let f = NSTextField(frame: NSRect(x: 108, y: y - 1, width: 50, height: 22))
            let nf = NumberFormatter()
            nf.minimum = 1
            nf.maximum = NSNumber(value: max)
            nf.allowsFloats = false
            f.formatter = nf
            f.alignment = .center
            f.target = self
            f.action = #selector(fieldChanged(_:))
            v.addSubview(f)
            let s = NSStepper(frame: NSRect(x: 162, y: y - 2, width: 20, height: 24))
            s.minValue = 1
            s.maxValue = Double(max)
            s.increment = 1
            s.valueWraps = false
            s.target = self
            s.action = #selector(stepperChanged(_:))
            v.addSubview(s)
            let n = NSTextField(labelWithString: note)
            n.font = .systemFont(ofSize: 11)
            n.textColor = .secondaryLabelColor
            n.frame = NSRect(x: 190, y: y + 1, width: 160, height: 16)
            v.addSubview(n)
            return (f, s)
        }

        label("메모리", y: 402)
        memoryCheck = NSButton(checkboxWithTitle: "실행 중인 앱에 메모리 사용량 표시", target: self, action: #selector(memoryChecked(_:)))
        memoryCheck.frame = NSRect(x: 106, y: 401, width: 250, height: 22)
        memoryCheck.toolTip = "도우미 프로세스까지 합친 값 (활동 모니터의 '메모리' 칸과 같은 기준), 2초마다 새로"
        v.addSubview(memoryCheck)

        label("앱 종료", y: 372)
        confirmCheck = NSButton(checkboxWithTitle: "ⓧ 로 끌 때 먼저 물어보기", target: self, action: #selector(confirmChecked(_:)))
        confirmCheck.frame = NSRect(x: 106, y: 371, width: 250, height: 22)
        v.addSubview(confirmCheck)

        label("스크롤", y: 342)
        crossCheck = NSButton(checkboxWithTitle: "끝까지 스크롤하면 다음 카테고리로", target: self, action: #selector(crossChecked(_:)))
        crossCheck.frame = NSRect(x: 106, y: 341, width: 250, height: 22)
        crossCheck.toolTip = "왼쪽 목록 보기에서, 마지막 앱보다 더 내리면 다음 카테고리 첫 앱으로 (위로는 이전 카테고리 마지막 앱으로)"
        v.addSubview(crossCheck)

        label("창 위치", y: 312)
        lockCheck = NSButton(checkboxWithTitle: "위치 고정 (끌어도 안 움직임)", target: self, action: #selector(lockChecked(_:)))
        lockCheck.frame = NSRect(x: 106, y: 311, width: 250, height: 22)
        v.addSubview(lockCheck)

        label("글자 크기", y: 282)
        var fx: CGFloat = 108
        for (t, d) in [("A−", -0.1), ("A+", 0.1)] {
            let b = ActionButton(title: t, symbol: nil) { [unowned self] _ in setUIScale(uiScale + CGFloat(d)) }
            b.controlSize = .small
            b.sizeToFit()
            b.setFrameOrigin(NSPoint(x: fx, y: 280))
            v.addSubview(b)
            fx = b.frame.maxX + 4
        }
        uiScaleLabel = NSTextField(labelWithString: "100%")
        uiScaleLabel.frame = NSRect(x: fx + 4, y: 283, width: 70, height: 16)
        v.addSubview(uiScaleLabel)
        let reset = ActionButton(title: "자동", symbol: nil) { [unowned self] _ in setUIScaleAuto() }
        reset.toolTip = "화면 크기와 아이콘 크기에 맞춰 자동으로"
        reset.controlSize = .small
        reset.sizeToFit()
        reset.setFrameOrigin(NSPoint(x: fx + 76, y: 280))
        v.addSubview(reset)

        label("음악", y: 252)
        playerCheck = NSButton(checkboxWithTitle: "YouTube Music 미니 플레이어", target: self, action: #selector(playerChecked(_:)))
        playerCheck.frame = NSRect(x: 106, y: 251, width: 250, height: 22)
        v.addSubview(playerCheck)

        label("Dock", y: 222)
        dockCheck = NSButton(checkboxWithTitle: "켜져 있는 동안 Dock 가리기", target: self, action: #selector(dockChecked(_:)))
        dockCheck.frame = NSRect(x: 106, y: 221, width: 240, height: 22)
        v.addSubview(dockCheck)

        label("모양", y: 192)
        widgetCheck = NSButton(checkboxWithTitle: "바탕화면 위젯으로 쓰기", target: self, action: #selector(widgetChecked(_:)))
        widgetCheck.frame = NSRect(x: 106, y: 191, width: 240, height: 22)
        v.addSubview(widgetCheck)

        // 열 (가로 칸) 은 4 로 고정 — 옵션에서 뺌
        (rowsField, rowsStepper) = numberRow("행 (세로 칸)", y: 140, max: 12, note: "카테고리마다 최소 줄 수")

        label("아이콘 크기", y: 80)
        sizeSlider = NSSlider(value: 64, minValue: 24, maxValue: 128, target: self, action: #selector(sliderChanged(_:)))
        sizeSlider.frame = NSRect(x: 106, y: 78, width: 170, height: 24)
        sizeSlider.numberOfTickMarks = 14
        sizeSlider.allowsTickMarkValuesOnly = true
        v.addSubview(sizeSlider)
        sizeLabel = NSTextField(labelWithString: "64px")
        sizeLabel.frame = NSRect(x: 282, y: 80, width: 60, height: 20)
        v.addSubview(sizeLabel)

        // 자주 쓰는 크기 바로가기
        var x: CGFloat = 108
        for (t, s) in [("작게", 32.0), ("보통", 48.0), ("크게", 64.0), ("아주 크게", 96.0)] {
            let b = ActionButton(title: t, symbol: nil) { [unowned self] _ in
                iconSize = CGFloat(s)
                syncSettings()
                save()
            }
            b.controlSize = .small
            b.font = .systemFont(ofSize: 11)
            b.sizeToFit()
            b.setFrameOrigin(NSPoint(x: x, y: 44))
            v.addSubview(b)
            x += b.frame.width + 2
        }

        let hint = NSTextField(labelWithString: "바꾸면 바로 적용돼요. 앱이 칸보다 많으면 그 카테고리의 줄이 늘어나요.")
        hint.font = .systemFont(ofSize: 11)
        hint.textColor = .secondaryLabelColor
        hint.frame = NSRect(x: 16, y: 12, width: 330, height: 16)
        v.addSubview(hint)

        Options.reload = { [unowned self] in reloadOptionTabs() }
        Options.relayout = { [unowned self] in playerBar.needsLayout = true; refresh() }
        Options.level = ({ [unowned self] in widgetLevel }, { [unowned self] in setWidgetLevel($0) })
        p.center()
        settings = p
    }

    /// 끄는 중에 모니터가 바뀌면, 손을 뗀 다음에 다시 그림
    /// (끄는 동안 창을 다시 맞추면 앱이 아는 옛 자리로 창을 되돌려 놓아서, 넘나들 때마다 커서와 창이 점점 벌어졌음)
    private var screenRefreshPending = false
    func refreshAfterDrag() {
        guard NSEvent.pressedMouseButtons != 0 else { refresh(); return }
        guard !screenRefreshPending else { return }
        screenRefreshPending = true
        func wait() {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if NSEvent.pressedMouseButtons != 0 { wait(); return }
                    self.screenRefreshPending = false
                    self.refresh()
                }
            }
        }
        wait()
    }

    var settingsTabs: NSTabView?
    /// 기본 탭 말고 나머지 탭을 지금 값으로 다시 (보던 탭은 그대로)
    func reloadOptionTabs() {
        guard let tabs = settingsTabs else { return }
        let sel = tabs.selectedTabViewItem?.label
        while tabs.numberOfTabViewItems > 1 { tabs.removeTabViewItem(tabs.tabViewItem(at: 1)) }
        Options.tabs().forEach(tabs.addTabViewItem)
        if let sel, let i = tabs.tabViewItems.firstIndex(where: { $0.label == sel }) { tabs.selectTabViewItem(at: i) }
    }

    func syncSettings() {
        widgetCheck.state = widget ? .on : .off
        dockCheck.state = hideDock ? .on : .off
        playerCheck.state = playerEnabled ? .on : .off
        lockCheck.state = locked ? .on : .off
        crossCheck.state = scrollCrossesCategory ? .on : .off
        confirmCheck.state = confirmQuit ? .on : .off
        memoryCheck.state = Tile.showMemory ? .on : .off
        uiScaleLabel.stringValue = (uiScaleAuto ? "자동 " : "") + "\(Int((uiScale * 100).rounded()))%"
        colsField?.integerValue = cols; colsStepper?.integerValue = cols
        rowsField.integerValue = rows; rowsStepper.integerValue = rows
        sizeSlider.doubleValue = Double(iconSize)
        sizeLabel.stringValue = "\(Int(iconSize))px"
    }

    @objc func widgetChecked(_ b: NSButton) { setWidget(b.state == .on) }

    @objc func fieldChanged(_ f: NSTextField) {
        let v = max(1, min(12, f.integerValue))
        if f === colsField { cols = v } else { rows = v }
        syncSettings()
        save()
    }

    @objc func stepperChanged(_ s: NSStepper) {
        if s === colsStepper { cols = s.integerValue } else { rows = s.integerValue }
        syncSettings()
        save()
    }

    @objc func sliderChanged(_ s: NSSlider) {
        iconSize = CGFloat(s.doubleValue.rounded())
        sizeLabel.stringValue = "\(Int(iconSize))px"
        save()
    }
}

// MARK: - 검색칸 입력

extension AppDelegate: NSSearchFieldDelegate {
    func controlTextDidChange(_ obj: Notification) {
        guard (obj.object as? NSSearchField) === searchField else { return }
        if query.isEmpty { installed = nil }     // 새로 찾기 시작할 때 설치된 앱 목록을 새로 읽음
        query = searchField.stringValue
        refresh()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        guard control === searchField else { return false }
        if sel == #selector(NSResponder.insertNewline(_:)) {
            // 검색칸이 비어 있으면 강조된 앱 실행
            if query.trimmingCharacters(in: .whitespaces).isEmpty, let id = focusedID {
                launch(id)
                return true
            }
            // Enter: 첫 번째 결과 실행
            if let first = displaySections().flatMap(\.ids).first {
                launch(first)
                clearSearch()
            }
            return true
        }
        if sel == #selector(NSResponder.cancelOperation(_:)) {
            clearSearch()
            return true
        }
        return false
    }

    func clearSearch() {
        searchField.stringValue = ""
        query = ""
        refresh()
    }

    @objc func focusSearch() {
        showWindow()
        window.makeFirstResponder(searchField)
    }
}

/// 버전 표시: 1.1 · 빌드 75 (bfa3091) — 빌드 번호는 커밋 수, 괄호는 커밋 ID (build.sh 가 넣음)
enum AppVersion {
    static var info: [String: Any] { Bundle.main.infoDictionary ?? [:] }
    static var release: String { info["CFBundleShortVersionString"] as? String ?? "?" }
    static var build: String { info["CFBundleVersion"] as? String ?? "?" }
    static var commit: String { info["GitCommit"] as? String ?? "" }
    static var dirty: Bool { info["GitDirty"] as? Bool ?? false }
    static var date: String { info["BuildDate"] as? String ?? "" }
    /// 짧게: "1.1 · 빌드 75 (bfa3091)" — 커밋 안 한 수정이 들어 있으면 "+수정"
    static var text: String {
        var s = "\(release) · 빌드 \(build)"
        if !commit.isEmpty { s += " (\(commit)\(dirty ? "+수정" : ""))" }
        return s
    }
}

// 기본 메뉴 (⌘Q, ⌘W, ⌘, 가 동작하도록)
@MainActor
func buildMainMenu(_ delegate: AppDelegate) {
    let main = NSMenu()
    let appItem = NSMenuItem()
    main.addItem(appItem)
    let appMenu = NSMenu()
    let pref = NSMenuItem(title: "옵션…", action: #selector(AppDelegate.openSettings), keyEquivalent: ",")
    pref.target = delegate
    appMenu.addItem(pref)
    let wid = NSMenuItem(title: "위젯 모드로 바꾸기", action: #selector(AppDelegate.toggleWidgetAction), keyEquivalent: "W")
    wid.target = delegate
    appMenu.addItem(wid)
    appMenu.addItem(.separator())
    let rs = NSMenuItem(title: "도구함 다시 시작", action: #selector(AppDelegate.restartSelf), keyEquivalent: "r")
    rs.target = delegate
    appMenu.addItem(rs)
    appMenu.addItem(withTitle: "도구함 종료", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    appItem.submenu = appMenu
    let editItem = NSMenuItem()
    main.addItem(editItem)
    let editMenu = NSMenu(title: "편집")   // 이름 입력 칸에서 ⌘C/⌘V 가 되도록
    editMenu.addItem(withTitle: "잘라내기", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
    editMenu.addItem(withTitle: "복사", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
    editMenu.addItem(withTitle: "붙여넣기", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
    editMenu.addItem(withTitle: "전체 선택", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
    editItem.submenu = editMenu
    let winItem = NSMenuItem()
    main.addItem(winItem)
    let winMenu = NSMenu(title: "윈도우")
    winMenu.addItem(withTitle: "닫기", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
    winItem.submenu = winMenu
    NSApp.mainMenu = main
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.regular)
    buildMainMenu(delegate)
    app.run()
}

/// 같은 번들 ID 로 프로세스가 여럿일 때(예: Riot Client = 창 없는 관리 프로세스 + 창 있는 앱) 창을 가진 쪽을 고름
/// 순서: 맨 앞 앱 → 일반 앱(Dock 에 보이는 것) → 첫 번째
/// 그 앱 프로세스가 모두 창 없는 도우미(Dock 에 안 보임)면, 그 앱이 띄운 자식 · 손자 프로세스 중 일반 앱을 대신 씀
///   예: 리그 오브 레전드 LeagueClient(창 없음) → LeagueClientUx(실제 창, 번들 ID 가 다름)
@MainActor
func mainApp(_ id: String) -> NSRunningApplication? {
    let all = NSRunningApplication.runningApplications(withBundleIdentifier: id)
    guard !all.isEmpty else { return nil }
    let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
    if let r = all.first(where: { $0.processIdentifier == front }) ?? all.first(where: { $0.activationPolicy == .regular }) { return r }
    if let child = childApp(of: Set(all.map(\.processIdentifier))) { return child }
    return all.first
}

/// roots 가 띄운(부모를 따라 올라가면 roots 가 나오는) 일반 앱. 맨 앞 앱이 있으면 그것부터
@MainActor
func childApp(of roots: Set<pid_t>) -> NSRunningApplication? {
    let me = ProcessInfo.processInfo.processIdentifier
    let regular = NSWorkspace.shared.runningApplications.filter {
        $0.activationPolicy == .regular && $0.processIdentifier != me && !roots.contains($0.processIdentifier)
    }
    // (앱, 몇 대 아래인지) — 너무 멀리(launchd) 까지는 안 올라감
    let kids: [(NSRunningApplication, Int)] = regular.compactMap { a in
        var p = a.processIdentifier
        for depth in 1...6 {
            p = parentPid(p)
            if p <= 1 { return nil }
            if roots.contains(p) { return (a, depth) }
        }
        return nil
    }
    let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
    // 맨 앞 앱(예: 게임 중이면 게임) → 가장 가까운 자식(예: 롤 클라이언트 창)
    return kids.first { $0.0.processIdentifier == front }?.0 ?? kids.min { $0.1 < $1.1 }?.0
}

/// 부모 프로세스 번호 (모르면 0)
func parentPid(_ pid: pid_t) -> pid_t {
    var info = kinfo_proc()
    var size = MemoryLayout<kinfo_proc>.stride
    var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
    guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return 0 }
    return info.kp_eproc.e_ppid
}


// MARK: - 🧰 누르면 나오는 아이콘 줄 (도구함 위쪽 아이콘들을 한 줄로: 누르면 바로 열림)

@MainActor
final class QuickBarVC: NSViewController {
    private unowned let app: AppDelegate
    init(app: AppDelegate) { self.app = app; super.init(nibName: nil, bundle: nil) }
    required init?(coder: NSCoder) { fatalError() }

    private struct Cell { let icon: NSImage?; let text: String?; let tint: NSColor?; let tip: String; let badge: String; let on: Bool; let act: (NSView) -> Void }

    private func cells() -> [Cell] {
        func sym(_ n: String) -> NSImage? { NSImage(systemSymbolName: n, accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 17, weight: .semibold)) }
        let finder = NSWorkspace.shared.icon(forFile: "/System/Library/CoreServices/Finder.app"); finder.size = NSSize(width: 24, height: 24)
        let mail = app.mailButton
        let red = NSColor(red: 0.9, green: 0.04, blue: 0.08, alpha: 1)
        let playerOpen = app.showPlayer && app.playerDetached && !app.playerHidden
        return [
            Cell(icon: sym(mail.count > 0 ? "envelope.fill" : "envelope"), text: nil, tint: mail.count > 0 ? .systemBlue : nil, tip: "메일",
                 badge: mail.count > 0 ? (mail.count > 99 ? "99+" : "\(mail.count)") : "", on: false) { [unowned self] _ in
                app.closeQuickBar(); MailWatch.shared.configured ? MailWindow.shared.show() : app.openSettingsTab("메일") },
            Cell(icon: nil, text: "N", tint: red, tip: "Netflix", badge: "", on: false) { [unowned self] _ in app.closeQuickBar(); VideoWindow.netflix.show() },
            Cell(icon: sym("play.rectangle.fill"), text: nil, tint: .systemRed, tip: "YouTube", badge: "", on: false) { [unowned self] _ in
                app.closeQuickBar(); YouTubeWindow.shared.show(YouTubeWindow.shared.isOpen ? nil : YouTubeWindow.clipboardLink()) },
            // 다른 아이콘처럼 바탕색은 없이, 위쪽 아이콘 줄과 같게 '열림 = 선명 · 닫힘 = 흐림'만
            Cell(icon: AppDelegate.ytMusicIcon(19, dim: !playerOpen), text: nil, tint: nil, tip: playerOpen ? "YouTube Music 플레이어 닫기" : "YouTube Music 플레이어 열기", badge: "", on: false) { [unowned self] _ in
                app.togglePlayerWindow(); reload() },
            Cell(icon: finder, text: nil, tint: nil, tip: "Finder", badge: "", on: false) { [unowned self] _ in app.closeQuickBar(); app.launch("com.apple.finder") },
            Cell(icon: sym("rectangle.stack.badge.minus"), text: nil, tint: nil, tip: "열린 창 모두 닫기 · 최소화 · 앱 모두 종료", badge: "", on: false) { [unowned self] v in
                popUp(BulkWindows.menu(), under: v) },
            Cell(icon: sym("gearshape.fill"), text: nil, tint: nil, tip: "설정", badge: "", on: false) { [unowned self] _ in app.closeQuickBar(); app.openSettings() },
        ] + (SelfUpdate.shared.available.map { a in
            [Cell(icon: sym("arrow.down.circle.fill"), text: nil, tint: .systemOrange, tip: "새 버전 \(a.version)으로 업데이트 (다시 켜져요)", badge: "", on: false) { [unowned self] _ in
                app.closeQuickBar(); SelfUpdate.shared.install() }]
        } ?? [])
    }

    private let row = NSView()
    override func loadView() {
        let list = cells()
        let cw: CGFloat = 46, ch: CGFloat = 40, gap: CGFloat = 6, pad: CGFloat = 12
        let W = pad * 2 + CGFloat(list.count) * cw + CGFloat(list.count - 1) * gap
        let H: CGFloat = pad * 2 + ch + 18
        let v = NSView(frame: NSRect(x: 0, y: 0, width: W, height: H))
        let hint = NSTextField(labelWithString: "오른쪽 클릭: 앱 목록 · 더 많은 메뉴")
        hint.font = .systemFont(ofSize: 10); hint.textColor = .tertiaryLabelColor
        hint.alignment = .center
        hint.frame = NSRect(x: pad, y: 8, width: W - pad * 2, height: 13)
        v.addSubview(hint)
        // 아이콘들을 감싸는 둥근 판
        row.wantsLayer = true
        row.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.07).cgColor
        row.layer?.cornerRadius = 14
        row.frame = NSRect(x: pad - 4, y: 24, width: W - (pad - 4) * 2, height: ch + 8)
        v.addSubview(row)
        view = v
        preferredContentSize = v.frame.size
        build(list, cw: cw, ch: ch, gap: gap)
    }
    private func reload() { row.subviews.forEach { $0.removeFromSuperview() }; build(cells(), cw: 46, ch: 40, gap: 6) }
    private func build(_ list: [Cell], cw: CGFloat, ch: CGFloat, gap: CGFloat) {
        for (i, c) in list.enumerated() {
            let b = QuickCell(frame: NSRect(x: 4 + CGFloat(i) * (cw + gap), y: 4, width: cw, height: ch))
            b.set(icon: c.icon, text: c.text, tint: c.tint, badge: c.badge, on: c.on)
            b.toolTip = c.tip
            b.onClick = c.act
            row.addSubview(b)
        }
    }
}

/// 아이콘 칸 하나: 마우스를 올리면 둥근 바탕, 켜진 것(플레이어 열림)은 강조색 바탕
final class QuickCell: NSView {
    var onClick: ((NSView) -> Void)?
    private let img = NSImageView()
    private let txt = NSTextField(labelWithString: "")
    private let badge = NSTextField(labelWithString: "")
    private var on = false
    private var hovering = false { didSet { needsDisplay = true } }
    override init(frame: NSRect) {
        super.init(frame: frame)
        img.imageScaling = .scaleProportionallyDown
        img.frame = bounds.insetBy(dx: 10, dy: 8)
        addSubview(img)
        txt.font = .systemFont(ofSize: 19, weight: .heavy); txt.alignment = .center
        txt.frame = NSRect(x: 0, y: (bounds.height - 24) / 2, width: bounds.width, height: 24)
        addSubview(txt)
        badge.font = .systemFont(ofSize: 9, weight: .bold); badge.textColor = .white
        badge.alignment = .center
        badge.wantsLayer = true
        badge.layer?.backgroundColor = NSColor.systemBlue.cgColor
        badge.layer?.cornerRadius = 7
        addSubview(badge)
    }
    required init?(coder: NSCoder) { fatalError() }
    func set(icon: NSImage?, text: String?, tint: NSColor?, badge b: String, on: Bool) {
        self.on = on
        img.image = icon; img.isHidden = icon == nil
        if icon?.isTemplate != false { img.contentTintColor = on ? .white : tint }
        txt.stringValue = text ?? ""; txt.isHidden = text == nil
        txt.textColor = tint ?? .labelColor
        badge.stringValue = b; badge.isHidden = b.isEmpty
        badge.sizeToFit()
        let bw = max(14, badge.frame.width + 6)
        badge.frame = NSRect(x: bounds.width - bw - 2, y: bounds.height - 15, width: bw, height: 14)
        needsDisplay = true
    }
    override func updateTrackingAreas() {
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }
    override func draw(_ r: NSRect) {
        let path = NSBezierPath(roundedRect: bounds, xRadius: 11, yRadius: 11)
        if on { NSColor.launcherAccent.setFill(); path.fill() }
        else if hovering { NSColor.labelColor.withAlphaComponent(0.12).setFill(); path.fill() }
    }
    // 팝업이 아직 활성 창이 아니어도 첫 번째 클릭에 바로 동작 (없으면 첫 클릭은 팝업을 깨우기만 해서 두 번 눌러야 했음)
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        guard bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        // 연 창이 다른 앱 뒤에 숨지 않게 도구함을 앞으로
        NSApp.activate(ignoringOtherApps: true)
        onClick?(self)
    }
}

/// 움직이는 대로 바로 알려 주는 밀대
@MainActor
final class ActionSlider: NSSlider {
    private let onChange: (Double) -> Void
    init(value: Double, min: Double, max: Double, _ onChange: @escaping (Double) -> Void) {
        self.onChange = onChange
        super.init(frame: .zero)
        minValue = min; maxValue = max; doubleValue = value
        isContinuous = true
        target = self; action = #selector(changed)
    }
    required init?(coder: NSCoder) { fatalError() }
    @objc private func changed() { onChange(doubleValue) }
}

/// 닫힘 하나로 단추 동작 (target · action 대신)
@MainActor
final class ActionTarget: NSObject {
    private let run: () -> Void
    init(_ run: @escaping () -> Void) { self.run = run }
    @objc func fire() { run() }
}

/// 마우스를 통과시키는 판 (테두리 표시 등)
final class PassView: NSView { override func hitTest(_ point: NSPoint) -> NSView? { nil } }
/// 누르면 아래 단추가 받게 (프리셋 줄의 이름 · 아이콘)
final class PassLabel: NSTextField { override func hitTest(_ point: NSPoint) -> NSView? { nil } }
final class PassImage: NSImageView { override func hitTest(_ point: NSPoint) -> NSView? { nil } }
/// 테두리 없어도 키 입력을 받는 판 (자리 정하기 도구판의 완료 · Esc)
final class KeyablePanel: NSPanel { override var canBecomeKey: Bool { true } }
/// 마우스를 올리고 내릴 때 알려 주는 단추 (프리셋 줄 미리보기)
final class HoverButton: ActionButton {
    var onEnter: (() -> Void)?, onExit: (() -> Void)?
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { onEnter?() }
    override func mouseExited(with event: NSEvent) { onExit?() }
    override func viewWillMove(toWindow newWindow: NSWindow?) { if newWindow == nil { onExit?() }; super.viewWillMove(toWindow: newWindow) }
}

/// 자리 직접 놓기: 상자가 마우스를 따라다니고, 누르면 그 자리로 정함 (앱을 열지 않고 프리셋 자리 정하기)
/// 휠 = 크기 (비율 그대로) · Esc / 오른쪽 클릭 = 취소
@MainActor
enum PlacePicker {
    private static var covers: [NSPanel] = []
    private static var ghost: NSPanel?
    private static var size = NSSize.zero
    private static var done: ((NSRect) -> Void)?
    private static var monitor: Any?
    static var active: Bool { ghost != nil }
    static func start(title: String, size s: NSSize, minSize: NSSize = NSSize(width: 200, height: 60), color: NSColor = PlaceColor.player, _ onDone: @escaping (NSRect) -> Void) {
        cancel()
        size = s; done = onDone
        // 화면마다 살짝 어두운 판 (누르기를 받아서 뒤의 앱이 눌리지 않게)
        for sc in NSScreen.screens {
            let c = CoverPanel(contentRect: sc.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            c.isOpaque = false; c.backgroundColor = NSColor.black.withAlphaComponent(0.18); c.hasShadow = false
            c.level = .popUpMenu
            c.collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle, .fullScreenAuxiliary]
            c.acceptsMouseMovedEvents = true
            let v = CoverView(frame: NSRect(origin: .zero, size: sc.frame.size)); v.minSize = minSize
            c.contentView = v
            c.setFrame(sc.frame, display: true)
            c.orderFrontRegardless()
            covers.append(c)
        }
        let g = NSPanel(contentRect: NSRect(origin: .zero, size: s), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        g.isOpaque = false; g.backgroundColor = .clear; g.hasShadow = false; g.ignoresMouseEvents = true
        g.level = NSWindow.Level(rawValue: NSWindow.Level.popUpMenu.rawValue + 1)
        g.collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle, .fullScreenAuxiliary]
        g.contentView = GhostView(title: title, color: color)
        ghost = g
        follow()
        g.orderFrontRegardless()
        covers.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) }?.makeKey()
        NSApp.activate(ignoringOtherApps: true)
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { e in
            if e.keyCode == 53 { MainActor.assumeIsolated { cancel() }; return nil }
            return e
        }
    }
    /// 상자 가운데가 마우스에 오게
    fileprivate static func follow() {
        guard let g = ghost else { return }
        let m = NSEvent.mouseLocation
        g.setFrame(NSRect(x: (m.x - size.width / 2).rounded(), y: (m.y - size.height / 2).rounded(), width: size.width, height: size.height), display: true)
    }
    fileprivate static func resize(_ dy: CGFloat, min: NSSize) {
        let k = dy > 0 ? 1.06 : 1 / 1.06
        let w = max(min.width, size.width * k)
        size = NSSize(width: w.rounded(), height: max(min.height, (size.height * w / size.width)).rounded())
        follow()
    }
    fileprivate static func drop() {
        guard let g = ghost else { return }
        let f = g.frame, cb = done
        cancel()
        cb?(f)
    }
    static func cancel() {
        covers.forEach { $0.orderOut(nil) }; covers = []
        ghost?.orderOut(nil); ghost = nil
        done = nil
        if let monitor { NSEvent.removeMonitor(monitor) }; monitor = nil
    }
    private final class CoverPanel: NSPanel {
        override var canBecomeKey: Bool { true }
    }
    private final class CoverView: NSView {
        var minSize = NSSize(width: 200, height: 60)
        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeAlways, .inVisibleRect], owner: self))
        }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override var acceptsFirstResponder: Bool { true }
        override func mouseMoved(with e: NSEvent) { PlacePicker.follow() }
        override func mouseDragged(with e: NSEvent) { PlacePicker.follow() }
        override func mouseDown(with e: NSEvent) { PlacePicker.drop() }
        override func rightMouseDown(with e: NSEvent) { PlacePicker.cancel() }
        override func scrollWheel(with e: NSEvent) { if e.scrollingDeltaY != 0 { PlacePicker.resize(e.scrollingDeltaY, min: minSize) } }
        override func keyDown(with e: NSEvent) { if e.keyCode == 53 { PlacePicker.cancel() } else { super.keyDown(with: e) } }
    }
    private final class GhostView: NSView {
        let title: String, color: NSColor
        init(title: String, color: NSColor) { self.title = title; self.color = color; super.init(frame: .zero) }
        required init?(coder: NSCoder) { fatalError() }
        override func draw(_ r: NSRect) {
            let rect = bounds.insetBy(dx: 2, dy: 2)
            let path = NSBezierPath(roundedRect: rect, xRadius: Theme.playerRadius, yRadius: Theme.playerRadius)
            color.withAlphaComponent(0.3).setFill(); path.fill()
            path.lineWidth = 2
            color.setStroke(); path.stroke()
            let sh = NSShadow(); sh.shadowBlurRadius = 3; sh.shadowColor = .black
            let a = NSAttributedString(string: title + "\n누르면 여기로 · 휠로 크기 · Esc 취소",
                                       attributes: [.font: NSFont.systemFont(ofSize: 12, weight: .semibold), .foregroundColor: NSColor.white, .shadow: sh,
                                                    .paragraphStyle: { let p = NSMutableParagraphStyle(); p.alignment = .center; return p }()])
            let h = a.boundingRect(with: NSSize(width: bounds.width - 12, height: 200), options: .usesLineFragmentOrigin).height
            a.draw(in: NSRect(x: 6, y: (bounds.height - h) / 2, width: bounds.width - 12, height: h))
        }
    }
}

/// 창마다 다른 색 (미리보기 · 자리 정하기 상자): 플레이어 파랑 · YouTube 빨강 · Netflix 보라
enum PlaceColor {
    static let player = NSColor.launcherAccent
    static let youtube = NSColor.systemRed
    static let netflix = NSColor.systemPurple
}
/// 배치 미리보기: 프리셋의 크게 / 작게 보기 자리를 화면에 반투명 상자로
@MainActor
enum PresetPreview {
    private static var panels: [NSPanel] = []
    static func show(_ boxes: [(frame: NSRect, title: String, now: Bool, color: NSColor)]) {
        hide()
        for b in boxes {
            let p = NSPanel(contentRect: b.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = false
            p.ignoresMouseEvents = true
            p.level = .popUpMenu
            p.collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle]
            p.contentView = BoxView(title: b.title, strong: b.now, color: b.color)
            p.setFrame(b.frame, display: true)
            p.alphaValue = 0
            p.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { c in c.duration = 0.12; p.animator().alphaValue = 1 }
            panels.append(p)
        }
    }
    static func hide() { pending?.cancel(); pending = nil; panels.forEach { $0.orderOut(nil) }; panels = [] }
    /// 줄 위에 잠깐 머물러야 띄움 (마우스가 지나가기만 해도 화면에 상자가 뜨면 거슬려서)
    private static var pending: DispatchWorkItem?
    static func later(_ f: @escaping () -> Void) {
        pending?.cancel()
        let job = DispatchWorkItem { MainActor.assumeIsolated { pending = nil; f() } }
        pending = job
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: job)
    }
    private final class BoxView: NSView {
        let title: String, strong: Bool, color: NSColor
        init(title: String, strong: Bool, color: NSColor) { self.title = title; self.strong = strong; self.color = color; super.init(frame: .zero) }
        required init?(coder: NSCoder) { fatalError() }
        override func draw(_ r: NSRect) {
            let rect = bounds.insetBy(dx: 2, dy: 2)
            let path = NSBezierPath(roundedRect: rect, xRadius: Theme.playerRadius, yRadius: Theme.playerRadius)
            color.withAlphaComponent(strong ? 0.24 : 0.14).setFill(); path.fill()
            path.lineWidth = 2
            if !strong { path.setLineDash([6, 4], count: 2, phase: 0) }
            color.withAlphaComponent(0.95).setStroke(); path.stroke()
            let a = NSAttributedString(string: title, attributes: [.font: NSFont.systemFont(ofSize: 13, weight: .semibold), .foregroundColor: NSColor.white,
                                                                   .shadow: { let s = NSShadow(); s.shadowBlurRadius = 3; s.shadowColor = .black; return s }()])
            let sz = a.size()
            a.draw(at: NSPoint(x: (bounds.width - sz.width) / 2, y: (bounds.height - sz.height) / 2))
        }
    }
}

