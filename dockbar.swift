// Dock 대신 쓰는 막대: 화면 아래 가운데에 붙는 막대 (진짜 Dock 은 고칠 수 없어서, 숨기고 그 자리에 따로 그림)
// - 왼쪽: 고정 앱(처음엔 진짜 Dock 의 고정 앱 그대로) · 칸막이 · 고정 안 된 실행 중 앱 · 칸막이 · 휴지통
// - 실행 중인 앱은 아이콘 아래 점
// - 오른쪽: 지금 듣는 곡(누르면 재생 / 멈춤)
// - 아이콘 오른쪽 클릭: 고정 / 빼기 · 앞뒤로 옮기기 · Finder 에서 보기 · 종료
// - 진짜 Dock 숨기기는 따로 고름 (자동 숨기기 + 나타나기까지 아주 오래 걸리게, 끄면 원래 값으로)
import Cocoa

@MainActor
final class DockBar {
    static let shared = DockBar()
    private let d = UserDefaults.standard

    /// 도구함이 넣어 줌: 앱 열기 (Dock 클릭과 같음 — 내려 둔 창 올리기 등)
    var open: (String) -> Void = { _ in }
    /// 지금 듣는 곡 칸: 플레이어 창 올리기 / 접기
    var onToggleWindow: () -> Void = {}
    var isWindowOpen: () -> Bool = { false }

    /// 그 앱의 앞 창이 화면에 떠 있는지 (내려 둔 창 · 창 없음이면 false)
    static func hasShownFocusedWindow(_ pid: pid_t) -> Bool {
        guard AXIsProcessTrusted() else { return false }
        let ax = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(ax, 0.3)
        var f: CFTypeRef?
        guard AXUIElementCopyAttributeValue(ax, kAXFocusedWindowAttribute as CFString, &f) == .success, let w = f else {
            // 앞 창을 못 알려 주는 앱(터미널 등): 이 데스크탑에 그 앱의 보통 창이 떠 있으면 '떠 있음'
            let wins = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
            return wins.contains { w in
                (w[kCGWindowOwnerPID as String] as? pid_t) == pid && (w[kCGWindowLayer as String] as? Int) == 0
                    && ((w[kCGWindowBounds as String] as? [String: CGFloat])?["Height"] ?? 0) > 150
            }
        }
        var m: CFTypeRef?
        AXUIElementCopyAttributeValue(w as! AXUIElement, kAXMinimizedAttribute as CFString, &m)
        return (m as? Bool) != true
    }

    /// 아이콘 누르기: 이미 맨 앞 앱이면 그 앞 창을 Dock 으로 내림 (한 번 더 누르면 내려감), 아니면 열기 / 앞으로
    func click(_ id: String) {
        // 맨 앞 앱이고 앞 창이 실제로 떠 있을 때만 내림 — 창을 내린 뒤에도 그 앱이 '맨 앞'으로 남아 있어서,
        // 그때 누르면 다시 올려야 함 (예전엔 또 내리려다 아무 일도 안 일어났음)
        if let front = NSWorkspace.shared.frontmostApplication, front.bundleIdentifier == id, Self.hasShownFocusedWindow(front.processIdentifier) {
            FavBar.setMinimized(pid: front.processIdentifier, true, only: nil)
            Spaces.forgetMinimized()
            return
        }
        open(id)
    }

    var enabled: Bool {
        get { d.bool(forKey: "dockBar") }
        set { d.set(newValue, forKey: "dockBar"); newValue ? show() : hide(); FavBar.onChangeFn() }
    }

    /// 고정 앱 (처음엔 진짜 Dock 의 고정 앱)
    var pinned: [String] {
        get { d.stringArray(forKey: "dockBarApps") ?? Self.systemDockApps() }
        set { d.set(newValue, forKey: "dockBarApps"); refresh() }
    }

    static func systemDockApps() -> [String] {
        guard let items = CFPreferencesCopyAppValue("persistent-apps" as CFString, "com.apple.dock" as CFString) as? [[String: Any]] else { return [] }
        var out: [String] = []
        for item in items {
            guard let tile = item["tile-data"] as? [String: Any] else { continue }
            var id = tile["bundle-identifier"] as? String
            if id == nil, let f = tile["file-data"] as? [String: Any], let s = f["_CFURLString"] as? String, let u = URL(string: s) {
                id = Bundle(url: u)?.bundleIdentifier
            }
            if let id, !out.contains(id) { out.append(id) }
        }
        return out
    }

    private var panel: NSPanel?
    private var view: DockBarView?
    private var obs: [NSObjectProtocol] = []
    private var timer: Timer?
    private var gameHidden = false

    func start() { if enabled { show() } }

    func show() {
        if panel == nil {
            let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 400, height: DockBarView.barH),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = true
            // 보통은 다른 앱 창 뒤 (지금 쓰는 창이 막대를 덮음) — 마우스를 화면 바닥에 대면 맨 앞으로 (raise)
            p.level = .normal
            p.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
            p.hidesOnDeactivate = false
            p.isMovable = false
            let v = DockBarView(bar: self)
            p.contentView = v
            panel = p
            view = v
            let wc = NSWorkspace.shared.notificationCenter
            for n in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification,
                      NSWorkspace.didActivateApplicationNotification, NSWorkspace.didHideApplicationNotification,
                      NSWorkspace.didUnhideApplicationNotification] {
                obs.append(wc.addObserver(forName: n, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.refresh() }
                })
            }
            obs.append(NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.place() }
            })
            // 화면 바닥에 마우스가 닿으면 막대를 앞으로
            mouseMon = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { [weak self] _ in
                MainActor.assumeIsolated { self?.checkEdge() }
            }
            // 시계 · 지금 듣는 곡
            let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.view?.tick() } }
            RunLoop.main.add(t, forMode: .common)
            timer = t
        }
        refresh()
        if !gameHidden { panel?.orderBack(nil) }
    }

    // MARK: 앞으로 · 뒤로

    private var mouseMon: Any?
    private(set) var raised = false
    private func checkEdge() {
        guard !raised, !gameHidden, let p = panel, let s = NSScreen.screens.first else { return }
        let m = NSEvent.mouseLocation
        // 창에 가려져 있을 땐 화면 맨 아래 2pt 에 닿을 때만 앞으로 (가려진 막대 자리 위쪽은 앱 화면으로 씀)
        guard m.y <= s.frame.minY + 2, m.x >= p.frame.minX, m.x <= p.frame.maxX else { return }
        raise()
    }
    func raise() {
        guard let p = panel else { return }
        raised = true
        p.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.dockWindow)))
        p.orderFrontRegardless()
    }
    /// 마우스가 막대를 떠나면 다시 창들 뒤로 (메뉴가 열려 있으면 닫힌 뒤에)
    func lower() {
        guard raised, let p = panel else { return }
        if MenuWatch.open || NSMouseInRect(NSEvent.mouseLocation, p.frame, false) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.lower() }
            return
        }
        raised = false
        p.level = .normal
        p.orderBack(nil)
    }

    func hide() {
        panel?.orderOut(nil)
        timer?.invalidate(); timer = nil
        obs.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0); NotificationCenter.default.removeObserver($0) }
        obs = []
        if let m = mouseMon { NSEvent.removeMonitor(m); mouseMon = nil }
        raised = false
        panel = nil; view = nil
    }

    /// 게임이 맨 앞이면 숨김 (자주 쓰는 앱 막대와 같은 규칙)
    func setGameHidden(_ h: Bool) {
        gameHidden = h
        guard enabled, let p = panel else { return }
        h ? p.orderOut(nil) : p.orderBack(nil)
    }

    /// 고정 안 된 실행 중 앱 (보통 앱만, 도구함 자신은 뺌)
    func runningExtras() -> [String] {
        let pin = Set(pinned)
        var out: [String] = []
        for a in NSWorkspace.shared.runningApplications where a.activationPolicy == .regular {
            guard let id = a.bundleIdentifier, id != Bundle.main.bundleIdentifier, !pin.contains(id), !out.contains(id) else { continue }
            out.append(id)
        }
        return out
    }

    func refresh() {
        guard let v = view else { return }
        v.rebuild()
        place()
    }

    /// 주 화면 아래 가운데 (진짜 Dock 이 보이면 그 위, 숨겼으면 화면 바닥 가까이)
    func place() {
        guard let p = panel, let v = view, let s = NSScreen.screens.first else { return }
        // 창은 막대보다 위 · 양옆으로 넉넉히 (아이콘이 커질 자리, 투명)
        let w = v.fittingWidth + v.sideRoom * 2
        let x = s.frame.midX - w / 2
        let y = s.visibleFrame.minY + 6
        p.setFrame(NSRect(x: x.rounded(), y: y.rounded(), width: w, height: v.barHeight + v.headroom), display: true)
    }

    // MARK: 알림 배지 (진짜 Dock 아이콘의 빨간 숫자 · 점을 손쉬운 사용으로 읽어 옴 — Dock 을 숨겨 둬도 읽힘)

    private var bundleOfPath: [String: String] = [:]
    func readBadges() -> [String: String] {
        guard AXIsProcessTrusted(), let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first else { return [:] }
        let ax = AXUIElementCreateApplication(dock.processIdentifier)
        AXUIElementSetMessagingTimeout(ax, 0.2)
        func attr(_ e: AXUIElement, _ a: String) -> CFTypeRef? { var v: CFTypeRef?; return AXUIElementCopyAttributeValue(e, a as CFString, &v) == .success ? v : nil }
        var out: [String: String] = [:]
        for list in (attr(ax, kAXChildrenAttribute) as? [AXUIElement]) ?? [] {
            for it in (attr(list, kAXChildrenAttribute) as? [AXUIElement]) ?? [] {
                guard let label = attr(it, "AXStatusLabel") as? String, !label.isEmpty,
                      let u = (attr(it, kAXURLAttribute) as? URL) ?? (attr(it, kAXURLAttribute) as? NSURL).map({ $0 as URL }) else { continue }
                let id = bundleOfPath[u.path] ?? Bundle(url: u)?.bundleIdentifier
                if let id { bundleOfPath[u.path] = id; out[id] = label }
            }
        }
        return out
    }

    // MARK: 진짜 Dock 숨기기

    /// 진짜 Dock 을 숨겨 뒀는지 (도구함이 숨긴 경우만)
    var systemDockHidden: Bool { d.bool(forKey: "dockBarHidSystem") }

    func setSystemDockHidden(_ on: Bool) {
        guard on != systemDockHidden else { return }
        let dock = "com.apple.dock" as CFString
        if on {
            // 원래 값 기억 (없던 값은 nil 로)
            d.set(CFPreferencesCopyAppValue("autohide" as CFString, dock) as? Bool, forKey: "dockBarPrevAutohide")
            d.set(CFPreferencesCopyAppValue("autohide-delay" as CFString, dock) as? Double, forKey: "dockBarPrevDelay")
            CFPreferencesSetAppValue("autohide" as CFString, true as CFBoolean, dock)
            CFPreferencesSetAppValue("autohide-delay" as CFString, 1000.0 as CFNumber, dock)
        } else {
            let a = d.object(forKey: "dockBarPrevAutohide") as? Bool
            let dl = d.object(forKey: "dockBarPrevDelay") as? Double
            CFPreferencesSetAppValue("autohide" as CFString, a.map { $0 as CFBoolean }, dock)
            CFPreferencesSetAppValue("autohide-delay" as CFString, dl.map { $0 as CFNumber }, dock)
        }
        CFPreferencesAppSynchronize(dock)
        d.set(on, forKey: "dockBarHidSystem")
        FavBar.onChangeFn()
        // Dock 을 다시 켜야 새 값을 읽음 (잠깐 사라졌다 다시 나옴)
        let t = Process()
        t.executableURL = URL(fileURLWithPath: "/usr/bin/killall")
        t.arguments = ["Dock"]
        try? t.run()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.place() }
    }

    // MARK: 메뉴

    func menuItem() -> NSMenuItem {
        let item = NSMenuItem(title: "Dock 대신 막대", action: nil, keyEquivalent: "")
        item.state = enabled ? .on : .off
        let m = NSMenu()
        let on = Item(enabled ? "끄기" : "켜기 (화면 아래 가운데)") { [unowned self] in enabled.toggle() }
        m.addItem(on)
        let hid = Item("진짜 Dock 숨기기") { [unowned self] in setSystemDockHidden(!systemDockHidden) }
        hid.state = systemDockHidden ? .on : .off
        hid.toolTip = "macOS Dock 을 자동 숨기기로 바꾸고 나타나기까지 아주 오래 걸리게 해요. 다시 누르면 원래 설정으로 돌아가요."
        m.addItem(hid)
        m.addItem(.separator())
        m.addItem(Item("고정 앱을 진짜 Dock 과 같게 되돌리기") { [unowned self] in
            d.removeObject(forKey: "dockBarApps"); refresh()
        })
        item.submenu = m
        return item
    }

    func appMenu(_ id: String) -> NSMenu {
        let m = NSMenu()
        m.autoenablesItems = false
        var list = pinned
        let isPinned = list.contains(id)
        let run = NSWorkspace.shared.runningApplications.first { $0.bundleIdentifier == id }
        m.addItem(Item("열기") { [unowned self] in open(id) })
        if isPinned, let i = list.firstIndex(of: id) {
            let l = Item("왼쪽으로 옮기기") { [unowned self] in list.swapAt(i, i - 1); pinned = list }
            l.isEnabled = i > 0
            m.addItem(l)
            let r = Item("오른쪽으로 옮기기") { [unowned self] in list.swapAt(i, i + 1); pinned = list }
            r.isEnabled = i < list.count - 1
            m.addItem(r)
            m.addItem(Item("막대에서 빼기") { [unowned self] in pinned = list.filter { $0 != id } })
        } else {
            m.addItem(Item("막대에 고정") { [unowned self] in pinned = list + [id] })
        }
        if let u = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
            m.addItem(Item("Finder 에서 보기") { NSWorkspace.shared.activateFileViewerSelecting([u]) })
        }
        if let run {
            m.addItem(.separator())
            m.addItem(Item(run.isHidden ? "보이기" : "가리기") { if run.isHidden { _ = run.unhide() } else { _ = run.hide() } })
            m.addItem(Item("종료") { run.terminate() })
        }
        return m
    }
}

// MARK: 화면

@MainActor
final class DockBarView: NSView {
    static let icon: CGFloat = 42
    static let gap: CGFloat = 4
    static let pad: CGFloat = 8
    static let barH: CGFloat = icon + pad * 2 + 4

    private weak var bar: DockBar?
    private let bg = NSVisualEffectView()
    /// 막대 배경이 화면에서 차지하는 자리
    var barRectOnScreen: NSRect {
        guard let w = window else { return .zero }
        return w.convertToScreen(convert(bg.frame, to: nil))
    }
    private var cells: [NSView] = []
    let now = DockNowPlaying()
    private(set) var fittingWidth: CGFloat = 200

    init(bar: DockBar) {
        self.bar = bar
        super.init(frame: .zero)
        wantsLayer = true
        bg.material = .hudWindow
        bg.blendingMode = .behindWindow
        bg.state = .active
        bg.wantsLayer = true
        bg.layer?.cornerRadius = 18
        bg.layer?.masksToBounds = true
        bg.layer?.borderWidth = 0.5
        bg.layer?.borderColor = NSColor.white.withAlphaComponent(0.18).cgColor
        addSubview(bg)
        addSubview(now)
        now.onToggleWindow = { [weak bar] in bar?.onToggleWindow() }
        now.isWindowOpen = { [weak bar] in bar?.isWindowOpen() ?? false }
    }
    required init?(coder: NSCoder) { fatalError() }

    func rebuild() {
        guard let bar else { return }
        cells.forEach { $0.removeFromSuperview() }
        cells = []
        let runningIDs = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        func add(_ id: String) {
            let c = DockAppCell(id: id, running: runningIDs.contains(id), front: id == front)
            c.onClick = { [weak bar] in bar?.click(id) }
            c.makeMenu = { [weak bar] in bar?.appMenu(id) ?? NSMenu() }
            cells.append(c)
        }
        let pins = bar.pinned.filter { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil }
        pins.forEach(add)
        let extras = bar.runningExtras()
        if !extras.isEmpty {
            let dv = DockDivider()
            dv.toolTip = "왼쪽: 고정한 앱 · 오른쪽: 고정 안 했지만 켜져 있는 앱 (오른쪽 클릭 › 막대에 고정)"
            cells.append(dv)
        }
        extras.forEach(add)
        cells.append(DockDivider())
        cells.append(DockTrashCell())
        cells.forEach(addSubview)
        tick()
    }

    private var tickN = 0
    func tick() {
        if UserDefaults.standard.bool(forKey: "dockBarDump"), let w = window {
            UserDefaults.standard.removeObject(forKey: "dockBarDump")
            let lines = cells.compactMap { c -> String? in
                guard let a = c as? DockAppCell else { return nil }
                let r = w.convertToScreen(convert(a.frame, to: nil))
                return "\(a.id) \(Int(r.midX)) \(Int(r.midY))"
            }
            try? lines.joined(separator: "\n").write(toFile: NSHomeDirectory() + "/MyLauncher/dock-cells.txt", atomically: true, encoding: .utf8)
        }
        if let t = UserDefaults.standard.string(forKey: "dockBarTestClick") { UserDefaults.standard.removeObject(forKey: "dockBarTestClick"); bar?.click(t) }
        now.update()
        tickN += 1
        if tickN % 2 == 1, let bar {
            let b = bar.readBadges()
            for c in cells { (c as? DockAppCell)?.badge = b[(c as! DockAppCell).id] }
        }
        layoutAll()
    }

    /// 아이콘 크기: 화면보다 넓어지면 진짜 Dock 처럼 줄임 (최소 28)
    private var iconSize: CGFloat = DockBarView.icon
    private(set) var barHeight: CGFloat = DockBarView.barH
    /// 마우스를 올리면 커지는 만큼의 빈 자리 (창 위 · 양옆, 투명이라 클릭은 아래로 통과)
    static let maxGrow: CGFloat = 0.5
    var headroom: CGFloat { (iconSize * Self.maxGrow).rounded(.up) + 4 }
    /// 화면 밖으로 넘지 않게: 화면 폭에서 막대를 뺀 나머지 반까지만
    var sideRoom: CGFloat {
        let sw = NSScreen.screens.first?.frame.width ?? 1600
        return max(0, min((iconSize * 1.6).rounded(.up), ((sw - fittingWidth) / 2).rounded(.down)))
    }

    // 막대 자체 배치 (안 커진 상태) — 커지는 건 magnify() 에서 이걸 바탕으로
    private var baseX: [CGFloat] = []
    private var baseY: CGFloat = 0
    private var nowX: CGFloat = 0
    private var nowY: CGFloat = 0
    private var inner: CGFloat = 40

    private func layoutAll() {
        // 화면 폭의 72% 안으로 (노트북에서 너무 넓지 않게) — 넘치면 아이콘을 줄임, 마우스를 대면 커져서 보임
        let maxW = (NSScreen.screens.first?.frame.width ?? 1600) * 0.72
        let icons = CGFloat(cells.filter { !($0 is DockDivider) }.count)
        let divs = CGFloat(cells.filter { $0 is DockDivider }.count)
        let fixed = Self.pad * 2 + divs * (9 + Self.gap) + (now.isHidden ? 0 : now.width + Self.gap + 4) + 2
        let fit = icons > 0 ? (maxW - fixed) / icons - Self.gap : Self.icon
        iconSize = max(24, min(Self.icon, fit.rounded(.down)))
        // 높이도 아이콘 크기에 맞춤 (아이콘이 작아지면 막대도 얇게) — 아래 4 는 실행 중 점 자리
        inner = max(iconSize, now.isHidden ? 28 : 36)
        let vpad: CGFloat = 6
        let h = inner + vpad * 2 + 4
        var x = Self.pad
        let base = vpad + 4
        baseY = base + (inner - iconSize) / 2
        baseX = []
        for c in cells {
            baseX.append(x)
            x += (c is DockDivider ? 9 : iconSize) + Self.gap
        }
        if !now.isHidden {
            x += 4
            nowX = x; nowY = base
            x += now.width + Self.gap
        }
        x += Self.pad - Self.gap
        let w = x
        if abs(w - fittingWidth) > 0.5 || abs(h - barHeight) > 0.5 {
            fittingWidth = w
            barHeight = h
            bar?.place()
        }
        magnify()
    }

    // MARK: 마우스를 대면 커지기 (진짜 Dock 처럼 가까운 아이콘일수록 크게, 옆 아이콘은 비켜 줌)

    private var mouseX: CGFloat?
    private var scales: [CGFloat] = []
    private var anim: Timer?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with e: NSEvent) {
        track(e)
    }
    override func mouseMoved(with e: NSEvent) { track(e) }
    override func mouseExited(with e: NSEvent) { mouseX = nil; startAnim(); DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in self?.bar?.lower() } }
    private func track(_ e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        // 막대 위 빈 자리(커질 때 쓰는 곳) 높이까지만 '막대 위'로 침
        mouseX = p.y <= barHeight + headroom ? p.x - sideRoom : nil
        // 보이는 막대 위에 마우스가 올라오면 바로 맨 앞으로 (화면 바닥까지 갈 필요 없이)
        if p.y <= barHeight, bg.frame.contains(p), bar?.raised == false { bar?.raise() }
        startAnim()
    }

    private func target(_ i: Int) -> CGFloat {
        guard let mx = mouseX, i < cells.count, !(cells[i] is DockDivider) else { return 1 }
        let center = baseX[i] + iconSize / 2
        let d = abs(mx - center) / (iconSize * 2.4)
        guard d < 1 else { return 1 }
        return 1 + Self.maxGrow * CGFloat(cos(Double(d) * .pi / 2))
    }

    private func startAnim() {
        guard anim == nil else { return }
        let t = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.step() } }
        RunLoop.main.add(t, forMode: .common)
        anim = t
    }

    /// 한 칸씩 목표 크기로 다가감 (부드럽게) — 다 닿으면 멈춤
    private func step() {
        if scales.count != cells.count { scales = Array(repeating: 1, count: cells.count) }
        var moving = false
        for i in cells.indices {
            let t = target(i)
            let d = t - scales[i]
            if abs(d) > 0.002 { scales[i] += d * 0.2; moving = true } else { scales[i] = t }
        }
        magnify()
        if !moving { anim?.invalidate(); anim = nil }
    }

    private func magnify() {
        if scales.count != cells.count { scales = Array(repeating: 1, count: cells.count) }
        guard baseX.count == cells.count else { return }
        let extra = cells.indices.map { cells[$0] is DockDivider ? 0 : (scales[$0] - 1) * iconSize }
        let total = extra.reduce(0, +)
        let sr = sideRoom
        var shift = -total / 2
        for (i, c) in cells.enumerated() {
            let w = c is DockDivider ? 9 : iconSize * scales[i]
            c.frame = NSRect(x: (sr + baseX[i] + shift).rounded(), y: baseY, width: w, height: c is DockDivider ? iconSize : w)
            shift += extra[i]
        }
        if !now.isHidden { now.frame = NSRect(x: sr + nowX + total / 2, y: nowY, width: now.width, height: inner) }
        bg.frame = NSRect(x: sr - total / 2, y: 0, width: fittingWidth + total, height: barHeight)
        bg.layer?.cornerRadius = min(18, barHeight / 3.2)
        updateLabel()
    }

    // MARK: 이름 말풍선 (마우스가 올라간 아이콘 위)

    private var labelPanel: NSPanel?
    private let labelText = NSTextField(labelWithString: "")
    private func updateLabel() {
        let sr = sideRoom
        guard let mx = mouseX, let win = window,
              let c = cells.first(where: { c in
                  guard c is DockAppCell || c is DockTrashCell else { return false }
                  return mx + sr >= c.frame.minX - Self.gap / 2 && mx + sr <= c.frame.maxX + Self.gap / 2
              }) else { labelPanel?.orderOut(nil); return }
        let text = (c as? DockAppCell)?.name ?? "휴지통"
        if labelPanel == nil {
            let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = true
            p.ignoresMouseEvents = true
            p.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.dockWindow)) + 1)
            p.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
            let v = NSVisualEffectView()
            v.material = .hudWindow; v.blendingMode = .behindWindow; v.state = .active
            v.wantsLayer = true; v.layer?.masksToBounds = true
            v.layer?.borderWidth = 0.5; v.layer?.borderColor = NSColor.white.withAlphaComponent(0.18).cgColor
            labelText.font = .systemFont(ofSize: 13, weight: .medium)
            labelText.textColor = .white
            v.addSubview(labelText)
            p.contentView = v
            labelPanel = p
        }
        guard let p = labelPanel, let v = p.contentView else { return }
        if labelText.stringValue != text { labelText.stringValue = text }
        let ts = labelText.attributedStringValue.size()
        let w = ceil(ts.width) + 24, h: CGFloat = 26
        labelText.frame = NSRect(x: 12, y: (h - ceil(ts.height)) / 2 - 1, width: ceil(ts.width) + 2, height: ceil(ts.height) + 2)
        v.layer?.cornerRadius = h / 2
        let top = win.convertToScreen(convert(c.frame, to: nil))
        p.setFrame(NSRect(x: (top.midX - w / 2).rounded(), y: (top.maxY + 8).rounded(), width: w, height: h), display: true)
        if !p.isVisible { p.orderFrontRegardless() }
    }
}

/// 앱 아이콘 칸: 누르면 열기, 오른쪽 클릭은 메뉴, 이름 풍선 (커지기는 막대 전체가 마우스 위치를 보고 함)
@MainActor
final class DockAppCell: NSView {
    // 도구함이 앞에 없어도 첫 클릭부터 먹게 (없으면 첫 클릭은 창을 깨우는 데만 쓰여 두 번 눌러야 했음)
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    let id: String
    /// 앱 이름 (마우스를 대면 위에 말풍선으로 — 진짜 Dock 처럼)
    private(set) var name = ""
    var onClick: (() -> Void)?
    var makeMenu: (() -> NSMenu)?
    private let img = NSImageView()
    private let dot = NSView()
    private let badgeView = NSTextField(labelWithString: "")
    /// 알림 배지 글자 (숫자 · • · nil 이면 없음)
    var badge: String? {
        didSet {
            guard badge != oldValue else { return }
            badgeView.isHidden = badge == nil
            badgeView.stringValue = badge == "•" ? "" : (badge ?? "")
            needsLayout = true
        }
    }

    init(id: String, running: Bool, front: Bool) {
        self.id = id
        super.init(frame: .zero)
        wantsLayer = true
        if let u = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
            img.image = NSWorkspace.shared.icon(forFile: u.path)
            name = FileManager.default.displayName(atPath: u.path).replacingOccurrences(of: ".app", with: "")
        } else if let r = NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == id }) {
            // 설치 위치를 못 찾는 앱(임시 폴더에서 켠 앱 등)은 실행 중인 앱의 아이콘 · 이름으로
            img.image = r.icon ?? r.bundleURL.map { NSWorkspace.shared.icon(forFile: $0.path) }
            name = r.localizedName ?? id
        }
        img.imageScaling = .scaleProportionallyUpOrDown
        img.wantsLayer = true
        addSubview(img)
        dot.wantsLayer = true
        dot.layer?.cornerRadius = 2
        dot.layer?.backgroundColor = (front ? NSColor.white : NSColor.white.withAlphaComponent(0.6)).cgColor
        dot.isHidden = !running
        addSubview(dot)
        badgeView.wantsLayer = true
        badgeView.layer?.backgroundColor = NSColor.systemRed.cgColor
        badgeView.layer?.masksToBounds = true
        badgeView.textColor = .white
        badgeView.alignment = .center
        badgeView.font = .systemFont(ofSize: 10, weight: .semibold)
        badgeView.isHidden = true
        addSubview(badgeView)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        img.frame = bounds.insetBy(dx: 2, dy: 2).offsetBy(dx: 0, dy: 2)
        dot.frame = NSRect(x: bounds.midX - 2, y: -5, width: 4, height: 4)
        // 배지: 오른쪽 위 빨간 동그라미 (글자가 길면 옆으로 늘어남), 아이콘 크기에 맞춰
        let bh = max(12, (bounds.width * 0.36).rounded())
        badgeView.font = .systemFont(ofSize: bh * 0.66, weight: .semibold)
        let tw = badgeView.stringValue.isEmpty ? 0 : badgeView.attributedStringValue.size().width
        let bw = max(bh, tw + bh * 0.6)
        badgeView.frame = NSRect(x: bounds.maxX - bw + bh * 0.2, y: bounds.maxY - bh + bh * 0.15, width: bw, height: bh)
        badgeView.layer?.cornerRadius = bh / 2
    }

    private var pressed = false
    override func mouseDown(with e: NSEvent) {
        img.alphaValue = 0.6
        pressed = true
    }
    override func mouseUp(with e: NSEvent) {
        img.alphaValue = 1
        guard pressed else { return }
        pressed = false
        // 누르는 사이 커지기 애니메이션으로 칸이 조금 움직여도 '눌렀다'로 침 (넉넉히 10pt)
        let pt = convert(e.locationInWindow, from: nil)
        let inside = bounds.insetBy(dx: -10, dy: -10).contains(pt)
        if inside { onClick?() }
    }
    override func rightMouseDown(with e: NSEvent) {
        guard let m = makeMenu?() else { return }
        NSMenu.popUpContextMenu(m, with: e, for: self)
    }
}

/// 칸막이: 왼쪽 = 고정한 앱, 오른쪽 = 고정 안 했지만 켜져 있는 앱 (진짜 Dock 과 같음) · 맨 끝 칸막이 뒤는 휴지통
final class DockDivider: NSView {
    override func draw(_ r: NSRect) {
        NSColor.white.withAlphaComponent(0.25).setFill()
        NSRect(x: bounds.midX - 0.5, y: 6, width: 1, height: bounds.height - 12).fill()
    }
}

/// 휴지통: 누르면 Finder 에서 휴지통 열기
@MainActor
final class DockTrashCell: NSView {
    // 도구함이 앞에 없어도 첫 클릭부터 먹게 (없으면 첫 클릭은 창을 깨우는 데만 쓰여 두 번 눌러야 했음)
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    private let img = NSImageView()
    override init(frame: NSRect) {
        super.init(frame: frame)
        img.imageScaling = .scaleProportionallyUpOrDown
        addSubview(img)
        toolTip = "휴지통"
        update()
    }
    required init?(coder: NSCoder) { fatalError() }
    private func update() {
        let trash = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash")
        let full = ((try? FileManager.default.contentsOfDirectory(atPath: trash.path)) ?? []).contains { $0 != ".DS_Store" }
        img.image = NSImage(named: full ? NSImage.trashFullName : NSImage.trashEmptyName)
    }
    override func layout() { super.layout(); img.frame = bounds.insetBy(dx: 2, dy: 2).offsetBy(dx: 0, dy: 2) }
    override func mouseUp(with e: NSEvent) {
        let trash = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash")
        NSWorkspace.shared.open(trash)
    }
}

/// 지금 듣는 곡 (YouTube Music): 앨범 사진 · 제목 — 가수, 아래 줄에 이전 · 재생 · 다음 · 반복 · 소리 · 크게 보기
@MainActor
final class DockNowPlaying: NSView {
    // 도구함이 앞에 없어도 첫 클릭부터 먹게 (없으면 첫 클릭은 창을 깨우는 데만 쓰여 두 번 눌러야 했음)
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    private let art = NSImageView()
    private let title = NSTextField(labelWithString: "")
    private var buttons: [(String, NSButton)] = []
    private var artFor = ""
    let width: CGFloat = 196
    /// 플레이어 창 올리기 / 접기 (도구함이 넣어 줌)
    var onToggleWindow: (() -> Void)?
    var isWindowOpen: (() -> Bool)?
    private var volPop: NSPopover?

    override init(frame: NSRect) {
        super.init(frame: frame)
        art.imageScaling = .scaleProportionallyUpOrDown
        art.wantsLayer = true
        art.layer?.cornerRadius = 6
        art.layer?.masksToBounds = true
        title.lineBreakMode = .byTruncatingTail
        title.maximumNumberOfLines = 1
        addSubview(art)
        addSubview(title)
        for (key, sym, tip) in [("prev", "backward.fill", "이전 곡"), ("playPause", "play.fill", "재생 / 멈춤"), ("next", "forward.fill", "다음 곡"),
                                ("repeat", "repeat", "반복"), ("mute", "speaker.wave.2.fill", "소리 끄기 / 켜기"),
                                ("window", "chevron.up", "플레이어 창 올리기")] {
            let b = DockButton(image: NSImage(systemSymbolName: sym, accessibilityDescription: tip) ?? NSImage(), target: self, action: #selector(tap(_:)))
            b.isBordered = false
            b.contentTintColor = .white
            b.toolTip = tip
            b.identifier = NSUserInterfaceItemIdentifier(key)
            b.imageScaling = .scaleProportionallyDown
            addSubview(b)
            buttons.append((key, b))
        }
        isHidden = true
    }
    required init?(coder: NSCoder) { fatalError() }

    @objc private func tap(_ b: NSButton) {
        guard let key = b.identifier?.rawValue else { return }
        if key == "window" { onToggleWindow?(); DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in self?.update() }; return }
        if key == "mute" { showVolume(b); return }
        // 음악이 아직 안 켜졌으면 어떤 단추든 플레이어 창을 열어 음악부터 켬
        guard let m = YTMusic.shared, m.isActive, m.state.map({ !$0.title.isEmpty }) == true else {
            onToggleWindow?(); DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in self?.update() }; return
        }
        m.press(key)
        // 단추 그림(재생 ↔ 멈춤 · 반복)을 1초 기다리지 않고 바로
        for t in [0.25, 0.6] { DispatchQueue.main.asyncAfter(deadline: .now() + t) { [weak self] in self?.update() } }
    }

    private func button(_ k: String) -> NSButton? { buttons.first { $0.0 == k }?.1 }

    /// 소리 단추: 세로 밀대 + 소리 끄기
    private func showVolume(_ b: NSButton) {
        if let p = volPop, p.isShown { p.close(); return }
        let vc = NSViewController()
        let v = NSView(frame: NSRect(x: 0, y: 0, width: 44, height: 150))
        let sl = NSSlider(value: YTMusic.shared?.state?.volume ?? 100, minValue: 0, maxValue: 100, target: self, action: #selector(volChanged(_:)))
        sl.isVertical = true
        sl.isContinuous = true
        sl.frame = NSRect(x: 12, y: 34, width: 20, height: 108)
        let mute = DockButton(image: NSImage(systemSymbolName: "speaker.slash", accessibilityDescription: "소리 끄기") ?? NSImage(), target: self, action: #selector(muteTap))
        mute.isBordered = false
        mute.toolTip = "소리 끄기 / 켜기"
        mute.frame = NSRect(x: 10, y: 6, width: 24, height: 22)
        v.addSubview(sl); v.addSubview(mute)
        vc.view = v
        let p = NSPopover()
        p.behavior = .transient
        p.contentViewController = vc
        p.show(relativeTo: b.bounds, of: b, preferredEdge: .maxY)
        volPop = p
    }
    @objc private func volChanged(_ s: NSSlider) {
        YTMusic.shared?.setVolume(s.doubleValue.rounded())   // 0 보다 크면 소리 끄기도 저절로 풀림
    }
    @objc private func muteTap() { YTMusic.shared?.press("mute") }

    /// 소리 단추 위에서 휠: 5% 씩
    override func scrollWheel(with e: NSEvent) {
        guard let b = button("mute"), b.frame.insetBy(dx: -6, dy: -6).contains(convert(e.locationInWindow, from: nil)),
              let m = YTMusic.shared, let v = m.state?.volume else { super.scrollWheel(with: e); return }
        let dy = e.hasPreciseScrollingDeltas ? e.scrollingDeltaY / 4 : e.scrollingDeltaY
        guard abs(dy) >= 0.5 else { return }
        m.setVolume(max(0, min(100, (v + (dy > 0 ? 5 : -5)).rounded())))
        update()
    }

    func update() {
        isHidden = false
        guard let m = YTMusic.shared, m.isActive, let s = m.state, !s.title.isEmpty else {
            // 음악이 아직 안 켜졌거나(플레이어 창을 접어 둔 채 도구함을 켬) 곡 정보가 없을 때도 칸은 보여 줌 — ⌃ · ▶ 로 열 수 있게
            let t = NSAttributedString(string: "YouTube Music", attributes: [.font: NSFont.systemFont(ofSize: 12, weight: .semibold), .foregroundColor: NSColor.white.withAlphaComponent(0.8)])
            if title.attributedStringValue != t { title.attributedStringValue = t }
            title.toolTip = "⌃ 나 ▶ 를 누르면 플레이어 창이 열려요"
            artFor = ""
            art.image = NSImage(systemSymbolName: "music.note", accessibilityDescription: nil)
            button("playPause")?.image = NSImage(systemSymbolName: "play.fill", accessibilityDescription: nil)
            button("window")?.image = NSImage(systemSymbolName: "chevron.up", accessibilityDescription: nil)
            button("window")?.toolTip = "플레이어 창 올리기"
            return
        }
        let t = NSMutableAttributedString(string: s.title, attributes: [.font: NSFont.systemFont(ofSize: 12, weight: .semibold), .foregroundColor: NSColor.white])
        if !s.byline.isEmpty {
            t.append(NSAttributedString(string: "  " + s.byline, attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.white.withAlphaComponent(0.6)]))
        }
        if title.attributedStringValue != t { title.attributedStringValue = t }
        title.toolTip = s.byline.isEmpty ? s.title : "\(s.title)\n\(s.byline)"
        button("playPause")?.image = NSImage(systemSymbolName: s.playing == true ? "pause.fill" : "play.fill", accessibilityDescription: nil)
        button("repeat")?.image = NSImage(systemSymbolName: s.repeatOne ? "repeat.1" : "repeat", accessibilityDescription: nil)
        button("repeat")?.contentTintColor = s.repeatOn ? .controlAccentColor : .white
        let vs = s.muted || s.volume == 0 ? "speaker.slash.fill" : s.volume < 34 ? "speaker.wave.1.fill" : s.volume < 67 ? "speaker.wave.2.fill" : "speaker.wave.3.fill"
        button("mute")?.image = NSImage(systemSymbolName: vs, accessibilityDescription: nil)
        button("mute")?.toolTip = "소리 \(Int(s.volume))% — 누르면 조절, 휠로도 바꿔요"
        let open = isWindowOpen?() == true
        button("window")?.image = NSImage(systemSymbolName: open ? "chevron.down" : "chevron.up", accessibilityDescription: nil)
        button("window")?.toolTip = open ? "플레이어 창 접기 (음악은 계속 나와요)" : "플레이어 창 올리기"
        if s.artURL != artFor, let u = URL(string: s.artURL) {
            artFor = s.artURL
            URLSession.shared.dataTask(with: u) { [weak self] data, _, _ in
                guard let data, let im = NSImage(data: data) else { return }
                DispatchQueue.main.async { if self?.artFor == s.artURL { self?.art.image = im } }
            }.resume()
        }
    }

    override func layout() {
        super.layout()
        let h = bounds.height
        art.frame = NSRect(x: 0, y: 0, width: h, height: h)
        let x0 = h + 8, w = bounds.width - x0
        title.frame = NSRect(x: x0, y: h - 16, width: w, height: 16)
        // 아래 줄: 단추 6개를 고르게 (재생 단추만 조금 크게)
        let bh = min(18, h - 18), step = w / CGFloat(buttons.count)
        for (i, (k, b)) in buttons.enumerated() {
            let sz = k == "playPause" ? bh : bh - 3
            b.frame = NSRect(x: x0 + step * CGFloat(i) + (step - sz) / 2, y: max(0, (h - 18 - sz) / 2), width: sz, height: sz)
        }
    }
}

/// 첫 클릭부터 먹는 단추
final class DockButton: NSButton {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

