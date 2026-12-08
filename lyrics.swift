// 가사 창: 노래에 맞춰 지금 줄을 따라가고(시간 붙은 가사가 있을 때), 고른 언어로 줄마다 번역을 아래에 달아 줌
// · 시간 붙은 가사: LRCLIB(lrclib.net, 무료 공개 가사 모음)에서 곡 제목·아티스트·길이로 찾음
// · 없으면 YouTube Music 가사 탭의 가사를 그대로 (따라가기 없음)
// · 번역: macOS 에 들어 있는 Apple 번역(기기 안에서 처리, 처음 한 번 언어 데이터 내려받기)
import Cocoa
import SwiftUI
import Translation
import NaturalLanguage

/// 번역할 언어 목록 (코드, 이름)
let lyricsLanguages: [(String, String)] = [
    ("", "번역 안 함"),
    ("ko", "한국어"),
    ("en", "English"),
    ("ja", "日本語"),
    ("zh-Hans", "中文(简体)"),
    ("zh-Hant", "中文(繁體)"),
    ("es", "Español"),
    ("fr", "Français"),
    ("de", "Deutsch"),
    ("vi", "Tiếng Việt"),
    ("th", "ไทย"),
]

// MARK: - LRCLIB (시간 붙은 가사)

enum LRCLib {
    struct Synced { let lines: [String]; let times: [Double] }

    /// "[01:02.34] 가사" 형식을 줄·시간으로
    static func parse(_ lrc: String) -> Synced? {
        var lines: [String] = [], times: [Double] = []
        let re = try! NSRegularExpression(pattern: #"\[(\d+):(\d+(?:\.\d+)?)\]"#)
        for raw in lrc.components(separatedBy: .newlines) {
            let ns = raw as NSString
            let ms = re.matches(in: raw, range: NSRange(location: 0, length: ns.length))
            guard let last = ms.last else { continue }
            let text = ns.substring(from: last.range.location + last.range.length).trimmingCharacters(in: .whitespaces)
            for m in ms {   // 한 줄에 시간이 여러 개 붙은 경우(후렴 반복)
                let min = Double(ns.substring(with: m.range(at: 1))) ?? 0
                let sec = Double(ns.substring(with: m.range(at: 2))) ?? 0
                times.append(min * 60 + sec)
                lines.append(text)
            }
        }
        guard !times.isEmpty else { return nil }
        let order = times.indices.sorted { times[$0] < times[$1] }
        return Synced(lines: order.map { lines[$0] }, times: order.map { times[$0] })
    }

    /// 제목 후보: "青と夏 - Ao To Natsu" → ["青と夏 - Ao To Natsu", "青と夏"], 괄호 부분 뺀 것도
    static func titleVariants(_ t: String) -> [String] {
        var out = [t]
        for sep in [" - ", " (", "（", " [", " feat", " ft."] {
            if let r = t.range(of: sep) { out.append(String(t[..<r.lowerBound]).trimmingCharacters(in: .whitespaces)) }
        }
        var seen = Set<String>()
        return out.filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    static func find(title: String, artist: String, duration: Double) async -> Synced? {
        // 제목 없이 가수 이름만으로 찾으면 그 가수의 아무 곡 가사가 붙어 버림
        guard !title.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        func norm(_ s: String) -> String { s.lowercased().filter { $0.isLetter || $0.isNumber } }
        for t in titleVariants(title) {
            var c = URLComponents(string: "https://lrclib.net/api/search")!
            c.queryItems = [URLQueryItem(name: "track_name", value: t)] + (artist.isEmpty ? [] : [URLQueryItem(name: "artist_name", value: artist)])
            var req = URLRequest(url: c.url!)
            req.setValue("MyLauncher/1.0 (macOS launcher)", forHTTPHeaderField: "User-Agent")
            req.timeoutInterval = 8
            guard let (data, _) = try? await URLSession.shared.data(for: req),
                  let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { continue }
            // 시간 붙은 가사가 있고, 곡 길이가 가장 비슷한 것 (4초 넘게 차이 나면 다른 버전으로 봄)
            let want = norm(t)
            let cands = arr.compactMap { o -> (Double, String)? in
                guard let lrc = o["syncedLyrics"] as? String, !lrc.isEmpty else { return nil }
                // 결과 곡 이름이 찾는 제목과 비슷할 때만 (한쪽이 다른 쪽을 포함)
                let got = norm(o["trackName"] as? String ?? "")
                guard !want.isEmpty, !got.isEmpty, got.contains(want) || want.contains(got) else { return nil }
                let d = (o["duration"] as? Double) ?? 0
                return (duration > 0 ? abs(d - duration) : 0, lrc)
            }.sorted { $0.0 < $1.0 }
            if let best = cands.first, duration <= 0 || best.0 <= 4, let s = parse(best.1) { return s }
        }
        return nil
    }
}

// MARK: - 상태

@MainActor
final class LyricsModel: ObservableObject {
    @Published var title = ""
    @Published var status = "loading"          // ok · none · loading
    @Published var lines: [String] = []
    @Published var times: [Double]? = nil       // 있으면 노래 따라가기
    @Published var translations: [Int: String] = [:]
    @Published var source = ""
    @Published var sourceLangName = ""
    @Published var follow = false
    /// 플레이어 아래 가사 줄 펼침 (기본 켜짐)
    @Published var stripExpanded: Bool = UserDefaults.standard.object(forKey: "lyricsStrip") as? Bool ?? true {
        didSet { UserDefaults.standard.set(stripExpanded, forKey: "lyricsStrip"); onStripToggle?() }
    }
    var onStripToggle: (() -> Void)?
    /// 가사 글자 크기 배율 (0.8 ~ 1.8)
    @Published var fontScale: Double = UserDefaults.standard.object(forKey: "lyricsFontScale") as? Double ?? 1.0 {
        didSet { UserDefaults.standard.set(fontScale, forKey: "lyricsFontScale"); onStripToggle?() }
    }
    func retranslate() { if config != nil { translations = [:]; makeConfig() } }
    /// 발음 표시: off · latin(로마자/병음) · hangul(한글 발음)
    @Published var pronStyle: Pronounce.Style = Pronounce.Style(rawValue: UserDefaults.standard.string(forKey: "lyricsPron") ?? "off") ?? .off {
        didSet { UserDefaults.standard.set(pronStyle.rawValue, forKey: "lyricsPron"); makePron(); onStripToggle?() }
    }
    @Published var prons: [Int: String] = [:]
    /// 발음을 보여 줄 수 있는 가사인지 (라틴 문자가 아닌 글자가 있으면)
    @Published private(set) var pronAvailable = false
    var showsPron: Bool { pronStyle != .off && pronAvailable }

    func makePron() {
        let code = sourceLang?.languageCode?.identifier ?? ""
        pronAvailable = lines.contains { Pronounce.line($0, lang: code, style: .latin) != nil }
        var out: [Int: String] = [:]
        if pronStyle != .off {
            for (i, l) in lines.enumerated() {
                if let p = Pronounce.line(l, lang: code, style: pronStyle), p != l { out[i] = p }
            }
        }
        prons = out
    }

    func bumpFont(_ d: Double) { fontScale = min(1.8, max(0.8, (fontScale + d) * 10).rounded() / 10) }
    var onOpenFull: (() -> Void)?
    /// ⧉ 가사 줄 떼어 내기 / 합치기
    var onDetach: (() -> Void)?
    @Published var stripDetached = false
    @Published var target: String {
        didSet {
            UserDefaults.standard.set(target, forKey: "lyricsTarget")
            translations = [:]
            makeConfig()
        }
    }
    @Published var config: TranslationSession.Configuration?
    @Published var note = ""
    var onSeek: ((Double) -> Void)?
    /// 작게 보기 가사 칸 아래 한 줄: 다음 곡 (제목 — 가수 · 시간 (+N곡)), 비면 안 보임
    @Published var nextLine = ""
    /// 다음 곡 줄을 누르면 (크게 보기 열기)
    var onNextTap: (() -> Void)?

    // 재생 위치 (1초마다 들어오는 값 사이를 시계로 메움)
    private var position: Double = 0
    private var positionAt = Date()
    private var playing = false
    private(set) var duration: Double = 0

    private var songKey = ""
    private var ytmText = ""
    private(set) var sourceLang: Locale.Language?

    init() {
        let saved = UserDefaults.standard.string(forKey: "lyricsTarget")
        let system = Locale.preferredLanguages.first.map { Locale.Language(identifier: $0).languageCode?.identifier ?? "ko" } ?? "ko"
        target = saved ?? (lyricsLanguages.contains { $0.0 == system } ? system : "ko")
    }

    func setPosition(_ pos: Double, playing: Bool, duration: Double) {
        position = pos
        positionAt = Date()
        self.playing = playing
        self.duration = duration
    }

    var now: Double { position + (playing ? Date().timeIntervalSince(positionAt) : 0) }

    /// 지금 불러야 하는 줄 (조금 일찍 넘어가게 0.3초 당김)
    func currentIndex(at t: Double) -> Int? {
        guard let times, !times.isEmpty else { return nil }
        var lo = 0, hi = times.count - 1, ans = -1
        while lo <= hi {
            let mid = (lo + hi) / 2
            if times[mid] <= t + 0.3 { ans = mid; lo = mid + 1 } else { hi = mid - 1 }
        }
        return ans >= 0 ? ans : nil
    }

    /// YouTube Music 에서 읽은 가사 + 곡 정보로 갱신
    func update(_ l: YTMusic.Lyrics, player st: PlayerState?) {
        // 곡 제목은 플레이어에 실제로 보이는 제목을 먼저 (가사 읽는 쪽 제목이 비면 같은 가수 곡끼리 '같은 곡' 으로 보여 가사가 안 바뀌었음)
        let playing = st?.title.trimmingCharacters(in: .whitespaces) ?? ""
        let songTitle = playing.isEmpty ? l.title : playing
        title = songTitle
        let artist = st?.byline.components(separatedBy: " • ").first?.trimmingCharacters(in: .whitespaces) ?? ""
        let key = songTitle + "|" + artist
        // YouTube Music 가사 탭이 아직 이전 곡 것이면 (가사 쪽 제목이 지금 곡과 다르면) 그 가사는 쓰지 않음
        let ytmFresh = l.title.isEmpty || playing.isEmpty || l.title == playing
        if key != songKey {
            // 곡이 바뀜: 처음부터 다시
            songKey = key
            times = nil
            ytmText = ""
            lines = []
            translations = [:]
            status = "loading"
            source = ""
            let dur = st?.duration ?? 0
            Task { [weak self] in
                let synced = await LRCLib.find(title: songTitle, artist: artist, duration: dur)
                await MainActor.run {
                    guard let self, self.songKey == key else { return }
                    if let synced {
                        self.apply(lines: synced.lines, times: synced.times, source: "시간 맞춤 가사: LRCLIB")
                    } else if !self.ytmText.isEmpty {
                        self.apply(lines: self.ytmText.components(separatedBy: "\n"), times: nil, source: self.source)
                    } else if l.status == "none" {
                        self.status = "none"
                    }
                }
            }
        }
        // 시간 맞춤 가사가 없으면 YouTube Music 가사로
        if l.status == "ok", ytmFresh, l.text != ytmText {
            ytmText = l.text
            if times == nil { apply(lines: l.text.components(separatedBy: "\n"), times: nil, source: l.source) }
        } else if l.status == "none", times == nil, lines.isEmpty, status != "loading" {
            status = "none"
        }
    }

    private func apply(lines new: [String], times t: [Double]?, source src: String) {
        lines = new
        times = t
        source = src
        status = "ok"
        translations = [:]
        let r = NLLanguageRecognizer()
        r.processString(new.joined(separator: "\n"))
        if let lang = r.dominantLanguage, lang != .undetermined {
            sourceLang = Locale.Language(identifier: lang.rawValue)
            sourceLangName = Locale.current.localizedString(forIdentifier: lang.rawValue) ?? lang.rawValue
        } else {
            sourceLang = nil
            sourceLangName = ""
        }
        makePron()
        makeConfig()
        onStripToggle?()     // 발음 줄이 생기거나 없어지면 가사 줄 높이도 바뀜
    }

    private var translateTask: Task<Void, Never>?

    /// 줄마다 언어를 따로 알아내서, 언어별로 묶어 번역 (일본 노래 속 영어 줄 등도 빠지지 않게).
    /// 번역 데이터가 깔려 있으면 화면과 상관없이 바로 번역하고, 없을 때만 화면 쪽에서 내려받기를 물어봄
    /// attempt: 번역기가 잠깐 실패했을 때 다시 해 본 횟수 (곡·언어가 바뀌면 0부터)
    private func makeConfig(attempt: Int = 0) {
        note = ""
        config = nil
        translateTask?.cancel()
        guard !target.isEmpty, !lines.isEmpty else { return }
        let tgt = Locale.Language(identifier: target)
        let groups = requestGroups()
        guard !groups.isEmpty else { return }
        let snapshot = lines
        translateTask = Task { [weak self] in
            var log: [Int: String] = [:]
            var needDownload: (Locale.Language, Locale.Language)?
            var failed = false
            for (code, reqs) in groups {
                let src = Locale.Language(identifier: code)
                let status = await LanguageAvailability().status(from: src, to: tgt)
                guard !Task.isCancelled, let self else { return }
                switch status {
                case .installed:
                    do {
                        let session = TranslationSession(installedSource: src, target: tgt)
                        let results = try await session.translations(from: reqs)
                        guard !Task.isCancelled else { return }
                        for r in results {
                            if let id = r.clientIdentifier, let i = Int(id) {
                                self.translations[i] = r.targetText
                                log[i] = "\(code) → \(r.targetText)"
                            }
                        }
                    } catch {
                        failed = true
                        for r in reqs { if let id = r.clientIdentifier, let i = Int(id) { log[i] = "\(code) 실패: \(error.localizedDescription)" } }
                        if !Task.isCancelled { self.note = "일부 줄을 번역하지 못했어요 (\(code)): \(error.localizedDescription)" }
                    }
                case .supported:
                    if needDownload == nil { needDownload = (src, tgt) }
                    for r in reqs { if let id = r.clientIdentifier, let i = Int(id) { log[i] = "\(code) 번역 데이터 없음" } }
                default:
                    for r in reqs { if let id = r.clientIdentifier, let i = Int(id) { log[i] = "\(code) 번역 불가" } }
                }
            }
            guard !Task.isCancelled, let self else { return }
            if let (s, t) = needDownload {
                // 번역 데이터가 아직 없는 언어가 있음 → 화면의 translationTask 가 내려받을지 물어봄
                self.config = TranslationSession.Configuration(source: s, target: t)
                self.note = "번역 언어 데이터를 내려받아야 하는 줄이 있어요"
            }
            // 진단: 설정값 lyricsDump 가 켜져 있으면 줄마다 어떻게 번역됐는지 파일로
            if UserDefaults.standard.bool(forKey: "lyricsDump") {
                let out = snapshot.enumerated().map { i, l in "\(i)\t\(l)\t\(log[i] ?? (l.trimmingCharacters(in: .whitespaces).isEmpty ? "(빈 줄)" : "(번역 안 함: 같은 줄 반복이거나 이미 번역 언어)"))" }
                try? out.joined(separator: "\n").write(toFile: NSHomeDirectory() + "/MyLauncher/lyrics-dump.txt", atomically: true, encoding: .utf8)
            }
            // 번역기가 잠깐 실패했으면 3초 · 6초 · 9초 뒤 다시 (곡이 바뀌면 이 작업이 취소돼서 멈춤)
            if failed && attempt < 3 {
                try? await Task.sleep(for: .seconds(3 * (attempt + 1)))
                guard !Task.isCancelled else { return }
                self.makeConfig(attempt: attempt + 1)
            }
        }
    }

    /// 한 줄의 언어: 글자 종류로 먼저 판단하고, 라틴 문자만 있는 줄은 서양 언어 중에서 고름
    func lineLanguage(_ t: String) -> String {
        if Pronounce.hasKana(t) { return "ja" }
        if Pronounce.isMostlyHangul(t) { return "ko" }
        let song = sourceLang?.languageCode?.identifier ?? ""
        if Pronounce.hasHan(t) { return song == "ja" ? "ja" : (song.hasPrefix("zh") || song.isEmpty ? "zh-Hans" : song) }
        if !Pronounce.hasNonLatinLetters(t) {
            let r = NLLanguageRecognizer()
            r.languageConstraints = [.english, .spanish, .french, .german, .portuguese, .italian, .dutch, .indonesian, .vietnamese, .turkish]
            r.processString(t)
            // 짧은 줄은 잘못 알아보기 쉬워서, 확신이 낮으면 영어로
            if let (lang, p) = r.languageHypotheses(withMaximum: 1).first, p > 0.6 { return lang.rawValue }
            return "en"
        }
        let r = NLLanguageRecognizer()
        r.processString(t)
        return r.dominantLanguage?.rawValue ?? (song.isEmpty ? "en" : song)
    }

    /// 번역할 줄을 언어별로: 빈 줄 · 같은 문장 반복 · 이미 번역 언어로 된 줄은 건너뜀
    func requestGroups() -> [(String, [TranslationSession.Request])] {
        let tgt = Locale.Language(identifier: target).languageCode?.identifier ?? target
        var seen = Set<String>()
        var groups: [String: [TranslationSession.Request]] = [:]
        var order: [String] = []
        for (i, line) in lines.enumerated() {
            let t = line.trimmingCharacters(in: .whitespaces)
            guard !t.isEmpty, t != "♪", seen.insert(t).inserted else { continue }
            let code = lineLanguage(t)
            let base = Locale.Language(identifier: code).languageCode?.identifier ?? code
            if base == tgt && !target.hasPrefix("zh") { continue }   // 이미 번역 언어
            if groups[code] == nil { order.append(code) }
            groups[code, default: []].append(TranslationSession.Request(sourceText: t, clientIdentifier: String(i)))
        }
        return order.map { ($0, groups[$0]!) }
    }

    /// (내려받기 화면용) 지금 config 언어쌍에 해당하는 줄
    func requests() -> [TranslationSession.Request] {
        guard let src = config?.source?.languageCode?.identifier else { return requestGroups().first?.1 ?? [] }
        return requestGroups().first { (Locale.Language(identifier: $0.0).languageCode?.identifier ?? $0.0) == src }?.1 ?? []
    }

    /// 같은 문장이 반복되는 줄(후렴)은 한 번 번역한 걸 같이 씀
    func translation(for i: Int) -> String? {
        if let t = translations[i] { return t }
        let line = lines[i].trimmingCharacters(in: .whitespaces)
        guard let j = lines.firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == line }) else { return nil }
        return translations[j]
    }
}

// MARK: - 화면

struct LyricsView: View {
    @ObservedObject var model: LyricsModel
    /// 크게 보기 가사 탭: 머리줄 없이 가사만 (좁은 칸에 맞게)
    var compact = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !compact {
                header
                Divider()
            }
            switch model.status {
            case "ok": content
            case "none": placeholder("이 곡은 가사가 없어요", "music.note")
            default: placeholder("가사 불러오는 중…", "ellipsis")
            }
        }
        .frame(minWidth: compact ? 0 : 320, minHeight: compact ? 0 : 300)
    }
    /// 위쪽: 1줄 = 곡 제목 + (노래 따라가기 · 원문 언어), 2줄 = 발음 · 글자 크기 · 자동 스크롤 · 번역 언어
    /// (한 줄에 다 넣으면 창이 좁을 때 제목이 잘리고 글자가 세로로 꺾였음)
    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(model.title.isEmpty ? "가사" : model.title)
                    .font(.headline).lineLimit(1).truncationMode(.tail)
                    .layoutPriority(1)
                Spacer(minLength: 4)
                HStack(spacing: 6) {
                    if model.times != nil { Label("노래 따라가기", systemImage: "waveform").labelStyle(.titleAndIcon) }
                    if !model.sourceLangName.isEmpty && model.status == "ok" { Text("원문: \(model.sourceLangName)") }
                }
                .font(.caption).foregroundStyle(.secondary)
                .lineLimit(1).fixedSize()
            }
            HStack(spacing: 8) {
                PronMenu(model: model).fixedSize()
                FontSizeButtons(model: model).fixedSize()
                if model.times != nil {
                    Toggle(isOn: $model.follow) { Image(systemName: "arrow.down.to.line") }
                        .toggleStyle(.button)
                        .help("지금 부르는 줄로 자동 스크롤")
                }
                Spacer(minLength: 4)
                Picker("번역", selection: $model.target) {
                    ForEach(lyricsLanguages, id: \.0) { Text($0.1).tag($0.0) }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .frame(width: 130)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private var content: some View {
        // 0.2초마다 지금 줄을 다시 계산
        TimelineView(.periodic(from: .now, by: 0.2)) { _ in
            let cur = model.currentIndex(at: model.now)
            ScrollViewReader { proxy in
                ScrollView(showsIndicators: !compact) {
                    VStack(alignment: .leading, spacing: 10) {
                        Spacer().frame(height: compact ? 8 : 40)
                        ForEach(Array(model.lines.enumerated()), id: \.offset) { i, line in
                            row(i, line, current: cur)
                                .id(i)
                        }
                        if !model.source.isEmpty {
                            Text(model.source).font(.caption2).foregroundStyle(.tertiary).padding(.top, 12)
                        }
                        if !model.note.isEmpty {
                            Text(model.note).font(.caption).foregroundStyle(.orange)
                        }
                        Spacer().frame(height: 120)
                    }
                    .padding(.horizontal, 16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .onChange(of: cur) { _, new in
                    // 크게 보기 가사 탭은 따라가기 스위치가 없어서 늘 따라감
                    guard model.follow || compact, let new else { return }
                    withAnimation(.easeInOut(duration: 0.35)) { proxy.scrollTo(new, anchor: UnitPoint(x: 0, y: 0.35)) }
                }
                .onAppear {
                    // 탭을 열면 바로 지금 줄로
                    if compact, let c = cur { proxy.scrollTo(c, anchor: UnitPoint(x: 0, y: 0.35)) }
                }
            }
        }
    }

    @ViewBuilder
    private func row(_ i: Int, _ line: String, current cur: Int?) -> some View {
        let synced = model.times != nil
        let isCur = synced && cur == i
        let passed = synced && (cur ?? -1) > i
        if line.trimmingCharacters(in: .whitespaces).isEmpty {
            // 간주: 시간 맞춤 가사의 빈 줄은 ♪ 로
            Text(synced ? "♪" : " ").font(.system(size: 13)).foregroundStyle(isCur ? .primary : .tertiary)
                .frame(height: synced ? 18 : 6)
        } else {
            VStack(alignment: .leading, spacing: 2) {
                Text(line)
                    .font(.system(size: (isCur ? 17 : 15) * model.fontScale, weight: isCur ? .bold : .medium))
                    .foregroundStyle(isCur ? Color.primary : (synced ? (passed ? Color.secondary.opacity(0.7) : Color.secondary) : Color.primary))
                if model.showsPron, let p = model.prons[i] {
                    Text(p).font(.system(size: (isCur ? 13 : 12) * model.fontScale)).foregroundStyle(.secondary).italic()
                }
                if let t = model.translation(for: i), t != line {
                    Text(t).font(.system(size: (isCur ? 14 : 13) * model.fontScale))
                        .foregroundStyle(isCur ? Color.lyricTranslation : Color.secondary.opacity(synced ? 0.8 : 1))
                }
            }
            .padding(.vertical, isCur ? 4 : 0)
            .contentShape(Rectangle())
            .onTapGesture {
                // 시간 맞춤 가사면 그 줄로 이동
                if let times = model.times, model.duration > 0 { model.onSeek?(times[i] / model.duration) }
            }
            .help(synced ? "이 줄부터 듣기" : "")
            .animation(.easeOut(duration: 0.2), value: isCur)
        }
    }

    private func placeholder(_ text: String, _ symbol: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: symbol).font(.largeTitle).foregroundStyle(.tertiary)
            Text(text).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// 발음 표시 고르기
struct PronMenu: View {
    @ObservedObject var model: LyricsModel
    var body: some View {
        Menu {
            Picker("발음", selection: $model.pronStyle) {
                Text("발음 안 보기").tag(Pronounce.Style.off)
                Text(latinLabel).tag(Pronounce.Style.latin)
                Text(hangulOK ? "한글 발음" : "한글 발음 (이 언어는 로마자로)").tag(Pronounce.Style.hangul)
            }
            .pickerStyle(.inline)
        } label: {
            Text(model.pronStyle == .off ? "발음" : (model.pronStyle == .latin ? "발음: Aa" : "발음: 가"))
                .font(.system(size: 11))
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help(model.pronAvailable ? "따라 부르기용 발음 표시" : "라틴 문자가 아닌 가사(일본어·중국어·러시아어 등)에서 발음을 보여 줘요")
    }

    private var code: String { model.sourceLang?.languageCode?.identifier ?? "" }
    private var latinLabel: String {
        switch code {
        case "zh": return "병음 (pīnyīn)"
        case "ja": return "로마자 (romaji)"
        default: return "로마자"
        }
    }
    /// 한글 발음이 되는 언어: 일본어 · 중국어
    private var hangulOK: Bool { code == "ja" || code == "zh" }
}

/// A− / A+ 버튼
struct FontSizeButtons: View {
    @ObservedObject var model: LyricsModel
    var body: some View {
        HStack(spacing: 2) {
            Button { model.bumpFont(-0.1) } label: { Text("A−").font(.system(size: 10, weight: .semibold)) }
                .help("가사 글자 작게").disabled(model.fontScale <= 0.8)
            Button { model.bumpFont(0.1) } label: { Text("A+").font(.system(size: 12, weight: .semibold)) }
                .help("가사 글자 크게").disabled(model.fontScale >= 1.8)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
    }
}

// MARK: - 플레이어 아래 가사 줄 (지금 줄 + 다음 줄)

struct LyricsStrip: View {
    @ObservedObject var model: LyricsModel
    static let collapsedHeight: CGFloat = 30
    /// 다음 곡 한 줄 높이
    static let nextH: CGFloat = 20
    /// 펼쳤을 때 높이: 지금 줄 + 번역 + 다음 줄이 들어가도록 글자 크기에 맞춤
    static func expandedHeight(_ scale: Double, pron: Bool = false) -> CGFloat {
        // 지금 줄(15pt) + 발음 · 번역 · 다음 줄(12pt) 의 실제 줄 높이 + 아래 여백
        let lines: CGFloat = 21 + 17 + 17 + (pron ? 17 : 0)
        return collapsedHeight + CGFloat(ceil(lines * scale)) + 18
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // 머리줄: ⌃/⌄ · 접혔을 땐 지금 줄 한 줄 · 전체 가사
            HStack(spacing: 6) {
                Button { withAnimation(.easeInOut(duration: 0.2)) { model.stripExpanded.toggle() } } label: {
                    Image(systemName: model.stripExpanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 10, weight: .bold))
                        .frame(width: 16, height: 16)
                }
                .buttonStyle(.plain)
                .help(model.stripExpanded ? "가사 접기" : "가사 펼치기")
                Text("가사").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                if !model.stripExpanded {
                    TimelineView(.periodic(from: .now, by: 0.25)) { _ in
                        Text(currentText(model.currentIndex(at: model.now)) ?? statusText)
                            .font(.system(size: 11)).lineLimit(1).foregroundStyle(.primary)
                    }
                }
                Spacer(minLength: 4)
                if model.stripExpanded { PronMenu(model: model); FontSizeButtons(model: model) }
                if model.onDetach != nil {   // 플레이어가 늘 따로면 합치기 단추 없음
                    Button { model.onDetach?() } label: {
                        Image(systemName: model.stripDetached ? "rectangle.on.rectangle.slash" : "rectangle.on.rectangle")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .help(model.stripDetached ? "도구함 창으로 합치기" : "가사 줄만 따로 떼어 내기")
                }
                Button { model.onOpenFull?() } label: {
                    Text("전체 가사").font(.system(size: 11))
                }
                .buttonStyle(.plain)
                .foregroundStyle(Color.lyricTranslation)
                .help("전체 가사 창 열기")
            }
            .padding(.horizontal, 14)
            .frame(height: Self.collapsedHeight)

            if model.stripExpanded {
                TimelineView(.periodic(from: .now, by: 0.2)) { _ in
                    let cur = model.currentIndex(at: model.now)
                    lines(cur)
                }
                .frame(height: Self.expandedHeight(model.fontScale, pron: model.showsPron) - Self.collapsedHeight)
                .clipped()
                // 다음 곡 한 줄 (누르면 크게 보기)
                if !model.nextLine.isEmpty {
                    Button { model.onNextTap?() } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "forward.end.fill").font(.system(size: 8))
                            Text("다음 곡").font(.system(size: 10, weight: .semibold))
                            Text(model.nextLine).font(.system(size: 11)).lineLimit(1).truncationMode(.tail)
                            Spacer(minLength: 0)
                        }
                        .foregroundStyle(.secondary)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("누르면 크게 보기 (다음 트랙 전체)")
                    .padding(.horizontal, 16)
                    .frame(height: Self.nextH)
                }
            }
        }
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.05)).padding(.horizontal, 8).padding(.vertical, 2))
        // 번역: 언어 데이터가 없으면 macOS 가 내려받을지 물어봄 (가사 줄과 전체 가사 창이 함께 씀)
        .translationTask(model.config) { session in
            let reqs = await MainActor.run { model.requests() }
            guard !reqs.isEmpty else { return }
            do {
                for try await resp in session.translate(batch: reqs) {
                    guard let id = resp.clientIdentifier, let i = Int(id) else { continue }
                    await MainActor.run { model.translations[i] = resp.targetText }
                }
            } catch {
                await MainActor.run { model.note = "번역하지 못했어요: \(error.localizedDescription)" }
            }
            // 내려받은 뒤엔 바로 번역하는 방식으로 다시
            await MainActor.run { model.retranslate() }
        }
    }

    private var statusText: String {
        switch model.status {
        case "none": return "이 곡은 가사가 없어요"
        case "ok": return model.times == nil ? "시간 맞춤 가사가 없어요 · 전체 가사에서 볼 수 있어요" : "♪"
        default: return "가사 불러오는 중…"
        }
    }

    private func text(_ i: Int) -> String? {
        guard i >= 0, i < model.lines.count else { return nil }
        let t = model.lines[i].trimmingCharacters(in: .whitespaces)
        return t.isEmpty ? "♪" : t
    }
    private func currentText(_ cur: Int?) -> String? { cur.flatMap { text($0) } }

    /// 다음에 나올 (빈 줄이 아닌) 줄
    private func nextIndex(after cur: Int?) -> Int? {
        var i = (cur ?? -1) + 1
        while i < model.lines.count {
            if !model.lines[i].trimmingCharacters(in: .whitespaces).isEmpty { return i }
            i += 1
        }
        return nil
    }

    @ViewBuilder
    private func lines(_ cur: Int?) -> some View {
        if model.status != "ok" || model.times == nil {
            Text(statusText).font(.system(size: 12)).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            let next = nextIndex(after: cur)
            VStack(alignment: .leading, spacing: 3) {
                // 지금 줄 + 번역
                VStack(alignment: .leading, spacing: 1) {
                    Text(currentText(cur) ?? "♪")
                        .font(.system(size: 15 * model.fontScale, weight: .bold)).lineLimit(1).minimumScaleFactor(0.8)
                    if model.showsPron, let c = cur, let p = model.prons[c] {
                        Text(p).font(.system(size: 12 * model.fontScale)).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
                    }
                    if let c = cur, let t = model.translation(for: c), t != model.lines[c] {
                        Text(t).font(.system(size: 12 * model.fontScale)).foregroundStyle(Color.lyricTranslation).lineLimit(1)
                    }
                }
                .id(cur ?? -1)
                .transition(.asymmetric(insertion: .move(edge: .bottom).combined(with: .opacity),
                                        removal: .move(edge: .top).combined(with: .opacity)))
                // 다음 줄 (대기)
                if let n = next {
                    Text(text(n) ?? "")
                        .font(.system(size: 12 * model.fontScale)).foregroundStyle(.secondary).lineLimit(1)
                        .id("next-\(n)")
                        .transition(.opacity)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 2)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)   // 위에서부터, 아래는 여백
            .animation(.easeOut(duration: 0.3), value: cur)
            .contentShape(Rectangle())
            .onTapGesture { model.onOpenFull?() }
        }
    }
}

// MARK: - 크게 보기 왼쪽 아래 빈칸: 지금 줄 앞뒤 몇 줄이 노래를 따라 흐름

struct LyricsSide: View {
    @ObservedObject var model: LyricsModel
    /// 떼어 낸 작은 창 안이면 true (버튼이 '다시 붙이기')
    var detached = false
    var onOpenWindow: (() -> Void)?
    /// 보여 줄 줄 수 (기본 2: 지금 줄 · 다음 줄, 0: 칸 가득)
    @AppStorage("sideLyricsLines") private var count = 2

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                // 가사 ▾ : 몇 줄 보여 줄지
                Menu {
                    Picker("보여 줄 줄 수", selection: $count) {
                        Text("2줄 (지금 · 다음)").tag(2)
                        Text("4줄").tag(4)
                        Text("8줄").tag(8)
                        Text("칸 가득 (앞 줄부터)").tag(0)
                    }
                    .pickerStyle(.inline)
                } label: {
                    HStack(spacing: 3) {
                        Text("가사").font(.system(size: 11, weight: .semibold))
                        Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold))
                    }
                    .foregroundStyle(.secondary)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("보여 줄 가사 줄 수")
                Spacer(minLength: 4)
                Button { onOpenWindow?() } label: {
                    Image(systemName: detached ? "rectangle.on.rectangle.slash" : "rectangle.on.rectangle").font(.system(size: 11, weight: .semibold))
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help(detached ? "크게 보기 창으로 다시 붙이기" : "이 가사 칸만 떼어 내서 따로 띄우기")
            }
            // 받은 칸 높이 안에서만 (줄이 많아도 칸이 커지거나 위로 넘치지 않게)
            GeometryReader { geo in
                TimelineView(.periodic(from: .now, by: 0.2)) { _ in
                    lines(model.times == nil ? nil : model.currentIndex(at: model.now))
                }
                .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
            }
            .clipped()
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(detached ? 0 : 0.05)))
        .clipped()
    }

    private func blank(_ i: Int) -> Bool { model.lines[i].trimmingCharacters(in: .whitespaces).isEmpty }

    @ViewBuilder
    private func lines(_ cur: Int?) -> some View {
        if model.status != "ok" || model.lines.isEmpty {
            Text(model.status == "none" ? "이 곡은 가사가 없어요" : "가사 불러오는 중…")
                .font(.system(size: 12)).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            // 칸 가득: 지금 줄 바로 앞 한 줄부터 / 아니면 지금 줄부터 정한 줄 수만 (빈 줄은 건너뜀). 시간 없는 가사면 처음부터
            let start: Int = {
                guard let c = cur else { return 0 }
                if count > 0 { return c }
                var i = c - 1
                while i > 0 && blank(i) { i -= 1 }
                return max(0, i)
            }()
            let shown = Array(Array((start..<model.lines.count).filter { !blank($0) || $0 == cur }).prefix(count > 0 ? count : 14))
            VStack(alignment: .leading, spacing: 5) {
                ForEach(shown, id: \.self) { i in row(i, cur: cur).id(i) }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .animation(.easeOut(duration: 0.3), value: cur)
        }
    }

    @ViewBuilder
    private func row(_ i: Int, cur: Int?) -> some View {
        let isCur = cur == i
        let synced = model.times != nil
        let line = model.lines[i].trimmingCharacters(in: .whitespaces)
        VStack(alignment: .leading, spacing: 1) {
            Text(line.isEmpty ? "♪" : line)
                .font(.system(size: (isCur ? 14 : 12) * model.fontScale, weight: isCur ? .bold : .regular))
                .foregroundStyle(isCur || !synced ? Color.primary : ((cur ?? -1) > i ? Color.secondary.opacity(0.6) : Color.secondary))
                .lineLimit(2)
            if isCur, model.showsPron, let p = model.prons[i] {
                Text(p).font(.system(size: 11 * model.fontScale)).foregroundStyle(.secondary).italic().lineLimit(1)
            }
            if isCur || !synced, let t = model.translation(for: i), t != model.lines[i] {
                Text(t).font(.system(size: 11 * model.fontScale)).foregroundStyle(isCur ? Color.lyricTranslation : Color.secondary).lineLimit(2)
            }
        }
        .transition(.asymmetric(insertion: .move(edge: .bottom).combined(with: .opacity), removal: .move(edge: .top).combined(with: .opacity)))
        .contentShape(Rectangle())
        .onTapGesture {
            // 시간 맞춤 가사면 그 줄로 이동
            if let times = model.times, i < times.count, model.duration > 0 { model.onSeek?(times[i] / model.duration) }
        }
        .help(synced ? "이 줄부터 듣기" : "")
    }
}

// MARK: - 가사 관리 (플레이어가 켜져 있으면 늘 가사를 불러옴) · 전체 가사 창

@MainActor
final class LyricsController: NSObject, NSWindowDelegate {
    let model = LyricsModel()
    private var window: NSWindow?
    private var timer: Timer?
    private weak var music: YTMusic?

    /// 플레이어 아래에 붙이는 가사 줄
    lazy var stripView: NSView = NSHostingView(rootView: LyricsStrip(model: model))
    /// 크게 보기 가사 탭: 노래를 따라 흐르는 전체 가사 (머리줄 없이)
    lazy var tabView: NSView = {
        let v = NSHostingView(rootView: LyricsView(model: model, compact: true))
        v.sizingOptions = []   // 칸 크기에 맞춤 (가사 길이에 따라 창이 커지지 않게)
        return v
    }()
    /// 크게 보기 왼쪽 아래 빈칸: 노래를 따라 흐르는 가사 몇 줄 (⧉ 로 따로 창)
    lazy var sideView: NSView = {
        let v = NSHostingView(rootView: LyricsSide(model: model, onOpenWindow: { [weak self] in self?.detachSide() }))
        v.sizingOptions = []
        return v
    }()
    /// 가사 칸을 떼어 냈는지 바뀔 때 (크게 보기가 칸을 숨기거나 다시 보여 줌)
    var onSideDetach: ((Bool) -> Void)?
    private var sidePanel: NSPanel?
    /// 가사 칸을 그 모양 그대로 작은 창으로 떼어 냄 (항상 위)
    func detachSide() {
        if sidePanel == nil {
            let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 340, height: 150),
                            styleMask: [.titled, .closable, .resizable, .fullSizeContentView, .utilityWindow],
                            backing: .buffered, defer: false)
            p.title = "가사"
            p.titleVisibility = .hidden
            p.titlebarAppearsTransparent = true
            p.isMovableByWindowBackground = true
            p.isFloatingPanel = true
            p.hidesOnDeactivate = false
            p.isReleasedWhenClosed = false
            p.minSize = NSSize(width: 220, height: 70)
            // 위쪽 신호등(●●●) 줄 없이 — 닫기 · 다시 붙이기는 창 안 오른쪽 위 단추로
            for b in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] { p.standardWindowButton(b)?.isHidden = true }
            let host = NSHostingView(rootView: LyricsSide(model: model, detached: true, onOpenWindow: { [weak self] in self?.attachSide() }))
            host.sizingOptions = []
            p.contentView = host
            p.delegate = self
            p.setFrameAutosaveName("LyricsSideWindow")
            if UserDefaults.standard.string(forKey: "NSWindow Frame LyricsSideWindow") == nil { p.center() }
            sidePanel = p
        }
        sidePanel?.orderFront(nil)
        start()
        onSideDetach?(true)
    }
    /// 떼어 낸 가사 창을 닫고 크게 보기로 되돌림
    func attachSide() {
        sidePanel?.orderOut(nil)
        onSideDetach?(false)
    }
    func windowWillClose(_ notification: Notification) {
        if (notification.object as? NSWindow) === sidePanel { onSideDetach?(false) }
    }
    var stripHeight: CGFloat {
        model.stripExpanded ? LyricsStrip.expandedHeight(model.fontScale, pron: model.showsPron) + (model.nextLine.isEmpty ? 0 : LyricsStrip.nextH) : LyricsStrip.collapsedHeight
    }
    private var ticks = 0

    init(music: YTMusic) {
        self.music = music
        super.init()
        model.onSeek = { [weak music] f in music?.seek(f) }
        model.onOpenFull = { [weak self] in self?.show() }
    }

    func start() {
        guard timer == nil else { return }
        refresh()
        let t = Timer(timeInterval: 2, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.refresh() } }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        window?.orderOut(nil)
    }

    var isVisible: Bool { window?.isVisible == true }

    /// 전체 가사 창
    func show() {
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 600),
                             styleMask: [.titled, .closable, .miniaturizable, .resizable],
                             backing: .buffered, defer: false)
            w.title = "전체 가사"
            w.contentView = NSHostingView(rootView: LyricsView(model: model))
            w.isReleasedWhenClosed = false
            w.delegate = self
            w.setFrameAutosaveName("LyricsWindow")
            if UserDefaults.standard.string(forKey: "NSWindow Frame LyricsWindow") == nil { w.center() }
            window = w
        }
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        start()
    }

    func toggle() { isVisible ? window?.orderOut(nil) : show() }

    /// 미니 플레이어가 1초마다 주는 재생 위치
    func playerUpdated(_ st: PlayerState) {
        model.setPosition(st.position, playing: st.playing ?? false, duration: st.duration)
    }

    private func refresh() {
        guard let music, music.isActive else { return }
        music.fetchLyrics { [weak self] l in self?.model.update(l, player: music.state) }
        // 작게 보기: 다음 곡 한 줄 (6초마다 다음 트랙을 읽음 · 크게 보기면 안 씀)
        ticks += 1
        if ticks % 3 == 1 {
            if BigPlayerView.enabled { setNext(""); return }
            music.loadQueue { [weak self] items in
                let main = items.filter { !$0.auto }
                guard let c = main.firstIndex(where: { $0.current }), c + 1 < main.count else {
                    // 목록 끝이면 자동재생으로 붙은 첫 곡
                    if let a = items.first(where: { $0.auto && !$0.current }) { self?.setNext("\(a.title) — \(a.artist.components(separatedBy: " • ").first ?? a.artist) · 자동재생") }
                    else { self?.setNext("") }
                    return
                }
                let n = main[c + 1], left = main.count - c - 2
                let who = n.artist.components(separatedBy: " • ").first ?? n.artist
                self?.setNext("\(n.title) — \(who)\(n.duration.isEmpty ? "" : " · \(n.duration)")\(left > 0 ? "  (+\(left)곡)" : "")")
            }
        }
    }
    /// 다음 곡 줄이 생기거나 없어지면 창 높이도 다시
    private func setNext(_ t: String) {
        guard t != model.nextLine else { return }
        let changed = t.isEmpty != model.nextLine.isEmpty
        model.nextLine = t
        if changed { model.onStripToggle?() }
    }
}

extension NSColor {
    /// 도구함 강조색: 어두운 화면에선 밝은 하늘색, 밝은 화면에선 짙은 파랑 (시스템 파란 강조색은 어두운 배경에서 잘 안 보임)
    static let launcherAccent = NSColor(name: nil) { a in
        if Theme.isBear { return Theme.pink }
        return a.bestMatch(from: [.darkAqua, .vibrantDark]) != nil
            ? NSColor(srgbRed: 0.62, green: 0.86, blue: 1.0, alpha: 1)
            : NSColor(srgbRed: 0.05, green: 0.36, blue: 0.75, alpha: 1)
    }
}

extension Color {
    /// 번역 가사 · 강조 글자색 (도구함 강조색과 같음)
    static let lyricTranslation = Color(nsColor: .launcherAccent)
}
