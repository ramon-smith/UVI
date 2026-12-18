import Foundation

/// UV categories, by value and by the colour NIWA draws the reading in.
enum UVCategory: String {
    case low = "Low", moderate = "Moderate", high = "High", veryHigh = "Very High", extreme = "Extreme"

    init(value: Double) {
        switch value {
        case ..<3: self = .low
        case ..<6: self = .moderate
        case ..<8: self = .high
        case ..<11: self = .veryHigh
        default: self = .extreme
        }
    }

    /// From the text colour's hue (degrees). Low is green (39,148,0) and Moderate yellow (247,228,0),
    /// as seen; the rest follow the chart's bands: orange, red, purple.
    init?(hue: Double) {
        switch hue {
        case 75..<160: self = .low
        case 45..<75: self = .moderate
        case 15..<45: self = .high
        case 0..<15, 330..<360: self = .veryHigh
        case 220..<330: self = .extreme
        default: return nil
        }
    }
}

struct UVReading: Equatable {
    let site: String
    let value: Double
    /// When it was measured (the time on the image, on the day the image was published).
    let measuredAt: Date
    var category: UVCategory { UVCategory(value: value) }
}

enum ReadResult {
    case reading(UVReading)
    /// The image has no reading line (e.g. Paraparaumu some days).
    case noReading
    /// Couldn't read it; [glyphs] holds crops that matched no template well enough.
    case unreadable(String, glyphs: [[[Double]]] = [])
}

/// Reads the "At 17:30(NZDT) UVI = 1.8" line from the top of NIWA's chart image.
struct GlyphReader {
    typealias Bitmap = [[Double]]  // rows × columns of ink coverage, 0–1

    static let firstRow = 24, rowCount = 13
    static let inkThreshold = 0.35
    static let window = 12
    static let accept = 12.0
    static let margin = 3.0
    static let digitGap = 6

    let templates: [String: [Bitmap]]

    init(json: Data) throws {
        let all = try JSONSerialization.jsonObject(with: json) as? [String: Any] ?? [:]
        var t: [String: [Bitmap]] = [:]
        for (label, value) in all where !label.hasPrefix("_") {
            t[label] = (value as? [[[Double]]]) ?? (value as? [[[NSNumber]]])?.map { $0.map { $0.map(\.doubleValue) } } ?? []
        }
        templates = t
    }

    /// [rows] are the image's rows 0..<(firstRow + rowCount); [day] is the day the image is for.
    func read(rows: [[UInt8]], width: Int, site: String, day: DateComponents) -> ReadResult {
        // Ink = (255 − blue) / 255: the text's blue is 0 whatever its colour, the background's 255.
        let band = rows[Self.firstRow..<(Self.firstRow + Self.rowCount)]
        let ink: Bitmap = band.map { row in (0..<width).map { (255 - Double(row[$0 * 4 + 2])) / 255 } }

        // Glyphs: runs of columns with some strong ink.
        var runs: [ClosedRange<Int>] = []
        var start: Int?
        for c in 0..<width {
            let inked = ink.contains { $0[c] > Self.inkThreshold }
            if inked, start == nil { start = c }
            if !inked, let s = start { runs.append(s...(c - 1)); start = nil }
        }
        if let s = start { runs.append(s...(width - 1)) }
        if runs.isEmpty { return .noReading }

        let crops: [Bitmap] = runs.map { run in
            let lo = max(run.lowerBound - 1, 0), hi = min(run.upperBound + 1, width - 1)
            return ink.map { Array($0[lo...hi]) }
        }
        let labels = crops.map(classify)
        // No digits at all: no reading line, just the bottoms of the title's letters (g, p, y).
        if !labels.contains(where: { $0?.first?.isNumber == true }) { return .noReading }

        // The time: the first run of recognised glyphs with a ':' in it, e.g. 1 7 : 3 0.
        // The value: the recognised glyphs at the end, after '=' (which has no template), e.g. 1 . 8.
        let time = firstRun(labels) { $0.contains(":") }
        var valueGlyphs: [Int] = []
        for i in labels.indices.reversed() {
            guard let l = labels[i], l != ":" else { break }
            valueGlyphs.insert(i, at: 0)
        }
        let unknown = { (idx: [Int]) in idx.filter { labels[$0] == nil }.map { crops[$0] } }

        guard let time, time.count >= 4 else { return .unreadable("time not found", glyphs: unknown(Array(labels.indices))) }
        let timeText = time.map { labels[$0]! }.joined()
        let parts = timeText.split(separator: ":")
        guard parts.count == 2, let hour = Int(parts[0]), let minute = Int(parts[1]), hour < 24, minute < 60 else {
            return .unreadable("time \(timeText)")
        }

        // An unknown glyph right against the value (a digit without a template) means a
        // misread: digits are 1–4 px apart, while '=' is a space away (~12 px).
        if let first = valueGlyphs.first, first > 0, labels[first - 1] == nil,
           runs[first].lowerBound - runs[first - 1].upperBound <= Self.digitGap {
            return .unreadable("unknown glyph in value", glyphs: [crops[first - 1]])
        }
        let valueText = valueGlyphs.map { labels[$0]! }.joined()
        guard let value = Double(valueText), valueText.contains("."), value >= 0, value < 25 else {
            return .unreadable("value \(valueText)", glyphs: unknown(Array(labels.indices)))
        }

        // Cross-check: the text colour must agree with the value's category.
        if let hue = textHue(rows: band, width: width, columns: valueGlyphs.map { runs[$0] }),
           let byColour = UVCategory(hue: hue), byColour != UVCategory(value: value) {
            return .unreadable("value \(value) but colour says \(byColour.rawValue)")
        }

        var parts2 = day
        parts2.hour = hour
        parts2.minute = minute
        guard let date = Calendar.nz.date(from: parts2) else { return .unreadable("date") }
        return .reading(UVReading(site: site, value: value, measuredAt: date))
    }

    /// For the check tool: each glyph's columns, label and two best scores.
    func debug(rows: [[UInt8]], width: Int) -> String {
        let band = rows[Self.firstRow..<(Self.firstRow + Self.rowCount)]
        let ink: Bitmap = band.map { row in (0..<width).map { (255 - Double(row[$0 * 4 + 2])) / 255 } }
        var out: [String] = []
        var start: Int?
        for c in 0...width {
            let inked = c < width && ink.contains { $0[c] > Self.inkThreshold }
            if inked, start == nil { start = c }
            if !inked, let s = start {
                let g = ink.map { Array($0[max(s - 1, 0)...min(c, width - 1)]) }
                let scores = templates.map { ($0.key, $0.value.map { distance(g, $0) }.min() ?? 99) }.sorted { $0.1 < $1.1 }
                out.append("\(s)-\(c - 1):\(classify(g) ?? "?")[\(scores[0].0) \(Int(scores[0].1)), \(scores[1].0) \(Int(scores[1].1))]")
                start = nil
            }
        }
        return out.joined(separator: " ")
    }

    /// The template label for [glyph], or nil if none is close enough (or two are too close to call).
    func classify(_ glyph: Bitmap) -> String? {
        var best: [(label: String, d: Double)] = []
        for (label, list) in templates {
            let d = list.map { distance(glyph, $0) }.min() ?? .infinity
            best.append((label, d))
        }
        best.sort { $0.d < $1.d }
        guard let top = best.first, top.d <= Self.accept else { return nil }
        // 3 and 8 differ only by the 8's upper-left stroke, which template scores can underweight
        // (a red 8.1 scored 3 better than 8): whenever both are acceptable, the stroke decides.
        if best.count > 1, Set([top.label, best[1].label]) == ["3", "8"], best[1].d <= Self.accept + Self.margin {
            let left = (4...6).map { r in glyph[r].prefix(3).max() ?? 0 }.max() ?? 0
            return left > 0.5 ? "8" : "3"
        }
        guard best.count > 1, best[1].d - top.d < Self.margin else { return top.label }
        // Too close to call. The known close pairs have a tie-break; anything else stays unknown.
        switch Set([top.label, best[1].label]) {
        case [".", ":"]:
            // A colon has a dot up top; a full stop doesn't.
            let top = glyph[0..<6].flatMap { $0 }.max() ?? 0
            return top > 0.5 ? ":" : "."
        default:
            return nil
        }
    }

    /// Both left-aligned in a WINDOW-wide frame; the glyph tried 1 px left, as is, and 1 px right.
    private func distance(_ g: Bitmap, _ t: Bitmap) -> Double {
        (-1...1).map { shift in
            var sum = 0.0
            for r in 0..<Self.rowCount {
                for c in 0..<Self.window {
                    let gc = c - shift
                    let gv = (gc >= 0 && gc < g[r].count) ? g[r][gc] : 0
                    let tv = c < t[r].count ? t[r][c] : 0
                    sum += abs(gv - tv)
                }
            }
            return sum
        }.min()!
    }

    private func firstRun(_ labels: [String?], where ok: ([String]) -> Bool) -> [Int]? {
        var i = 0
        while i < labels.count {
            if labels[i] != nil {
                var j = i
                while j < labels.count, labels[j] != nil { j += 1 }
                let run = Array(i..<j)
                if ok(run.map { labels[$0]! }) { return run }
                i = j
            } else { i += 1 }
        }
        return nil
    }

    /// The hue of the solid ink pixels in [columns].
    private func textHue(rows: ArraySlice<[UInt8]>, width: Int, columns: [ClosedRange<Int>]) -> Double? {
        var r = 0.0, g = 0.0, b = 0.0, n = 0.0
        for row in rows {
            for run in columns {
                for c in run where row[c * 4 + 2] < 60 {  // solid ink: blue near 0
                    r += Double(row[c * 4]); g += Double(row[c * 4 + 1]); b += Double(row[c * 4 + 2]); n += 1
                }
            }
        }
        guard n > 0 else { return nil }
        return hue(r / n, g / n, b / n)
    }
}

func hue(_ r: Double, _ g: Double, _ b: Double) -> Double {
    let mx = max(r, g, b), mn = min(r, g, b), d = mx - mn
    guard d > 0 else { return 0 }
    var h: Double
    if mx == r { h = (g - b) / d } else if mx == g { h = (b - r) / d + 2 } else { h = (r - g) / d + 4 }
    h *= 60
    return h < 0 ? h + 360 : h
}

extension Calendar {
    static let nz: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Pacific/Auckland")!
        return c
    }()
}
