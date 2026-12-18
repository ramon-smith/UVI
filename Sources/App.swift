import AppKit
import ServiceManagement

/// The menu bar app: a sun and the latest UV Index in its category colour (grey when over an
/// hour old). Checks every 10 minutes from 07:00 to 20:00 NZ time; the menu has the details.
@main
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    static func main() {
        // For testing: `UVI --badges out.png` draws each kind of badge into a picture and quits.
        if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--badges" {
            renderBadges(to: CommandLine.arguments[2])
            return
        }
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)  // no Dock icon, no window
        app.run()
    }

    private var item: NSStatusItem!
    private var fetcher: Fetcher!
    private var timer: Timer?

    private var site = UserDefaults.standard.string(forKey: "site") ?? "leigh"
    /// The latest result and its Last-Modified, per site (so switching back costs only a 304).
    private var latest: [String: (result: ReadResult, lastModified: String?)] = [:]
    private var lastChecked: Date?
    private var lastError: String?
    private var bytesToday = 0
    private var bytesDay = Calendar.nz.component(.day, from: Date())
    private var busy = false

    static let checkEvery: TimeInterval = 10 * 60
    static let staleAfter: TimeInterval = 60 * 60
    static let activeHours = 7..<20

    func applicationDidFinishLaunching(_ notification: Notification) {
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu

        do {
            let url = Bundle.main.url(forResource: "uvi_glyph_templates", withExtension: "json")!
            fetcher = Fetcher(reader: try GlyphReader(json: Data(contentsOf: url)))
        } catch {
            lastError = "Templates missing: \(error.localizedDescription)"
        }
        render()
        refresh()

        // A generous tolerance lets macOS batch the wake-up with others, which saves energy.
        timer = Timer.scheduledTimer(withTimeInterval: Self.checkEvery, repeats: true) { [weak self] _ in
            self?.tick()
        }
        timer?.tolerance = 60
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.tick()
        }
    }

    /// The regular check: only in daylight hours (the readings freeze overnight).
    private func tick() {
        render()  // a reading can turn stale without anything new arriving
        if Self.activeHours.contains(Calendar.nz.component(.hour, from: Date())) { refresh() }
    }

    @objc private func refresh() {
        guard let fetcher, !busy else { return }
        busy = true
        let site = site
        let since = latest[site]?.lastModified
        Task { @MainActor in
            let outcome = await fetcher.fetch(site: site, ifModifiedSince: since)
            busy = false
            lastChecked = Date()
            switch outcome {
            case .unchanged:
                lastError = nil
                count(bytes: 0)
            case .read(let result, let lastModified, let bytes):
                lastError = nil
                count(bytes: bytes)
                latest[site] = (result, lastModified)
                logUpdate(site: site, result: result, lastModified: lastModified)
                if case .unreadable(_, let glyphs) = result { await saveForLabelling(site: site, glyphs: glyphs) }
            case .failed(let why):
                lastError = why
            }
            render()
        }
    }

    private func count(bytes: Int) {
        let today = Calendar.nz.component(.day, from: Date())
        if today != bytesDay { bytesDay = today; bytesToday = 0 }
        bytesToday += bytes
    }

    // MARK: - Menu bar

    private var result: ReadResult? { latest[site]?.result }

    private func render() {
        guard let button = item.button else { return }
        var text = "–", colour = NSColor.systemGray, dark = false, stale = false
        switch result {
        case .reading(let r):
            text = String(format: "%.1f", r.value)
            stale = Date().timeIntervalSince(r.measuredAt) > Self.staleAfter
            (colour, dark) = Self.colour(r.category)
        case .unreadable: text = "?"
        default: break
        }
        if stale { colour = .systemGray; dark = false }
        button.image = Self.badge(text, colour: colour, darkText: dark)
        button.toolTip = summary()
    }

    /// Category colours from NIWA's chart; [darkText] where white text wouldn't show.
    static func colour(_ c: UVCategory) -> (NSColor, Bool) {
        func rgb(_ r: Int, _ g: Int, _ b: Int) -> NSColor { NSColor(srgbRed: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255, alpha: 1) }
        switch c {
        case .low: return (rgb(39, 148, 0), false)
        case .moderate: return (rgb(247, 228, 0), true)
        case .high: return (rgb(248, 89, 0), true)
        case .veryHigh: return (rgb(216, 0, 29), false)
        case .extreme: return (rgb(107, 73, 200), false)
        }
    }

    /// A sun in the menu bar's text colour, then the value on a rounded pill of [colour].
    static func badge(_ text: String, colour: NSColor, darkText: Bool) -> NSImage {
        let font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: darkText ? NSColor.black : NSColor.white]
        let textSize = (text as NSString).size(withAttributes: attrs)
        let sunSize: CGFloat = 15, gap: CGFloat = 4, padding: CGFloat = 5, height: CGFloat = 16
        let pillWidth = max(textSize.width + padding * 2, height)
        let size = NSSize(width: sunSize + gap + pillWidth, height: 18)
        let sun = NSImage(systemSymbolName: "sun.max.fill", accessibilityDescription: "UV Index")?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .regular))

        // Drawn on demand, so the sun follows the menu bar's light or dark appearance.
        let image = NSImage(size: size, flipped: false) { _ in
            if let sun {
                let r = NSRect(x: 0, y: (size.height - sunSize) / 2, width: sunSize, height: sunSize)
                sun.draw(in: r)
                NSColor.labelColor.set()
                r.fill(using: .sourceAtop)  // tint the symbol
            }
            let pill = NSRect(x: sunSize + gap, y: (size.height - height) / 2, width: pillWidth, height: height)
            colour.setFill()
            NSBezierPath(roundedRect: pill, xRadius: height / 2, yRadius: height / 2).fill()
            (text as NSString).draw(at: NSPoint(x: pill.midX - textSize.width / 2, y: pill.midY - textSize.height / 2), withAttributes: attrs)
            return true
        }
        image.isTemplate = false
        image.accessibilityDescription = "UV Index \(text)"
        return image
    }

    private static func renderBadges(to path: String) {
        var badges: [NSImage] = [UVCategory.low, .moderate, .high, .veryHigh, .extreme].enumerated().map { i, c in
            let (colour, dark) = colour(c)
            return badge(["1.8", "4.0", "6.5", "10.2", "12.1"][i], colour: colour, darkText: dark)
        }
        badges += [badge("3.3", colour: .systemGray, darkText: false), badge("–", colour: .systemGray, darkText: false), badge("?", colour: .systemGray, darkText: false)]
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let scale: CGFloat = 4, width = badges.map(\.size.width).reduce(0, +) + CGFloat(badges.count) * 12, height: CGFloat = 26
            let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(width * scale), pixelsHigh: Int(height * scale), bitsPerSample: 8,
                                       samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            rep.size = NSSize(width: width, height: height)
            NSAppearance(named: appearance)!.performAsCurrentDrawingAppearance {
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
                (appearance == .aqua ? NSColor(white: 0.93, alpha: 1) : NSColor(white: 0.12, alpha: 1)).setFill()
                NSRect(x: 0, y: 0, width: width, height: height).fill()
                var x: CGFloat = 6
                for b in badges { b.draw(at: NSPoint(x: x, y: 4), from: .zero, operation: .sourceOver, fraction: 1); x += b.size.width + 12 }
                NSGraphicsContext.restoreGraphicsState()
            }
            let file = path.replacingOccurrences(of: ".png", with: appearance == .aqua ? "-light.png" : "-dark.png")
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: file))
        }
    }

    // MARK: - Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        func info(_ title: String) { let i = NSMenuItem(title: title, action: nil, keyEquivalent: ""); i.isEnabled = false; menu.addItem(i) }

        switch result {
        case .reading(let r):
            info("UV Index \(String(format: "%.1f", r.value)) · \(r.category.rawValue)")
            let age = Date().timeIntervalSince(r.measuredAt)
            info("Measured \(Self.when(r.measuredAt)) at \(Self.name(site))" + (age > Self.staleAfter ? " (over an hour ago)" : ""))
        case .noReading: info("\(Self.name(site)): no reading on today's chart")
        case .unreadable(let why, _): info("Couldn't read the chart (\(why))")
        case nil: info(busy ? "Checking…" : "No reading yet")
        }
        if let lastChecked { info("Last checked \(Self.time(lastChecked))" + (lastError.map { " – failed: \($0)" } ?? "")) }
        info("Data used today: \(ByteCountFormatter.string(fromByteCount: Int64(bytesToday), countStyle: .file))")
        if !Self.activeHours.contains(Calendar.nz.component(.hour, from: Date())) { info("Paused overnight (checks 07:00–20:00)") }
        menu.addItem(.separator())

        let sites = NSMenuItem(title: "Site", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        for s in Fetcher.sites {
            let i = NSMenuItem(title: Self.name(s), action: #selector(pickSite(_:)), keyEquivalent: "")
            i.target = self
            i.representedObject = s
            i.state = s == site ? .on : .off
            sub.addItem(i)
        }
        sites.submenu = sub
        menu.addItem(sites)
        add(menu, "Refresh Now", #selector(refresh), "r")
        add(menu, "Open NIWA Chart", #selector(openChart), "")
        menu.addItem(.separator())
        let login = add(menu, "Launch at Login", #selector(toggleLogin), "")
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        add(menu, "Quit UVI", #selector(NSApplication.terminate(_:)), "q").target = NSApp
    }

    @discardableResult
    private func add(_ menu: NSMenu, _ title: String, _ action: Selector, _ key: String) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
        i.target = self
        menu.addItem(i)
        return i
    }

    @objc private func pickSite(_ sender: NSMenuItem) {
        guard let s = sender.representedObject as? String else { return }
        site = s
        UserDefaults.standard.set(s, forKey: "site")
        render()
        refresh()
    }

    @objc private func openChart() { NSWorkspace.shared.open(Fetcher.pageURL(site)) }

    @objc private func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() } else { try SMAppService.mainApp.register() }
        } catch {
            let alert = NSAlert()
            alert.messageText = "Couldn't change Launch at Login"
            alert.informativeText = error.localizedDescription
            alert.runModal()
        }
    }

    // MARK: - Text

    static func name(_ site: String) -> String {
        site == "leigh" ? "Leigh (Auckland)" : site.prefix(1).uppercased() + site.dropFirst()
    }

    static func time(_ d: Date) -> String {
        let f = DateFormatter()
        f.timeZone = Calendar.nz.timeZone
        f.dateFormat = "HH:mm"
        return f.string(from: d)
    }

    /// "17:30 today", "17:30 yesterday" or "17:30 on 14 Dec".
    static func when(_ d: Date) -> String {
        let cal = Calendar.nz
        if cal.isDateInToday(d) { return "\(time(d)) today" }
        if cal.isDateInYesterday(d) { return "\(time(d)) yesterday" }
        let f = DateFormatter()
        f.timeZone = cal.timeZone
        f.dateFormat = "HH:mm 'on' d MMM"
        return f.string(from: d)
    }

    private func summary() -> String {
        if case .reading(let r) = result { return "UV Index \(r.value) (\(r.category.rawValue)), \(Self.when(r.measuredAt)), \(Self.name(site))" }
        return "UV Index – \(Self.name(site))"
    }

    // MARK: - Update log

    /// Appends a line to updates.csv each time NIWA's image has changed, to learn how often it updates.
    private func logUpdate(site: String, result: ReadResult, lastModified: String?) {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("UVI", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("updates.csv")
        let f = DateFormatter()
        f.timeZone = Calendar.nz.timeZone
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let http = DateFormatter()
        http.locale = Locale(identifier: "en_US_POSIX")
        http.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        let changed = lastModified.flatMap(http.date(from:)).map(f.string(from:)) ?? ""
        let reading: String
        switch result {
        case .reading(let r): reading = "\(f.string(from: r.measuredAt)),\(r.value)"
        case .noReading: reading = ",no reading"
        case .unreadable(let why, _): reading = ",unreadable: \(why.replacingOccurrences(of: ",", with: ";"))"
        }
        let line = "\(f.string(from: Date())),\(site),\(changed),\(reading)\n"
        if !FileManager.default.fileExists(atPath: file.path) {
            try? "checked (NZ),site,image changed (NZ),reading time (NZ),value\n".write(to: file, atomically: true, encoding: .utf8)
        }
        if let h = try? FileHandle(forWritingTo: file) {
            h.seekToEndOfFile()
            h.write(Data(line.utf8))
            try? h.close()
        }
    }

    // MARK: - Unknown glyphs

    /// Saves the glyphs that matched nothing, and the whole chart, for adding new templates.
    private func saveForLabelling(site: String, glyphs: [[[Double]]]) async {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("UVI/unknown", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        if let json = try? JSONSerialization.data(withJSONObject: glyphs) {
            try? json.write(to: dir.appendingPathComponent("\(site)-\(stamp).json"))
        }
        if let (png, _) = try? await URLSession.shared.data(from: Fetcher.url(site)) {
            count(bytes: png.count)
            try? png.write(to: dir.appendingPathComponent("\(site)-\(stamp).png"))
        }
    }
}
