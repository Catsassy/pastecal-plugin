// PasteCal — DynamicLake plugin
// Lake แบ่งซ้าย/ขวา: ซ้าย = ประวัติคลิปบอร์ด (แบบ DynaPaste), ขวา = ปฏิทิน (EventKit)
// Build: ./build.sh  (ต้องมี Xcode Command Line Tools)

import AppKit
import EventKit
import Foundation

// MARK: - Logging

let logURL: URL = {
    let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("PasteCal", isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir.appendingPathComponent("pastecal.log")
}()

func log(_ s: String) {
    let line = "\(ISO8601DateFormatter().string(from: Date())) \(s)\n"
    FileHandle.standardError.write(("[PasteCal] " + line).data(using: .utf8)!)
    let fm = FileManager.default
    if let size = (try? fm.attributesOfItem(atPath: logURL.path))?[.size] as? Int, size > 300_000 {
        try? fm.removeItem(at: logURL)
    }
    if !fm.fileExists(atPath: logURL.path) { fm.createFile(atPath: logURL.path, contents: nil) }
    if let h = try? FileHandle(forWritingTo: logURL) {
        h.seekToEndOfFile(); h.write(line.data(using: .utf8)!); try? h.close()
    }
}

// MARK: - Socket link (4-byte big-endian length + UTF-8 JSON)

final class Link {
    let fd: Int32
    private let writeQueue = DispatchQueue(label: "pastecal.write")

    init?(path: String) {
        fd = socket(AF_UNIX, SOCK_STREAM, 0)
        if fd < 0 { return nil }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        let cap = MemoryLayout.size(ofValue: addr.sun_path)
        guard bytes.count < cap else { close(fd); return nil }
        withUnsafeMutableBytes(of: &addr.sun_path) { buf in
            for (i, b) in bytes.enumerated() { buf[i] = b }
            buf[bytes.count] = 0
        }
        let len = socklen_t(MemoryLayout<sockaddr_un>.size)
        let fdCopy = fd
        let r = withUnsafePointer(to: &addr) { p in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fdCopy, $0, len) }
        }
        if r != 0 { close(fd); return nil }
    }

    func send(_ obj: [String: Any]) {
        guard let body = try? JSONSerialization.data(withJSONObject: obj, options: [.withoutEscapingSlashes]) else {
            log("JSON encode failed"); return
        }
        let n = UInt32(body.count)
        var frame = Data([UInt8((n >> 24) & 0xff), UInt8((n >> 16) & 0xff), UInt8((n >> 8) & 0xff), UInt8(n & 0xff)])
        frame.append(body)
        let payload = frame
        let fdCopy = fd
        writeQueue.async {
            payload.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return }
                var off = 0
                while off < raw.count {
                    let w = write(fdCopy, base.advanced(by: off), raw.count - off)
                    if w <= 0 { log("socket closed (write)"); exit(0) }
                    off += w
                }
            }
        }
    }

    func startReading(_ handler: @escaping ([String: Any]) -> Void) {
        let fdCopy = fd
        Thread.detachNewThread {
            func readExact(_ n: Int) -> Data? {
                var buf = [UInt8](repeating: 0, count: n)
                var off = 0
                while off < n {
                    let r = buf.withUnsafeMutableBytes { read(fdCopy, $0.baseAddress!.advanced(by: off), n - off) }
                    if r <= 0 { return nil }
                    off += r
                }
                return Data(buf)
            }
            while true {
                guard let h = readExact(4) else { log("socket closed (read)"); exit(0) }
                let len = Int(h[0]) << 24 | Int(h[1]) << 16 | Int(h[2]) << 8 | Int(h[3])
                guard len > 0, len < 4_000_000, let body = readExact(len) else { continue }
                if let obj = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] {
                    DispatchQueue.main.async { handler(obj) }
                }
            }
        }
    }
}

// MARK: - Localized strings (ไทย / อังกฤษ ตามภาษาเครื่อง)

let isThai = (Locale.preferredLanguages.first ?? "").hasPrefix("th")
enum L {
    static let clipboard   = isThai ? "คลิปบอร์ด" : "Clipboard"
    static let emptyClips  = isThai ? "ยังไม่มีรายการที่คัดลอก" : "Nothing copied yet"
    static let copy        = isThai ? "คัดลอก" : "Copy"
    static let pin         = isThai ? "ปักหมุด" : "Pin"
    static let unpin       = isThai ? "เลิกปักหมุด" : "Unpin"
    static let delete      = isThai ? "ลบ" : "Delete"
    static let clearAll    = isThai ? "ล้างรายการ" : "Clear"
    static let allDay      = isThai ? "ทั้งวัน" : "All day"
    static let noEvents    = isThai ? "ไม่มีนัดหมาย" : "No events"
    static let openCal     = isThai ? "เปิดในปฏิทิน" : "Open in Calendar"
    static let copyEvent   = isThai ? "คัดลอกรายละเอียด" : "Copy details"
    static let needAccess  = isThai ? "ต้องอนุญาตเข้าถึงปฏิทิน" : "Calendar access needed"
    static let denied      = isThai ? "ถูกปฏิเสธ — เปิดสิทธิ์ใน Settings ของ plugin" : "Denied — enable it in plugin settings"
    static let allow       = isThai ? "อนุญาต" : "Allow"
    static let today       = isThai ? "วันนี้" : "Today"
    static func more(_ n: Int) -> String { isThai ? "+ อีก \(n) รายการ" : "+ \(n) more" }
    static func image(_ w: Int, _ h: Int) -> String { isThai ? "รูปภาพ \(w)×\(h)" : "Image \(w)×\(h)" }
}

// MARK: - Clip model

struct Clip: Codable {
    var id: Int
    var kind: String        // "text" | "file" | "image"
    var text: String        // ข้อความเต็ม (text) หรือชื่อที่แสดง (file/image)
    var path: String?       // file path (kind == file)
    var image: String?      // ชื่อไฟล์ png ที่เก็บไว้ (kind == image)
    var pinned: Bool
    var date: Date
}

// MARK: - Component helpers

typealias J = [String: Any]

func text(_ s: String, style: String? = nil, weight: String? = nil, tint: String? = nil, id: String? = nil) -> J {
    var o: J = ["type": "text", "text": s.isEmpty ? " " : s]
    if let style { o["style"] = style }
    if let weight { o["weight"] = weight }
    if let tint { o["tint"] = tint }
    if let id { o["id"] = id }
    return o
}
func sym(_ name: String, size: Int? = nil, tint: String? = nil, action: String? = nil, title: String? = nil) -> J {
    var o: J = ["type": "image", "source": "sfSymbol", "systemImage": name]
    if let size { o["size"] = size }
    if let tint { o["tint"] = tint }
    if let action { o["actionID"] = action }
    if let title { o["title"] = title }
    return o
}
func button(_ symbol: String?, action: String, shape: String = "plain", tint: String? = nil,
            size: Int? = nil, title: String? = nil, id: String? = nil) -> J {
    var o: J = ["type": "button", "actionID": action, "shape": shape]
    if let symbol { o["systemImage"] = symbol }
    if let tint { o["tint"] = tint }
    if let size { o["size"] = size }
    if let title { o["title"] = title }
    if let id { o["id"] = id }
    return o
}
func hstack(_ c: [J], spacing: Int? = nil) -> J {
    var o: J = ["type": "hstack", "children": c]
    if let spacing { o["spacing"] = spacing }
    return o
}
func vstack(_ c: [J], spacing: Int? = nil) -> J {
    var o: J = ["type": "vstack", "children": c, "alignment": "leading"]
    if let spacing { o["spacing"] = spacing }
    return o
}
func scroll(_ c: [J], spacing: Int = 6) -> J {
    ["type": "scroll", "softFade": "both", "spacing": spacing, "children": c]
}
func spacer(_ length: Int? = nil) -> J {
    var o: J = ["type": "spacer"]
    if let length { o["length"] = length }
    return o
}

func countComponents(_ c: [J]) -> Int {
    c.reduce(0) { acc, j in acc + 1 + countComponents((j["children"] as? [J]) ?? []) }
}

func oneLine(_ s: String, max: Int = 90) -> String {
    let collapsed = s.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
    return collapsed.count > max ? String(collapsed.prefix(max)) + "…" : collapsed
}

func tintFor(_ color: NSColor?) -> String {
    guard let c = color?.usingColorSpace(.sRGB) else { return "blue" }
    var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
    c.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
    if s < 0.15 { return "gray" }
    let d = h * 360
    switch d {
    case ..<15: return "red"
    case ..<40: return "orange"
    case ..<65: return "yellow"
    case ..<160: return "green"
    case ..<185: return "teal"
    case ..<200: return "cyan"
    case ..<245: return "blue"
    case ..<265: return "indigo"
    case ..<300: return "purple"
    case ..<345: return "pink"
    default: return "red"
    }
}

// MARK: - Plugin

final class PasteCal {
    let link: Link
    let env = ProcessInfo.processInfo.environment
    let features: Set<String>
    let fm = FileManager.default
    let dataDir: URL
    let cal = Calendar.current

    // settings
    var historySize = 12
    var maxEvents = 6
    var autoPaste = false
    var settingsMTime: Date?

    // clipboard
    var clips: [Clip] = []
    var nextID = 1
    var lastChange = NSPasteboard.general.changeCount

    // calendar
    let store = EKEventStore()
    var calState = "unknown"   // unknown | granted | denied | needRequest
    var selectedDay: Date
    var dayEvents: [EKEvent] = []
    var monthEventDays: Set<Int> = []
    var cellCache: [String: String] = [:]
    var gridMode = 0          // 0 = PNG @2x, 1 = PNG @1x, 2 = SF Symbols
    var lakePending = false

    // misc
    var axGranted = false
    var renderPending = false
    var lakeSeq = 0
    var lastDay: Date

    init(link: Link) {
        self.link = link
        features = Set((ProcessInfo.processInfo.environment["DYNAMICLAKE_PLUGIN_FEATURES"] ?? "")
            .split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) })
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        dataDir = base.appendingPathComponent("PasteCal", isDirectory: true)
        try? FileManager.default.createDirectory(at: dataDir.appendingPathComponent("images"), withIntermediateDirectories: true)
        selectedDay = Calendar.current.startOfDay(for: Date())
        lastDay = selectedDay
    }

    var hasLayout: Bool { features.contains("lakeLayout") }

    // MARK: start

    func start() {
        log("start; features=\(features.sorted().joined(separator: ","))")
        loadSettings()
        loadClips()
        link.startReading { [weak self] m in self?.handle(m) }

        NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: store, queue: .main) { [weak self] _ in
            self?.refreshEvents(); self?.scheduleRender()
        }

        setupCalendarAccess()

        Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in self?.pollPasteboard() }
        Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            guard let self else { return }
            if self.loadSettings() { self.trimClips(); self.saveClips(); self.scheduleRender() }
        }
        Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in self?.minuteTick() }

        render()
    }

    // MARK: settings

    @discardableResult
    func loadSettings() -> Bool {
        var values: [String: Any]?
        if let p = env["DYNAMICLAKE_PLUGIN_SETTINGS_PATH"] {
            let m = (try? fm.attributesOfItem(atPath: p))?[.modificationDate] as? Date
            if settingsMTime != nil, m == settingsMTime { return false }
            settingsMTime = m
            if let d = fm.contents(atPath: p),
               let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] {
                values = o["values"] as? [String: Any]
            }
        }
        if values == nil, let s = env["DYNAMICLAKE_PLUGIN_SETTINGS_JSON"], let d = s.data(using: .utf8),
           let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] {
            values = (o["values"] as? [String: Any]) ?? o
        }
        guard let v = values else { return false }
        let old = (historySize, maxEvents, autoPaste)
        if let n = v["historySize"] as? NSNumber { historySize = max(5, min(20, n.intValue)) }
        if let n = v["maxEvents"] as? NSNumber { maxEvents = max(2, min(10, n.intValue)) }
        if let b = v["autoPaste"] as? Bool {
            if b && !autoPaste { requestAccessibility() }
            autoPaste = b
        }
        return old != (historySize, maxEvents, autoPaste)
    }

    // MARK: clipboard storage

    var clipsFile: URL { dataDir.appendingPathComponent("clips.json") }

    func loadClips() {
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        if let d = try? Data(contentsOf: clipsFile), let c = try? dec.decode([Clip].self, from: d) {
            clips = c
            nextID = (c.map(\.id).max() ?? 0) + 1
        }
        sortClips()
    }

    func saveClips() {
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
        if let d = try? enc.encode(clips) { try? d.write(to: clipsFile, options: .atomic) }
    }

    func sortClips() {
        clips.sort { a, b in a.pinned != b.pinned ? a.pinned : a.date > b.date }
    }

    func trimClips() {
        sortClips()
        var unpinned = 0
        clips = clips.filter { c in
            if c.pinned { return true }
            unpinned += 1
            if unpinned > historySize { removeImage(c); return false }
            return true
        }
    }

    func removeImage(_ c: Clip) {
        if let f = c.image { try? fm.removeItem(at: dataDir.appendingPathComponent("images/\(f)")) }
    }

    // MARK: clipboard polling

    func pollPasteboard() {
        let pb = NSPasteboard.general
        guard pb.changeCount != lastChange else { return }
        lastChange = pb.changeCount
        let types = pb.types ?? []
        // เคารพแอปที่ซ่อนข้อมูล (เช่น password manager)
        let skip = ["org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType", "org.nspasteboard.AutoGeneratedType"]
        if types.contains(where: { skip.contains($0.rawValue) }) { return }

        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           let u = urls.first {
            let name = urls.count > 1 ? "\(u.lastPathComponent) +\(urls.count - 1)" : u.lastPathComponent
            addClip(kind: "file", text: name, path: u.path)
        } else if let s = pb.string(forType: .string), !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            addClip(kind: "text", text: String(s.prefix(100_000)))
        } else if let data = pb.data(forType: .png) ?? pb.data(forType: .tiff),
                  data.count < 25_000_000,
                  let rep = NSBitmapImageRep(data: data),
                  let png = rep.representation(using: .png, properties: [:]) {
            addClip(kind: "image", text: L.image(rep.pixelsWide, rep.pixelsHigh), imageData: png)
        }
    }

    func addClip(kind: String, text: String, path: String? = nil, imageData: Data? = nil) {
        if kind != "image",
           let i = clips.firstIndex(where: { $0.kind == kind && $0.text == text && $0.path == path }) {
            clips[i].date = Date()
        } else {
            var c = Clip(id: nextID, kind: kind, text: text, path: path, image: nil, pinned: false, date: Date())
            nextID += 1
            if let imageData {
                let name = "\(c.id).png"
                try? imageData.write(to: dataDir.appendingPathComponent("images/\(name)"))
                c.image = name
            }
            clips.append(c)
        }
        trimClips(); saveClips(); scheduleRender()
    }

    func copyClip(_ id: Int) {
        guard let i = clips.firstIndex(where: { $0.id == id }) else { return }
        let c = clips[i]
        let pb = NSPasteboard.general
        pb.clearContents()
        switch c.kind {
        case "file":
            if let p = c.path { pb.writeObjects([URL(fileURLWithPath: p) as NSURL]) }
        case "image":
            if let f = c.image, let d = try? Data(contentsOf: dataDir.appendingPathComponent("images/\(f)")) {
                pb.setData(d, forType: .png)
            }
        default:
            pb.setString(c.text, forType: .string)
        }
        lastChange = pb.changeCount
        clips[i].date = Date()
        sortClips(); saveClips(); scheduleRender()
        if autoPaste { pasteIntoFrontApp() }
    }

    // MARK: auto paste (ต้องได้ Accessibility)

    func requestAccessibility() {
        guard features.contains("permissions") else { return }
        link.send(["schemaVersion": 1, "type": "requestPermission", "requestID": "perm-ax", "permission": "accessibility"])
    }

    func pasteIntoFrontApp() {
        guard axGranted || AXIsProcessTrusted() else {
            if features.contains("permissions") {
                link.send(["schemaVersion": 1, "type": "permissionStatus", "requestID": "perm-ax", "permission": "accessibility"])
            }
            return
        }
        if hasLayout { link.send(["schemaVersion": 1, "type": "closeLake", "requestID": "close-paste"]) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            let src = CGEventSource(stateID: .combinedSessionState)
            let down = CGEvent(keyboardEventSource: src, virtualKey: 9, keyDown: true)   // kVK_ANSI_V
            let up = CGEvent(keyboardEventSource: src, virtualKey: 9, keyDown: false)
            down?.flags = .maskCommand; up?.flags = .maskCommand
            down?.post(tap: .cghidEventTap); up?.post(tap: .cghidEventTap)
        }
    }

    // MARK: calendar

    func eventKitAuthorized() -> Bool {
        let s = EKEventStore.authorizationStatus(for: .event)
        if #available(macOS 14.0, *) { return s == .fullAccess }
        return s == .authorized
    }

    func setupCalendarAccess() {
        if eventKitAuthorized() { calState = "granted"; refreshEvents(); return }
        if features.contains("permissions") {
            link.send(["schemaVersion": 1, "type": "requestPermission", "requestID": "perm-cal", "permission": "calendar"])
        } else {
            requestEventKit()
        }
    }

    func requestEventKit() {
        let done: (Bool) -> Void = { ok in
            DispatchQueue.main.async {
                self.calState = ok ? "granted" : "denied"
                self.refreshEvents(); self.scheduleRender()
            }
        }
        if #available(macOS 14.0, *) {
            store.requestFullAccessToEvents { ok, _ in done(ok) }
        } else {
            store.requestAccess(to: .event) { ok, _ in done(ok) }
        }
    }

    func refreshEvents() {
        guard calState == "granted" else { dayEvents = []; monthEventDays = []; return }
        let start = cal.startOfDay(for: selectedDay)
        guard let end = cal.date(byAdding: .day, value: 1, to: start) else { return }
        let pred = store.predicateForEvents(withStart: start, end: end, calendars: nil)
        dayEvents = store.events(matching: pred).sorted { a, b in
            a.isAllDay != b.isAllDay ? a.isAllDay : a.startDate < b.startDate
        }
        // วันที่มีนัดในเดือนที่แสดง (สำหรับขีดใต้ตัวเลข)
        guard let mStart = cal.date(from: cal.dateComponents([.year, .month], from: selectedDay)),
              let mEnd = cal.date(byAdding: .month, value: 1, to: mStart) else { return }
        var days = Set<Int>()
        for e in store.events(matching: store.predicateForEvents(withStart: mStart, end: mEnd, calendars: nil)) {
            var d = max(cal.startOfDay(for: e.startDate), mStart)
            let last = min(e.endDate.addingTimeInterval(-1), mEnd.addingTimeInterval(-1))
            var guardCount = 0
            while d <= last && guardCount < 32 {
                days.insert(cal.component(.day, from: d))
                d = cal.date(byAdding: .day, value: 1, to: d)!
                guardCount += 1
            }
        }
        monthEventDays = days
    }

    func minuteTick() {
        let today = cal.startOfDay(for: Date())
        if today != lastDay {           // ข้ามวัน
            if selectedDay == lastDay { selectedDay = today }
            lastDay = today
        }
        refreshEvents(); scheduleRender()
    }

    func moveMonth(_ delta: Int) {
        guard let first = cal.date(from: cal.dateComponents([.year, .month], from: selectedDay)),
              let target = cal.date(byAdding: .month, value: delta, to: first) else { return }
        let today = cal.startOfDay(for: Date())
        selectedDay = cal.isDate(target, equalTo: today, toGranularity: .month) ? today : target
        refreshEvents(); scheduleRender()
    }

    func moveDay(_ delta: Int) {
        if let d = cal.date(byAdding: .day, value: delta, to: selectedDay) { selectedDay = cal.startOfDay(for: d) }
        refreshEvents(); scheduleRender()
    }

    func openEvent(_ e: EKEvent?) {
        var opened = false
        if let e, let id = e.calendarItemExternalIdentifier ?? e.eventIdentifier,
           let enc = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
           let url = URL(string: "ical://ekevent/\(enc)?method=show&options=more") {
            opened = NSWorkspace.shared.open(url)
        }
        if !opened, let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.iCal") {
            NSWorkspace.shared.openApplication(at: app, configuration: NSWorkspace.OpenConfiguration())
        }
        if hasLayout { link.send(["schemaVersion": 1, "type": "closeLake", "requestID": "close-open"]) }
    }

    func timeString(_ e: EKEvent) -> String {
        if e.isAllDay { return L.allDay }
        let f = DateFormatter(); f.timeStyle = .short; f.dateStyle = .none
        return "\(f.string(from: e.startDate))–\(f.string(from: e.endDate))"
    }

    func eventDetails(_ e: EKEvent) -> String {
        let df = DateFormatter(); df.setLocalizedDateFormatFromTemplate("EEEEdMMMMyyyy")
        var s = "\(e.title ?? "")\n\(df.string(from: e.startDate)) \(timeString(e))"
        if let loc = e.location, !loc.isEmpty { s += "\n\(loc)" }
        if let n = e.notes, !n.isEmpty { s += "\n\n\(n)" }
        return String(s.prefix(20_000))
    }

    // MARK: messages

    func handle(_ m: [String: Any]) {
        switch m["type"] as? String {
        case "action":
            handleAction(m["actionID"] as? String ?? "")
        case "lakeOpened":
            refreshEvents(); scheduleRender()
        case "lakeClosed":
            let today = cal.startOfDay(for: Date())
            if selectedDay != today { selectedDay = today; refreshEvents(); scheduleRender() }
        case "response":
            let rid = m["requestID"] as? String ?? ""
            let status = m["permissionStatus"] as? String
            if rid == "perm-cal" || rid == "stat-cal" {
                if status == "granted" { requestEventKit() }
                else if status == "denied" { calState = "denied"; scheduleRender() }
                else { calState = "needRequest"; scheduleRender() }
            } else if rid == "perm-ax" {
                axGranted = (status == "granted")
            }
            if rid.hasPrefix("lake-") {
                if let ok = m["ok"] as? Bool, ok { lakePending = false }
                else { lakeFailed(m) }
            } else if let ok = m["ok"] as? Bool, !ok { log("response error: \(m)") }
        case "error":
            log("error: \(m["error"] ?? m)")
            if lakePending { lakeFailed(m) }
        default:
            break
        }
    }

    func handleAction(_ a: String) {
        let parts = a.split(separator: ":").map(String.init)
        guard parts.count >= 2 else { return }
        let arg = parts.count > 2 ? parts[2] : ""
        switch (parts[0], parts[1]) {
        case ("clip", "copy"):  if let id = Int(arg) { copyClip(id) }
        case ("clip", "pin"):
            if let id = Int(arg), let i = clips.firstIndex(where: { $0.id == id }) {
                clips[i].pinned.toggle(); trimClips(); saveClips(); scheduleRender()
            }
        case ("clip", "del"):
            if let id = Int(arg), let i = clips.firstIndex(where: { $0.id == id }) {
                removeImage(clips[i]); clips.remove(at: i); saveClips(); scheduleRender()
            }
        case ("clip", "clear"):
            clips.filter { !$0.pinned }.forEach(removeImage)
            clips.removeAll { !$0.pinned }; saveClips(); scheduleRender()
        case ("cal", "pm"):    moveMonth(-1)
        case ("cal", "nm"):    moveMonth(1)
        case ("cal", "prev"):  moveDay(-1)
        case ("cal", "next"):  moveDay(1)
        case ("cal", "today"):
            selectedDay = cal.startOfDay(for: Date()); refreshEvents(); scheduleRender()
        case ("cal", "day"):
            let f = DateFormatter(); f.calendar = Calendar(identifier: .gregorian); f.dateFormat = "yyyyMMdd"
            f.locale = Locale(identifier: "en_US_POSIX")
            if let d = f.date(from: arg) { selectedDay = cal.startOfDay(for: d); refreshEvents(); scheduleRender() }
        case ("cal", "open"):
            if let i = Int(arg), i < dayEvents.count { openEvent(dayEvents[i]) }
        case ("cal", "app"):   openEvent(nil)
        case ("cal", "copy"):
            if let i = Int(arg), i < dayEvents.count {
                let pb = NSPasteboard.general; pb.clearContents()
                pb.setString(eventDetails(dayEvents[i]), forType: .string)
                // ปล่อยให้ poll เก็บเข้า history ตามปกติ
            }
        case ("cal", "auth"):
            if features.contains("permissions") {
                link.send(["schemaVersion": 1, "type": "requestPermission", "requestID": "perm-cal", "permission": "calendar"])
            } else { requestEventKit() }
        default: break
        }
    }

    // MARK: rendering

    func lakeFailed(_ m: [String: Any]) {
        lakePending = false
        log("lake rejected (gridMode \(gridMode)): \(m["error"] ?? m)")
        if gridMode < 2 { gridMode += 1; cellCache.removeAll(); scheduleRender() }
    }

    func scheduleRender() {
        guard !renderPending else { return }
        renderPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
            self?.renderPending = false
            self?.render()
        }
    }

    func clipIcon(_ c: Clip) -> String {
        if c.pinned { return "pin.fill" }
        switch c.kind {
        case "file": return "doc"
        case "image": return "photo"
        default:
            let t = c.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if t.hasPrefix("http://") || t.hasPrefix("https://") { return "link" }
            return "text.alignleft"
        }
    }

    func clipRow(_ c: Clip, compact: Bool = false) -> J {
        if compact {
            return hstack([
                sym(clipIcon(c), size: 12, tint: c.pinned ? "yellow" : "gray", action: "clip:copy:\(c.id)", title: L.copy),
                text(oneLine(c.text, max: 40), style: "compact"),
            ], spacing: 4)
        }
        var row = hstack([
            sym(clipIcon(c), size: 14, tint: c.pinned ? "yellow" : "gray"),
            text(oneLine(c.text)),
            spacer(),
            button("doc.on.doc", action: "clip:copy:\(c.id)", tint: "gray", size: 16),
        ], spacing: 6)
        row["id"] = "clip-\(c.id)"
        row["contextMenu"] = [
            ["title": L.copy, "systemImage": "doc.on.doc", "actionID": "clip:copy:\(c.id)"],
            ["title": c.pinned ? L.unpin : L.pin, "systemImage": c.pinned ? "pin.slash" : "pin", "actionID": "clip:pin:\(c.id)"],
            ["title": L.delete, "systemImage": "trash", "actionID": "clip:del:\(c.id)", "role": "destructive"],
        ]
        switch c.kind {
        case "file":  if let p = c.path, fm.fileExists(atPath: p) { row["drag"] = ["filePath": p] }
        case "image": if let f = c.image { row["drag"] = ["filePath": dataDir.appendingPathComponent("images/\(f)").path] }
        default:      row["drag"] = ["text": String(c.text.prefix(20_000))]
        }
        return row
    }

    func eventRow(_ e: EKEvent, index i: Int, compact: Bool = false) -> J {
        let now = Date()
        let past = !e.isAllDay && e.endDate < now
        let ongoing = !e.isAllDay && e.startDate <= now && e.endDate > now
        let tint = tintFor(e.calendar?.color)
        let title = oneLine(e.title ?? "—", max: compact ? 30 : 70)
        if compact {
            return hstack([
                sym("circle.fill", size: 12, tint: tint),
                text(e.isAllDay ? title : "\(timeString(e).components(separatedBy: "–").first ?? "") \(title)", style: "compact"),
            ], spacing: 4)
        }
        var children: [J] = [
            sym("circle.fill", size: 12, tint: past ? "gray" : tint, action: "cal:open:\(i)", title: L.openCal),
            text(timeString(e), style: "compact", tint: "gray"),
            text(title, weight: past ? "regular" : "medium", tint: past ? "gray" : nil),
            spacer(),
        ]
        if ongoing { children.append(["type": "status", "status": "inProgress", "tint": tint, "size": 14]) }
        var row = hstack(children, spacing: 6)
        row["id"] = "ev-\(i)"
        row["contextMenu"] = [
            ["title": L.openCal, "systemImage": "calendar", "actionID": "cal:open:\(i)"],
            ["title": L.copyEvent, "systemImage": "doc.on.doc", "actionID": "cal:copy:\(i)"],
        ]
        row["drag"] = ["text": eventDetails(e)]
        return row
    }

    func dayTitle() -> String {
        let f = DateFormatter(); f.setLocalizedDateFormatFromTemplate("EEEdMMM")
        let s = f.string(from: selectedDay)
        return cal.isDateInToday(selectedDay) ? "\(s) · \(L.today)" : s
    }

    // MARK: month grid (แต่ละช่องเป็น PNG เล็ก ๆ ที่กดได้)

    static let cellPt: CGFloat = 26
    static let cellGap = 6

    func cellPNG(_ label: String, kind: String, marked: Bool) -> String {
        let scale: CGFloat = gridMode == 0 ? 2 : 1
        let key = "\(label)|\(kind)|\(marked)|\(scale)"
        if let c = cellCache[key] { return c }
        let pt = PasteCal.cellPt
        let px = Int(pt * scale)
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px,
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return "" }
        rep.size = NSSize(width: pt, height: pt)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        let r = NSRect(x: 0, y: 0, width: pt, height: pt)
        var fg = NSColor.white
        var font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        switch kind {
        case "today":
            NSColor(srgbRed: 0.93, green: 0.27, blue: 0.27, alpha: 1).setFill()
            NSBezierPath(ovalIn: r.insetBy(dx: 0.5, dy: 0.5)).fill()
        case "selected":
            NSColor(white: 1, alpha: 0.22).setFill()
            NSBezierPath(ovalIn: r.insetBy(dx: 0.5, dy: 0.5)).fill()
        case "header":
            fg = NSColor(white: 1, alpha: 0.45)
            font = NSFont.systemFont(ofSize: 11, weight: .semibold)
        default: break
        }
        let para = NSMutableParagraphStyle(); para.alignment = .center
        let str = NSAttributedString(string: label, attributes: [.font: font, .foregroundColor: fg, .paragraphStyle: para])
        let h = str.size().height
        str.draw(in: NSRect(x: 0, y: (pt - h) / 2 + (marked ? 1.5 : 0), width: pt, height: h))
        if marked {
            (kind == "today" ? NSColor.white : NSColor(srgbRed: 0.25, green: 0.55, blue: 1, alpha: 1)).setFill()
            NSBezierPath(roundedRect: NSRect(x: (pt - 10) / 2, y: 3.5, width: 10, height: 2.2), xRadius: 1.1, yRadius: 1.1).fill()
        }
        NSGraphicsContext.restoreGraphicsState()
        let b64 = rep.representation(using: .png, properties: [:])?.base64EncodedString() ?? ""
        cellCache[key] = b64
        return b64
    }

    func cell(_ label: String, kind: String, marked: Bool, action: String? = nil, title: String? = nil) -> J {
        if gridMode >= 2 {
            if kind == "header" { return text(label, style: "compact", tint: "gray") }
            let filled = kind == "today" || kind == "selected"
            let tint = kind == "today" ? "red" : (kind == "selected" ? "gray" : (marked ? "blue" : "white"))
            return sym("\(label).circle\(filled ? ".fill" : "")", size: Int(PasteCal.cellPt), tint: tint, action: action, title: title)
        }
        var o: J = ["type": "image", "source": "inlineData", "mimeType": "image/png",
                    "base64Data": cellPNG(label, kind: kind, marked: marked), "size": Int(PasteCal.cellPt)]
        if let action { o["actionID"] = action }
        if let title { o["title"] = title }
        return o
    }

    func monthHeader() -> J {
        let mf = DateFormatter(); mf.setLocalizedDateFormatFromTemplate("LLLL")
        let yf = DateFormatter(); yf.dateFormat = "y"   // ไม่ให้มี "BE" ต่อท้าย
        let isThisMonth = cal.isDate(selectedDay, equalTo: Date(), toGranularity: .month)
        return hstack([
            text(mf.string(from: selectedDay).uppercased(), weight: "bold", tint: "red"),
            text(yf.string(from: selectedDay), weight: "bold", tint: "gray"),
            spacer(),
            button("chevron.left", action: "cal:pm", tint: "gray", size: 16),
            button(isThisMonth && cal.isDateInToday(selectedDay) ? "circle.fill" : "circle", action: "cal:today", tint: "red", size: 12),
            button("chevron.right", action: "cal:nm", tint: "gray", size: 16),
        ], spacing: 6)
    }

    func monthGrid() -> [J] {
        guard let mStart = cal.date(from: cal.dateComponents([.year, .month], from: selectedDay)),
              let daysIn = cal.range(of: .day, in: .month, for: mStart)?.count else { return [] }
        let gap = PasteCal.cellGap
        let keyF = DateFormatter(); keyF.calendar = Calendar(identifier: .gregorian)
        keyF.locale = Locale(identifier: "en_US_POSIX"); keyF.dateFormat = "yyyyMMdd"
        let tipF = DateFormatter(); tipF.setLocalizedDateFormatFromTemplate("EEEEdMMMM")

        var rows: [J] = []
        let syms = cal.veryShortStandaloneWeekdaySymbols
        rows.append(hstack((0..<7).map { k in
            cell(syms[(cal.firstWeekday - 1 + k) % 7], kind: "header", marked: false)
        }, spacing: gap))

        let lead = (cal.component(.weekday, from: mStart) - cal.firstWeekday + 7) % 7
        var cells: [J] = Array(repeating: spacer(Int(PasteCal.cellPt)), count: lead)
        for day in 1...daysIn {
            let d = cal.date(byAdding: .day, value: day - 1, to: mStart)!
            let kind = cal.isDateInToday(d) ? "today" : (cal.isDate(d, inSameDayAs: selectedDay) ? "selected" : "normal")
            cells.append(cell(String(day), kind: kind, marked: monthEventDays.contains(day),
                              action: "cal:day:\(keyF.string(from: d))", title: tipF.string(from: d)))
            if cells.count == 7 { rows.append(hstack(cells, spacing: gap)); cells = [] }
        }
        if !cells.isEmpty { rows.append(hstack(cells, spacing: gap)) }
        return rows
    }

    func buildColumns(maxClips: Int, maxEv: Int) -> [J] {
        // ซ้าย: คลิปบอร์ด
        let shownClips = Array(clips.prefix(maxClips))
        let clipRows: [J] = shownClips.isEmpty
            ? [text(L.emptyClips, style: "compact", tint: "gray")]
            : shownClips.map { clipRow($0) }
        let left = vstack([
            hstack([
                sym("doc.on.clipboard", size: 16, tint: "cyan"),
                text(L.clipboard, weight: "semibold"),
                spacer(),
                button("trash", action: "clip:clear", tint: "gray", size: 16),
            ], spacing: 6),
            scroll(clipRows),
        ], spacing: 6)

        // ขวา: ปฏิทิน
        var evRows: [J]
        switch calState {
        case "granted":
            if dayEvents.isEmpty {
                evRows = [text(L.noEvents, style: "compact", tint: "gray")]
            } else {
                evRows = dayEvents.prefix(maxEv).enumerated().map { eventRow($1, index: $0) }
                if dayEvents.count > maxEv { evRows.append(text(L.more(dayEvents.count - maxEv), style: "compact", tint: "gray")) }
            }
        case "denied":
            evRows = [text(L.denied, style: "compact", tint: "orange")]
        default:
            evRows = [hstack([
                text(L.needAccess, style: "compact", tint: "gray"), spacer(),
                button(nil, action: "cal:auth", shape: "roundedRect", tint: "blue", size: 20, title: L.allow),
            ])]
        }
        // stack รับลูกได้สูงสุด 16 ตัว จึงห่อ grid และรายการนัดไว้ใน vstack ย่อย
        // หัวเดือนอยู่กับที่ ส่วนปฏิทิน + นัดของวันเลื่อนได้ (scroll รับลูกได้ 50 ตัว)
        var scrollRows: [J] = monthGrid()
        scrollRows.append(spacer(2))
        scrollRows.append(text(dayTitle(), style: "compact", weight: "semibold", tint: "gray"))
        scrollRows += evRows
        let right = vstack([
            monthHeader(),
            scroll(scrollRows, spacing: 4),
        ], spacing: 6)

        return [hstack([left, spacer(14), right], spacing: 0)]
    }

    func buildGlance() -> J {
        let gClips: [J] = clips.prefix(3).map { clipRow($0, compact: true) }
        let gEvents: [J] = calState == "granted"
            ? dayEvents.prefix(3).enumerated().map { eventRow($1, index: $0, compact: true) }
            : []
        return [
            "hideHeader": true,
            "content": [
                hstack([
                    vstack([sym("doc.on.clipboard", size: 14, tint: "cyan")] + (gClips.isEmpty ? [text("—", style: "compact", tint: "gray")] : gClips), spacing: 4),
                    spacer(8),
                    vstack([sym("calendar", size: 14, tint: "red")] + (gEvents.isEmpty ? [text(L.noEvents, style: "compact", tint: "gray")] : gEvents), spacing: 4),
                ], spacing: 0),
            ],
        ]
    }

    func render() {
        lakeSeq += 1
        guard hasLayout else {
            // DynamicLake รุ่นเก่า: ไม่มี stacks ให้ใช้
            link.send(["schemaVersion": 1, "requestID": "lake-\(lakeSeq)", "type": "lake",
                       "lake": ["title": text("PasteCal"), "subtitle": text("Update DynamicLake to use this plugin")]])
            return
        }
        // คุมขนาด message และงบ component (≤160)
        let limit = features.contains("imageAssets") ? 250_000 : 62_000
        var cmd: J = [:]
        while true {
            var mc = historySize, me = maxEvents
            var content = buildColumns(maxClips: mc, maxEv: me)
            while countComponents(content) > 155 && (mc > 3 || me > 3) {
                if mc >= me && mc > 3 { mc -= 1 } else if me > 3 { me -= 1 }
                content = buildColumns(maxClips: mc, maxEv: me)
            }
            let lake: J = ["hideHeader": true, "content": content, "glance": buildGlance()]
            cmd = ["schemaVersion": 1, "requestID": "lake-\(lakeSeq)", "type": "lake", "lake": lake]
            let bytes = (try? JSONSerialization.data(withJSONObject: cmd))?.count ?? 0
            if bytes <= limit || gridMode >= 2 {
                if lakeSeq <= 2 || bytes > limit { log("lake bytes=\(bytes) limit=\(limit) gridMode=\(gridMode) components=\(countComponents(content))") }
                break
            }
            log("lake too big (\(bytes) B) at gridMode \(gridMode) -> step down")
            gridMode += 1; cellCache.removeAll()
        }
        lakePending = true
        link.send(cmd)
    }
}

// MARK: - main

guard let sockPath = ProcessInfo.processInfo.environment["DYNAMICLAKE_JSON_SOCKET"] else {
    log("DYNAMICLAKE_JSON_SOCKET is missing — launch the plugin from DynamicLake.")
    exit(1)
}
guard let link = Link(path: sockPath) else {
    log("Cannot connect to \(sockPath)")
    exit(1)
}
let plugin = PasteCal(link: link)
plugin.start()
RunLoop.main.run()
