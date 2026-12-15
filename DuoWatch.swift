import AppKit
import CoreImage
import IOKit.pwr_mgt

// DuoWatch: menu bar app that watches Apple Store pickup stock near a ZIP code
// and pushes an alert to the phone through ntfy when something comes in.
// usage: DuoWatch [--selftest]
setvbuf(stdout, nil, _IOLBF, 0)

let appDir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    .appendingPathComponent("DuoWatch")
func file(_ name: String) -> URL { appDir.appendingPathComponent(name) }

func logLine(_ s: String) {
    let line = "\(DateFormatter.localizedString(from: Date(), dateStyle: .short, timeStyle: .medium))  \(s)\n"
    print(line, terminator: "")
    if let h = try? FileHandle(forWritingTo: file("log.txt")) {
        h.seekToEndOfFile(); h.write(line.data(using: .utf8)!); try? h.close()
    } else {
        try? line.write(to: file("log.txt"), atomically: true, encoding: .utf8)
    }
}

func loadJSON(_ url: URL) -> [String: Any]? {
    guard let d = try? Data(contentsOf: url) else { return nil }
    return (try? JSONSerialization.jsonObject(with: d)) as? [String: Any]
}

func saveJSON(_ obj: Any, _ url: URL) {
    if let d = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]) {
        try? d.write(to: url, options: .atomic)
    }
}

func ago(_ t: Double?) -> String {
    guard let t else { return "never" }
    let s = Int(Date().timeIntervalSince1970 - t)
    if s < 60 { return "\(s)s ago" }
    if s < 3600 { return "\(s / 60) min ago" }
    if s < 86400 { return "\(s / 3600) hr ago" }
    return "\(s / 86400) days ago"
}

// MARK: - HTTP

struct HTTPError: Error, CustomStringConvertible {
    let code: Int
    var description: String { code == 541 ? "Apple rate limit (541)" : "HTTP \(code)" }
}

func http(_ url: String, method: String = "GET", body: String? = nil, headers: [String: String] = [:],
          timeout: Double = 15, retry: Bool = true) throws -> Data {
    do { return try httpOnce(url, method, body, headers, timeout) }
    catch let e as URLError where retry && [.networkConnectionLost, .timedOut, .cannotConnectToHost].contains(e.code) {
        // the first connection of a fresh process sometimes gets dropped; one retry clears it
        Thread.sleep(forTimeInterval: 2)
        return try httpOnce(url, method, body, headers, timeout)
    }
}

private func httpOnce(_ url: String, _ method: String, _ body: String?, _ headers: [String: String],
                      _ timeout: Double) throws -> Data {
    var req = URLRequest(url: URL(string: url)!, timeoutInterval: timeout)
    req.httpMethod = method
    req.setValue("Mozilla/5.0 (Macintosh)", forHTTPHeaderField: "User-Agent")
    for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
    if let body { req.httpBody = body.data(using: .utf8) }
    let sem = DispatchSemaphore(value: 0)
    var result: Result<Data, Error> = .failure(HTTPError(code: 0))
    URLSession.shared.dataTask(with: req) { data, resp, err in
        if let err { result = .failure(err) }
        else if let r = resp as? HTTPURLResponse, r.statusCode != 200 { result = .failure(HTTPError(code: r.statusCode)) }
        else { result = .success(data ?? Data()) }
        sem.signal()
    }.resume()
    sem.wait()
    return try result.get()
}

// MARK: - Settings + items

final class Store {
    static let shared = Store()
    private let lock = NSLock()

    private func config() -> [String: Any] { loadJSON(file("config.json")) ?? [:] }
    private func update(_ edit: (inout [String: Any]) -> Void) {
        lock.lock(); defer { lock.unlock() }
        var c = config(); edit(&c); saveJSON(c, file("config.json"))
    }

    var zip: String {
        get { config()["zip"] as? String ?? "" }
        set { update { $0["zip"] = newValue } }
    }
    var maxMiles: Double {
        get { config()["maxMiles"] as? Double ?? 50 }
        set { update { $0["maxMiles"] = newValue } }
    }
    var topic: String {
        if let t = config()["topic"] as? String { return t }
        var bytes = [UInt8](repeating: 0, count: 12)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        let t = "dw-" + bytes.map { String(format: "%02x", $0) }.joined()
        update { $0["topic"] = t }
        return t
    }
    var isSetUp: Bool { !zip.isEmpty && config()["setUp"] as? Bool == true }
    func markSetUp() { update { $0["setUp"] = true } }

    var items: [String: [String: Any]] { config()["items"] as? [String: [String: Any]] ?? [:] }
    var watchedParts: [String] { items.filter { $0.value["on"] as? Bool ?? false }.keys.sorted() }
    func isWatched(_ p: String) -> Bool { items[p]?["on"] as? Bool ?? false }

    func setWatched(_ parts: [(String, String)], _ on: Bool) {
        update { c in
            var raw = c["items"] as? [String: [String: Any]] ?? [:]
            for (part, name) in parts {
                var e = raw[part] ?? ["name": name]
                if (e["name"] as? String ?? part) == part { e["name"] = name }
                e["on"] = on
                raw[part] = e
            }
            c["items"] = raw
        }
    }
    func rename(_ titles: [String: String]) {
        update { c in
            var raw = c["items"] as? [String: [String: Any]] ?? [:]
            for (p, t) in titles where raw[p] != nil { raw[p]!["name"] = t }
            c["items"] = raw
        }
    }
    func unwatchAll() {
        update { c in
            var raw = c["items"] as? [String: [String: Any]] ?? [:]
            for k in raw.keys { raw[k]!["on"] = false }
            c["items"] = raw
        }
    }
}

// MARK: - Alerts

func notifyPhone(_ title: String, _ body: String, priority: String = "urgent", click: String? = nil) throws {
    var h = ["Title": title, "Priority": priority, "Tags": "iphone"]
    if let click { h["Click"] = click }
    _ = try http("https://ntfy.sh/\(Store.shared.topic)", method: "POST", body: body, headers: h, timeout: 10)
}

func notifyMac(_ title: String, _ body: String) {
    let q = { (s: String) in s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") }
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
    p.arguments = ["-e", "display notification \"\(q(body))\" with title \"\(q(title))\" sound name \"Glass\""]
    try? p.run()
}

// MARK: - Stock check

/// Returns (available "Name @ Store (N mi)" strings, Apple's product titles by part).
func checkStock(parts: [String], zip: String, maxMiles: Double) throws -> (Set<String>, [String: String]) {
    var q = URLComponents(string: "https://www.apple.com/shop/retail/pickup-message")!
    q.queryItems = [URLQueryItem(name: "location", value: zip)] +
        parts.enumerated().map { URLQueryItem(name: "parts.\($0.offset)", value: $0.element) }
    return try parseStock(try http(q.url!.absoluteString, headers: ["Accept": "application/json"], timeout: 12),
                          parts: parts, maxMiles: maxMiles)
}

func parseStock(_ data: Data, parts: [String], maxMiles: Double) throws -> (Set<String>, [String: String]) {
    guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
          let body = root["body"] as? [String: Any], let stores = body["stores"] as? [[String: Any]] else {
        throw NSError(domain: "DuoWatch", code: 1, userInfo: [NSLocalizedDescriptionKey: "unexpected response from Apple"])
    }
    var avail = Set<String>(), titles: [String: String] = [:]
    for s in stores {
        let dist = s["storedistance"] ?? s["storeDistanceWithUnit"] ?? "999"
        let miles = (dist as? Double) ?? Double(String(describing: dist).split(separator: " ").first ?? "999") ?? 999
        guard miles <= maxMiles, let pa = s["partsAvailability"] as? [String: [String: Any]] else { continue }
        let store = s["storeName"] as? String ?? "?"
        for p in parts {
            guard let v = pa[p] else { continue }
            let title = ((v["messageTypes"] as? [String: Any])?["regular"] as? [String: Any])?["storePickupProductTitle"] as? String ?? p
            titles[p] = title
            if v["pickupDisplay"] as? String == "available" { avail.insert("\(title) @ \(store) (\(Int(miles)) mi)") }
        }
    }
    if titles.isEmpty, !stores.isEmpty {
        throw NSError(domain: "DuoWatch", code: 2, userInfo: [NSLocalizedDescriptionKey: "Apple didn't recognise those part numbers"])
    }
    return (avail, titles)
}

// MARK: - Watcher

final class Watcher {
    static let interval = 90.0          // faster than this gets blocked by Apple within an hour
    static let hours = 8..<21           // local time
    static let backoffMax = 1800.0

    private let lock = NSLock()
    private var generation = 0
    private var checkNow = false
    private(set) var running = false
    private(set) var isChecking = false
    private var _status: [String: Any] = ["state": "stopped"]
    var status: [String: Any] { lock.lock(); defer { lock.unlock() }; return _status }
    var onChange: (() -> Void)?

    private func set(_ s: [String: Any]) {
        lock.lock(); _status = s.merging(["time": Date().timeIntervalSince1970]) { a, _ in a }; lock.unlock()
        DispatchQueue.main.async { self.onChange?() }
    }

    func start() {
        guard !running else { return }
        running = true
        generation += 1
        let gen = generation
        set(["state": "starting"])
        Thread { self.loop(gen) }.start()
        logLine("watcher started")
    }

    func stop() {
        running = false
        generation += 1
        set(["state": "stopped"])
        logLine("watcher stopped")
    }

    func poke() { checkNow = true }

    /// Sleeps up to `secs`, waking early if stopped or poked.
    private func nap(_ secs: Double, _ gen: Int) {
        let end = Date().addingTimeInterval(secs)
        while Date() < end, gen == generation, !checkNow { Thread.sleep(forTimeInterval: 0.5) }
        checkNow = false
    }

    private func loop(_ gen: Int) {
        var last = Set(loadJSON(file("state.json"))?["available"] as? [String] ?? [])
        var errors = 0
        while gen == generation {
            let st = Store.shared
            if !Watcher.hours.contains(Calendar.current.component(.hour, from: Date())) {
                set(["state": "off_hours"]); nap(60, gen); continue
            }
            let parts = st.watchedParts
            if parts.isEmpty || st.zip.isEmpty {
                set(["state": parts.isEmpty ? "no_items" : "no_zip"]); nap(5, gen); continue
            }
            do {
                isChecking = true; DispatchQueue.main.async { self.onChange?() }
                defer { isChecking = false; DispatchQueue.main.async { self.onChange?() } }
                let (now, titles) = try checkStock(parts: parts, zip: st.zip, maxMiles: st.maxMiles)
                if errors >= 2 {
                    logLine("recovered after \(errors) failures")
                    try? notifyPhone("DuoWatch back", "Apple is answering again; checks resumed.", priority: "default")
                }
                errors = 0
                let named = st.items
                if titles.contains(where: { named[$0.key]?["name"] as? String != $0.value }) { st.rename(titles) }
                let new = now.subtracting(last)
                if !new.isEmpty {
                    let body = new.sorted().joined(separator: "\n")
                    logLine("AVAILABLE: " + body.replacingOccurrences(of: "\n", with: "; "))
                    try? notifyPhone("In stock!", body, click: "https://www.apple.com/shop/bag")
                    notifyMac("In stock!", body)
                } else if now != last {
                    logLine("gone: " + last.subtracting(now).sorted().joined(separator: "; "))
                }
                last = now
                saveJSON(["available": now.sorted()], file("state.json"))
                set(["state": "ok", "available": now.sorted(), "watching": parts.count])
                nap(Watcher.interval, gen)
            } catch {
                errors += 1
                logLine("error \(errors): \(error)")
                if errors < 2 { set(["state": "error", "error": "\(error)"]); nap(Watcher.interval, gen); continue }
                let wait = min(Watcher.backoffMax, 60 * pow(2, Double(errors - 1)))
                if errors == 2 {
                    try? notifyPhone("DuoWatch paused", "Apple is refusing checks (\(error)). Retrying with longer waits; you'll get a message when it's back.",
                                     priority: "default")
                }
                set(["state": "backoff", "error": "\(error)", "until": Date().timeIntervalSince1970 + wait])
                nap(wait, gen)
            }
        }
    }
}

// MARK: - Catalog (Apple's public store pages -> category / product / part)

enum Catalog {
    static let sections = ["buy-iphone": "iPhone", "buy-mac": "Mac", "buy-ipad": "iPad", "buy-watch": "Watch",
                           "buy-airpods": "AirPods", "buy-vision": "Vision", "buy-home": "Home & TV",
                           "buy-homepod": "Home & TV", "buy-tv": "Home & TV"]
    static let indexes = ["/shop", "/shop/buy-iphone", "/shop/buy-mac", "/shop/buy-ipad", "/shop/buy-watch",
                          "/shop/buy-vision", "/shop/buy-home", "/airpods/", "/airpods-pro/", "/airpods-max/",
                          "/homepod/", "/tv-home/"]
    static let extra = ["/shop/buy-airpods/airpods-pro-3": "AirPods", "/shop/buy-airpods/airpods-max": "AirPods",
                        "/shop/buy-airpods/airpods-4": "AirPods"]
    static let order = ["iPhone", "Mac", "iPad", "AirPods", "Watch", "Vision", "Home & TV"]
    static var refreshing = false

    static func matches(_ pattern: String, _ s: String) -> [[String]] {
        let re = try! NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators])
        return re.matches(in: s, range: NSRange(s.startIndex..., in: s)).map { m in
            (0..<m.numberOfRanges).map { Range(m.range(at: $0), in: s).map { String(s[$0]) } ?? "" }
        }
    }

    static func page(_ path: String) -> String {
        (try? http("https://www.apple.com" + path, timeout: 20)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
    }

    static func familyPage(_ path: String) -> (String, [String: [String: Any]]) { parseFamily(page(path), path) }

    static func parseFamily(_ html: String, _ path: String) -> (String, [String: [String: Any]]) {
        var label = matches(#"<title>\s*(?:Buy\s+)?(.*?)\s*-\s*Apple"#, html).first?[1]
            ?? path.split(separator: "/").last.map { $0.replacingOccurrences(of: "-", with: " ").capitalized } ?? path
        label = label.replacingOccurrences(of: "&amp;", with: "&").replacingOccurrences(of: #"^Shop\s+"#, with: "", options: .regularExpression)
        var parts: [String: [String: Any]] = [:]
        let product = #"\{"sku":"[A-Z0-9]+","partNumber":"([A-Z0-9]+/A)","price":\{"fullPrice":([\d.]+)\},"category":"[^"]*","name":"((?:[^"\\]|\\.)*)"\}"#
        for m in matches(product, html) {
            let name = (try? JSONSerialization.jsonObject(with: Data("\"\(m[3])\"".utf8), options: .fragmentsAllowed)) as? String ?? m[3]
            parts[m[1]] = ["name": name, "price": Double(m[2]) ?? 0]
        }
        // Macs list preconfigured models without a name; build one from their dimensions
        for m in matches(#""type":"PRECONFIGURED_BTR","btrOrFdPartNumber":"([A-Z0-9]+/A)".{0,900}?"dimensions":\{([^}]*)\}"#, html)
        where parts[m[1]] == nil {
            var d: [String: String] = [:]
            for kv in matches(#""([^"]+)":"([^"]*)""#, m[2]) { d[kv[1]] = kv[2] }
            var bits = [d["chassis-dimensionScreensize"]?.replacingOccurrences(of: "inch", with: "-inch") ?? "",
                        d["chassis-dimensionColor"]?.replacingOccurrences(of: "-", with: " ").capitalized ?? ""]
            if let cg = d["processor-cpuCoreCount-gpuCoreCount"]?.split(separator: "-"), cg.count >= 2 {
                bits.append("\(cg[0])-core CPU/\(cg[1])-core GPU")
            }
            parts[m[1]] = ["name": ([label] + bits.filter { !$0.isEmpty }).joined(separator: " ")]
        }
        return (label, parts)
    }

    /// Rebuilds the given categories (all when empty). Runs on a background thread, ~1.5s between pages.
    static func refresh(_ wanted: Set<String>, done: @escaping () -> Void) {
        guard !refreshing else { return }
        refreshing = true
        Thread {
            var cat = loadJSON(file("catalog.json")) ?? [:]
            var cats = cat["categories"] as? [String: [String: Any]] ?? [:]
            for c in (wanted.isEmpty ? Set(sections.values) : wanted) { cats[c] = [:] }
            var fams = extra.filter { wanted.isEmpty || wanted.contains($0.value) }
            for idx in indexes {
                for m in matches(#"/shop/(buy-[a-z]+)/([a-z0-9-]+)"#, page(idx)) {
                    if let c = sections[m[1]], m[2] != "carrier-offers", wanted.isEmpty || wanted.contains(c) {
                        fams["/shop/\(m[1])/\(m[2])"] = c
                    }
                }
                Thread.sleep(forTimeInterval: 1.5)
            }
            for (path, c) in fams.sorted(by: { $0.key < $1.key }) {
                let (label, parts) = familyPage(path)
                if !parts.isEmpty {
                    var group = cats[c] as? [String: [String: Any]] ?? [:]
                    var fam = group[label] ?? ["url": "https://www.apple.com" + path, "parts": [String: Any]()]
                    fam["parts"] = (fam["parts"] as? [String: Any] ?? [:]).merging(parts) { _, b in b }
                    group[label] = fam
                    cats[c] = group
                }
                Thread.sleep(forTimeInterval: 1.5)
            }
            cat["categories"] = cats.filter { !(($0.value as? [String: Any])?.isEmpty ?? true) }
            cat["updated"] = Date().timeIntervalSince1970
            saveJSON(cat, file("catalog.json"))
            logLine("catalog refreshed (\(wanted.isEmpty ? "all" : wanted.sorted().joined(separator: ", ")))")
            DispatchQueue.main.async { refreshing = false; done() }
        }.start()
    }

    struct Part { let part: String; let name: String; let price: Double? }

    static func load() -> (updated: Double?, cats: [(String, [(String, String, [Part])])]) {
        guard let c = loadJSON(file("catalog.json")),
              let cats = c["categories"] as? [String: [String: [String: Any]]] else { return (nil, []) }
        let sorted = cats.keys.sorted { (order.firstIndex(of: $0) ?? 99, $0) < (order.firstIndex(of: $1) ?? 99, $1) }
        return (c["updated"] as? Double, sorted.map { cat in
            (cat, cats[cat]!.keys.sorted().map { fam in
                let f = cats[cat]![fam]!
                let parts = (f["parts"] as? [String: [String: Any]] ?? [:]).map {
                    Part(part: $0.key, name: $0.value["name"] as? String ?? $0.key, price: $0.value["price"] as? Double)
                }.sorted { $0.name < $1.name }
                return (fam, f["url"] as? String ?? "", parts)
            })
        })
    }

    static func name(_ part: String) -> String? {
        for (_, fams) in load().cats { for (_, _, ps) in fams { if let p = ps.first(where: { $0.part == part }) { return p.name } } }
        return nil
    }
}

// MARK: - Setup window

final class SetupWindow: NSObject, NSWindowDelegate {
    let window: NSWindow
    let zipField = NSTextField()
    let miles = NSPopUpButton()
    let testResult = NSTextField(labelWithString: "")
    var onDone: (() -> Void)?

    override init() {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 460, height: 560),
                          styleMask: [.titled, .closable], backing: .buffered, defer: false)
        super.init()
        window.title = "DuoWatch Setup"
        window.isReleasedWhenClosed = false
        window.delegate = self
        let st = Store.shared

        func label(_ s: String, bold: Bool = false, size: CGFloat = 13) -> NSTextField {
            let l = NSTextField(wrappingLabelWithString: s)
            l.font = bold ? .boldSystemFont(ofSize: size) : .systemFont(ofSize: size)
            l.preferredMaxLayoutWidth = 400
            return l
        }

        zipField.stringValue = st.zip
        zipField.placeholderString = "e.g. 95014"
        zipField.widthAnchor.constraint(equalToConstant: 110).isActive = true
        miles.addItems(withTitles: ["10 miles", "25 miles", "50 miles", "100 miles"])
        miles.selectItem(withTitle: "\(Int(st.maxMiles)) miles")
        let zipRow = NSStackView(views: [label("ZIP code:"), zipField, label("within"), miles])

        let topic = NSTextField(labelWithString: st.topic)
        topic.font = .monospacedSystemFont(ofSize: 14, weight: .semibold)
        topic.isSelectable = true
        let copy = NSButton(title: "Copy", target: self, action: #selector(copyTopic))
        let qr = NSImageView(image: SetupWindow.qr("https://ntfy.sh/\(st.topic)"))
        qr.widthAnchor.constraint(equalToConstant: 150).isActive = true
        qr.heightAnchor.constraint(equalToConstant: 150).isActive = true

        let test = NSButton(title: "Send Test Alert", target: self, action: #selector(sendTest))
        let start = NSButton(title: "Save & Start Watching", target: self, action: #selector(save))
        start.keyEquivalent = "\r"

        let stack = NSStackView(views: [
            label("Get Apple Store pickup alerts on your iPhone", bold: true, size: 16),
            label("1. Where do you want to pick up?", bold: true), zipRow,
            label("2. Install the free ntfy app on your iPhone (App Store), tap +, and subscribe to this topic:", bold: true),
            NSStackView(views: [topic, copy]), qr,
            label("Tip: scan the code with your iPhone camera to open the topic, or AirDrop/paste the name into ntfy. Keep the topic private; anyone with it can see your alerts."),
            label("3. Check it works:", bold: true), NSStackView(views: [test, testResult]),
            label("Then pick what to watch from the menu bar: Browse Apple Products, or paste part numbers."),
            start,
        ])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 24, bottom: 20, right: 24)
        window.contentView = stack
        window.center()
    }

    static func qr(_ s: String) -> NSImage {
        let f = CIFilter(name: "CIQRCodeGenerator")!
        f.setValue(Data(s.utf8), forKey: "inputMessage")
        let img = f.outputImage!.transformed(by: CGAffineTransform(scaleX: 6, y: 6))
        let rep = NSCIImageRep(ciImage: img)
        let out = NSImage(size: rep.size); out.addRepresentation(rep)
        return out
    }

    func show() { NSApp.activate(ignoringOtherApps: true); window.makeKeyAndOrderFront(nil) }

    func storeFields() {
        Store.shared.zip = zipField.stringValue.trimmingCharacters(in: .whitespaces)
        Store.shared.maxMiles = Double(miles.titleOfSelectedItem?.split(separator: " ").first ?? "50") ?? 50
    }

    @objc func copyTopic() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(Store.shared.topic, forType: .string)
    }

    @objc func sendTest() {
        testResult.stringValue = "Sending…"
        DispatchQueue.global().async {
            let ok = (try? notifyPhone("DuoWatch test", "If you see this, alerts work.", priority: "high")) != nil
            DispatchQueue.main.async { self.testResult.stringValue = ok ? "Sent — check your iPhone" : "Couldn't reach ntfy — check internet" }
        }
    }

    @objc func save() {
        let zip = zipField.stringValue.trimmingCharacters(in: .whitespaces)
        guard zip.range(of: #"^\d{5}$"#, options: .regularExpression) != nil else {
            let a = NSAlert(); a.messageText = "Enter a 5-digit US ZIP code"; a.runModal(); return
        }
        storeFields()
        Store.shared.markSetUp()
        window.close()
        onDone?()
    }
}

// MARK: - Menu bar app

final class App: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    let watcher = Watcher()
    var setup: SetupWindow?
    var pulse: Timer?
    var pulseStep = 0
    var awake: IOPMAssertionID = 0
    var screen: IOPMAssertionID = 0
    var keepScreenOn: Bool {
        get { UserDefaults.standard.bool(forKey: "keepScreenOn") }
        set { UserDefaults.standard.set(newValue, forKey: "keepScreenOn"); applyScreen() }
    }

    func applyScreen() {
        if keepScreenOn, screen == 0 {
            IOPMAssertionCreateWithName(kIOPMAssertionTypeNoDisplaySleep as CFString,
                                        IOPMAssertionLevel(kIOPMAssertionLevelOn), "DuoWatch keep screen on" as CFString, &screen)
        } else if !keepScreenOn, screen != 0 {
            IOPMAssertionRelease(screen); screen = 0
        }
    }

    func applicationDidFinishLaunching(_ n: Notification) {
        installEditMenu()
        // keep the Mac from sleeping (the screen can still turn off)
        IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
                                    IOPMAssertionLevel(kIOPMAssertionLevelOn), "DuoWatch checking stock" as CFString, &awake)
        applyScreen()
        item.button?.imagePosition = .imageOnly
        let menu = NSMenu(); menu.delegate = self; item.menu = menu
        watcher.onChange = { [weak self] in self?.refreshTitle() }
        Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in self?.refreshTitle() }
        if Store.shared.isSetUp { watcher.start() } else { openSetup() }
        refreshTitle()
    }

    /// Accessory apps have no menu bar, so ⌘V/⌘C don't reach text fields without this.
    func installEditMenu() {
        let main = NSMenu(), editItem = NSMenuItem(), edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit; main.addItem(editItem); NSApp.mainMenu = main
    }

    /// What the menu bar icon shows. Like iOS: shape = what it is, fill = activity, color only when it needs you.
    enum Look { case watching, sleeping, stopped, trouble, inStock }

    /// (icon look, longer menu text)
    func statusText() -> (Look, String) {
        let s = watcher.status
        let t = s["time"] as? Double
        switch s["state"] as? String ?? "" {
        case "ok":
            let avail = s["available"] as? [String] ?? []
            if !avail.isEmpty { return (.inStock, "IN STOCK: \(avail.joined(separator: "; "))") }
            return (.watching, "Watching \(s["watching"] as? Int ?? 0) · checked \(ago(t))")
        case "starting": return (.watching, "Starting")
        case "error": return (.trouble, "Check failed, retrying")
        case "backoff":
            let mins = max(0, Int(((s["until"] as? Double ?? 0) - Date().timeIntervalSince1970) / 60))
            return (.trouble, "Apple refusing checks · retry in \(mins) min")
        case "off_hours": return (.sleeping, "Sleeping until \(Watcher.hours.lowerBound)am")
        case "no_items": return (.stopped, "Pick something to watch below")
        case "no_zip": return (.stopped, "Finish setup")
        default: return (.stopped, "Stopped")
        }
    }

    func refreshTitle() {
        let (look, detail) = statusText()
        item.button?.toolTip = "DuoWatch: \(watcher.isChecking ? "checking now…" : detail)"
        if watcher.isChecking, look != .inStock {
            if pulse == nil {
                pulseStep = 0
                pulse = Timer.scheduledTimer(withTimeInterval: 0.22, repeats: true) { [weak self] _ in
                    guard let self else { return }
                    self.pulseStep += 1
                    self.drawIcon(.watching, waves: [0, 0.34, 0.67, 1][self.pulseStep % 4])
                }
            }
            return
        }
        pulse?.invalidate(); pulse = nil
        drawIcon(look, waves: look == .watching || look == .inStock ? 1 : 0)
    }

    /// watching: full waves · checking: waves fill in turn · sleeping: dot only
    /// stopped: dimmed · trouble: orange · in stock: green bag
    func drawIcon(_ look: Look, waves: Double) {
        let name = look == .inStock ? "bag.fill" : "dot.radiowaves.left.and.right"
        let img = NSImage(systemSymbolName: name, variableValue: waves, accessibilityDescription: "DuoWatch")
        img?.isTemplate = true
        item.button?.image = img
        item.button?.appearsDisabled = look == .stopped
        item.button?.contentTintColor = look == .inStock ? .systemGreen : look == .trouble ? .systemOrange : nil
    }

    // MARK: Menu

    func header(_ m: NSMenu, _ t: String) {
        if #available(macOS 14, *) { m.addItem(.sectionHeader(title: t)) }
        else { let i = NSMenuItem(title: t.uppercased(), action: nil, keyEquivalent: ""); i.isEnabled = false; m.addItem(i) }
    }
    func info(_ m: NSMenu, _ t: String, symbol: String? = nil) {
        let i = NSMenuItem(title: t, action: nil, keyEquivalent: ""); i.isEnabled = false
        if let symbol { i.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
        m.addItem(i)
    }
    @discardableResult
    func action(_ m: NSMenu, _ t: String, _ sel: Selector, key: String = "", symbol: String? = nil, obj: Any? = nil) -> NSMenuItem {
        let i = NSMenuItem(title: t, action: sel, keyEquivalent: key)
        i.target = self; i.representedObject = obj
        if let symbol { i.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
        m.addItem(i); return i
    }
    func submenu(_ m: NSMenu, _ t: String, symbol: String? = nil) -> NSMenu {
        let i = NSMenuItem(title: t, action: nil, keyEquivalent: "")
        if let symbol { i.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
        let sub = NSMenu(); i.submenu = sub; m.addItem(i); return sub
    }
    func price(_ p: Double?) -> String {
        guard let p, p > 0 else { return "" }
        return p == p.rounded() ? " — $\(Int(p))" : String(format: " — $%.2f", p)
    }

    func menuNeedsUpdate(_ m: NSMenu) {
        m.removeAllItems()
        let st = Store.shared
        header(m, "DuoWatch")
        let (look, detail) = statusText()
        let sym: [Look: String] = [.inStock: "bag.fill", .watching: "dot.radiowaves.left.and.right", .sleeping: "moon.zzz",
                                   .trouble: "exclamationmark.triangle", .stopped: "pause.circle"]
        info(m, detail, symbol: sym[look])
        if !st.zip.isEmpty { info(m, "Stores within \(Int(st.maxMiles)) mi of \(st.zip)", symbol: "mappin.and.ellipse") }
        if watcher.running {
            action(m, "Check Now", #selector(checkNow), symbol: "arrow.clockwise")
            action(m, "Stop Watching", #selector(stop), key: "s", symbol: "stop.fill")
        } else {
            action(m, "Start Watching", #selector(start), key: "s", symbol: "play.fill")
        }

        m.addItem(.separator())
        let watched = st.items.filter { $0.value["on"] as? Bool ?? false }
            .map { ($0.key, $0.value["name"] as? String ?? $0.key) }.sorted { $0.1 < $1.1 }
        let w = submenu(m, "Watching (\(watched.count))", symbol: "eye")
        if watched.isEmpty { info(w, "Nothing yet — Browse or paste part numbers") }
        for (p, name) in watched {
            let i = action(w, "\(name)  (\(p))", #selector(togglePart(_:)), obj: Catalog.Part(part: p, name: name, price: nil))
            i.state = .on; i.toolTip = "Click to stop watching"
        }
        if !watched.isEmpty {
            w.addItem(.separator())
            action(w, "Copy Part Numbers", #selector(copyWatched), symbol: "doc.on.doc")
            action(w, "Stop Watching All", #selector(unwatchAll), symbol: "xmark.circle")
        }

        let (updated, cats) = Catalog.load()
        let b = submenu(m, "Browse Apple Products", symbol: "square.grid.2x2")
        if cats.isEmpty { info(b, Catalog.refreshing ? "Building catalog…" : "No catalog yet — click Refresh") }
        for (cat, fams) in cats {
            let n = fams.flatMap { $0.2 }.filter { st.isWatched($0.part) }.count
            let c = submenu(b, n > 0 ? "\(cat)  ·  \(n) watched" : cat)
            for (fam, url, parts) in fams {
                let k = parts.filter { st.isWatched($0.part) }.count
                let f = submenu(c, k > 0 ? "\(fam)  ·  \(k)" : fam)
                for p in parts {
                    let i = action(f, "\(p.name)\(price(p.price))", #selector(togglePart(_:)), obj: p)
                    i.state = st.isWatched(p.part) ? .on : .off; i.toolTip = p.part
                }
                f.addItem(.separator())
                action(f, "Watch All \(parts.count)", #selector(watchFamily(_:)), symbol: "checklist", obj: parts)
                if k > 0 { action(f, "Stop Watching These", #selector(unwatchFamily(_:)), symbol: "xmark.circle", obj: parts) }
                action(f, "Open on apple.com", #selector(openURL(_:)), symbol: "safari", obj: url)
            }
            c.addItem(.separator())
            action(c, Catalog.refreshing ? "Refreshing…" : "Refresh \(cat)", #selector(refreshCategory(_:)),
                   symbol: "arrow.clockwise", obj: cat).isEnabled = !Catalog.refreshing
        }
        b.addItem(.separator())
        action(b, Catalog.refreshing ? "Refreshing catalog…" : "Refresh All Products (updated \(ago(updated)))",
               #selector(refreshAll), key: "r", symbol: "arrow.clockwise").isEnabled = !Catalog.refreshing

        action(m, "Paste Part Numbers", #selector(pasteParts), key: "v", symbol: "doc.on.clipboard")
        action(m, "Add Part Number…", #selector(addPart), symbol: "plus")

        m.addItem(.separator())
        let s = submenu(m, "Settings", symbol: "gearshape")
        action(s, "Setup (ZIP, phone alerts)…", #selector(openSetup), key: ",", symbol: "iphone")
        action(s, "Keep Screen On", #selector(toggleScreen), symbol: "display").state = keepScreenOn ? .on : .off
        action(s, "Send Test Alert to Phone", #selector(testAlert), symbol: "bell")
        action(s, "Open Log", #selector(openLog), symbol: "doc.text")
        action(m, "Quit DuoWatch", #selector(quit), key: "q", symbol: "power")
    }

    // MARK: Actions

    @objc func openSetup() {
        if setup == nil {
            setup = SetupWindow()
            setup?.onDone = { [weak self] in
                guard let self else { return }
                if self.watcher.running { self.watcher.poke() } else { self.watcher.start() }
                self.notice("You're set", "Now pick what to watch: click the menu bar icon → Browse Apple Products.")
            }
        }
        setup?.show()
    }
    @objc func start() { if Store.shared.isSetUp { watcher.start() } else { openSetup() } }
    @objc func stop() { watcher.stop() }
    @objc func checkNow() { watcher.poke() }

    func setWatched(_ parts: [Catalog.Part], _ on: Bool) {
        Store.shared.setWatched(parts.map { ($0.part, $0.name) }, on)
        if on, !watcher.running, Store.shared.isSetUp { watcher.start() }
        watcher.poke()
    }
    @objc func togglePart(_ sender: NSMenuItem) {
        guard let p = sender.representedObject as? Catalog.Part else { return }
        setWatched([p], !Store.shared.isWatched(p.part))
    }
    @objc func watchFamily(_ sender: NSMenuItem) { setWatched(sender.representedObject as? [Catalog.Part] ?? [], true) }
    @objc func unwatchFamily(_ sender: NSMenuItem) { setWatched(sender.representedObject as? [Catalog.Part] ?? [], false) }
    @objc func unwatchAll() { Store.shared.unwatchAll(); watcher.poke() }
    @objc func copyWatched() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(Store.shared.watchedParts.joined(separator: "\n"), forType: .string)
    }

    func addParts(from text: String) -> [String] {
        var seen: [String] = []
        for m in Catalog.matches("[A-Z0-9]{4,6}[A-Z]{1,2}/A", text.uppercased()) where !seen.contains(m[0]) { seen.append(m[0]) }
        if !seen.isEmpty { setWatched(seen.map { Catalog.Part(part: $0, name: Catalog.name($0) ?? $0, price: nil) }, true) }
        return seen
    }
    func notice(_ title: String, _ text: String = "") {
        let a = NSAlert(); a.messageText = title; a.informativeText = text
        NSApp.activate(ignoringOtherApps: true); a.runModal()
    }
    @objc func pasteParts() {
        let added = addParts(from: NSPasteboard.general.string(forType: .string) ?? "")
        if added.isEmpty {
            notice("No part numbers on the clipboard", "Copy text with Apple part numbers like MK1F4LL/A (or an apple.com/shop/product link), then try again.")
        } else {
            notice("Watching \(added.count) item\(added.count == 1 ? "" : "s")",
                   added.map { "\(Catalog.name($0) ?? $0)  (\($0))" }.joined(separator: "\n"))
        }
    }
    @objc func addPart() {
        let a = NSAlert()
        a.messageText = "Add part numbers to watch"
        a.informativeText = "Paste or type one or more Apple part numbers (like MK1F4LL/A), separated by spaces, commas or new lines."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        field.placeholderString = "MK1F4LL/A, MDH14LL/A"
        a.accessoryView = field
        a.addButton(withTitle: "Watch"); a.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        a.window.initialFirstResponder = field
        guard a.runModal() == .alertFirstButtonReturn else { return }
        if addParts(from: field.stringValue).isEmpty { notice("That doesn't look like an Apple part number", "They look like MK1F4LL/A.") }
    }
    @objc func refreshAll() { Catalog.refresh([]) {} }
    @objc func refreshCategory(_ sender: NSMenuItem) { Catalog.refresh([sender.representedObject as? String ?? ""]) {} }
    @objc func openURL(_ sender: NSMenuItem) {
        if let s = sender.representedObject as? String, let u = URL(string: s) { NSWorkspace.shared.open(u) }
    }
    @objc func testAlert() {
        DispatchQueue.global().async {
            let ok = (try? notifyPhone("DuoWatch test", "If you see this, alerts work.", priority: "high")) != nil
            DispatchQueue.main.async { if !ok { self.notice("Couldn't reach ntfy", "Check your internet connection.") } }
        }
    }
    @objc func toggleScreen() { keepScreenOn.toggle() }
    @objc func openLog() { NSWorkspace.shared.open(file("log.txt")) }
    @objc func quit() { NSApp.terminate(nil) }
}

// MARK: - Main

try? FileManager.default.createDirectory(at: appDir, withIntermediateDirectories: true)
// First launch: start from the catalog bundled with the app
if !FileManager.default.fileExists(atPath: file("catalog.json").path),
   let bundled = Bundle.main.url(forResource: "catalog", withExtension: "json") {
    try? FileManager.default.copyItem(at: bundled, to: file("catalog.json"))
}

if CommandLine.arguments.contains("--fixtures") {
    let dir = CommandLine.arguments.last!
    let (a, t) = try! parseStock(try! Data(contentsOf: URL(fileURLWithPath: dir + "/pickup.json")),
                                 parts: ["MK1F4LL/A", "MDH14LL/A"], maxMiles: 50)
    print("stock:", a.sorted(), t.sorted { $0.key < $1.key })
    let (label, parts) = Catalog.parseFamily(try! String(contentsOfFile: dir + "/family.html", encoding: .utf8), "/shop/buy-iphone/iphone-duo")
    print("family:", label, parts.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value["name"] ?? "")/\($0.value["price"] ?? "-")" })
    print("parts regex:", Catalog.matches("[A-Z0-9]{4,6}[A-Z]{1,2}/A", "see mk1f4ll/a, https://www.apple.com/shop/product/MDH14LL/A and MHWK4AM/A".uppercased()).map { $0[0] })
    exit(0)
}

if CommandLine.arguments.contains("--selftest") {
    // one stock check + one catalog page, no UI and nothing saved to the watch list
    do {
        let (a, t) = try checkStock(parts: ["MK1F4LL/A", "MDH14LL/A"], zip: ProcessInfo.processInfo.environment["DW_ZIP"] ?? "95014", maxMiles: 100)
        print("stock OK:", t, "available:", a.sorted())
    } catch { print("stock FAILED:", error) }
    let args = CommandLine.arguments
    let (label, parts) = args.count > 3 ? Catalog.parseFamily((try? String(contentsOfFile: args[2], encoding: .utf8)) ?? "", args[3])
                                        : Catalog.familyPage("/shop/buy-mac/macbook-air")
    print("catalog OK:", label, parts.count, "parts, e.g.", parts.first.map { "\($0.key) \($0.value["name"] ?? "")" } ?? "none")
    print("catalog file:", Catalog.load().cats.map { "\($0.0)=\($0.1.count)" }.joined(separator: " "))
    exit(0)
}

let app = NSApplication.shared
let delegate = App()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
