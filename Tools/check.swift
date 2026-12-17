import Foundation

// Test tool: reads PNG files given as arguments, or with no arguments fetches all five sites live.
// Build and run with ./build.sh check [files...]

let templates = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[0])
    .deletingLastPathComponent().appendingPathComponent("uvi_glyph_templates.json"))
let reader = try GlyphReader(json: templates)
let fetcher = Fetcher(reader: reader)
let today = Calendar.nz.dateComponents([.year, .month, .day], from: Date())

func show(_ name: String, _ result: ReadResult, _ extra: String = "") {
    switch result {
    case .reading(let r):
        let f = DateFormatter(); f.timeZone = Calendar.nz.timeZone; f.dateFormat = "d MMM HH:mm"
        print("\(name): UVI \(r.value) (\(r.category.rawValue)) at \(f.string(from: r.measuredAt)) \(extra)")
    case .noReading: print("\(name): no reading \(extra)")
    case .unreadable(let why, let glyphs): print("\(name): UNREADABLE \(why), \(glyphs.count) unknown glyph(s) \(extra)")
    }
}

let files = CommandLine.arguments.dropFirst()
if files.isEmpty {
    for site in Fetcher.sites {
        switch await fetcher.fetch(site: site, ifModifiedSince: nil) {
        case .read(let result, let lm, let bytes): show(site, result, "[\(bytes) bytes, \(lm ?? "-")]")
        case .unchanged: print("\(site): unchanged")
        case .failed(let why): print("\(site): FAILED \(why)")
        }
    }
} else {
    for path in files {
        let data = try Data(contentsOf: URL(fileURLWithPath: path))
        // Also as the app sees it: just the range bytes.
        let range = data.subdata(in: Fetcher.idatOffset..<min(Fetcher.rangeEnd + 1, data.count))
        show((path as NSString).lastPathComponent, try fetcher.decode(data, site: path, day: today), "(whole file)")
        if ProcessInfo.processInfo.environment["DEBUG"] != nil {
            let (w, z) = try PNGRows.idat(data)
            let img = try PNGRows.rows(zlib: z, width: w!, count: Fetcher.rows)
            print("  " + reader.debug(rows: img.rows, width: img.width))
        }
        show((path as NSString).lastPathComponent, try fetcher.decode(range, site: path, day: today), "(range only)")
    }
}
