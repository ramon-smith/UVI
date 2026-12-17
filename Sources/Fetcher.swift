import Foundation

/// Fetches a site's chart as cheaply as possible: nothing if unchanged (304), else just the start
/// of the image data (HTTP Range), else (if the file's layout changed) the whole image.
final class Fetcher {
    static let sites = ["leigh", "paraparaumu", "christchurch", "lauder", "invercargill"]
    static func url(_ site: String) -> URL {
        // webstatic directly: niwa.co.nz/static/... answers with a redirect to it.
        URL(string: "https://webstatic.niwa.co.nz/static/uv-data/uvi_today/uvi_today_\(site).png")!
    }
    static func pageURL(_ site: String) -> URL {
        URL(string: "https://niwa.co.nz/static/uv-data/uvi_today/uvi_today_\(site).png")!
    }

    /// Where the first IDAT chunk starts in NIWA's files (see CLAUDE.md), and how much to ask for.
    static let idatOffset = 2488, rangeEnd = 8191
    static let width = 490
    static let rows = GlyphReader.firstRow + GlyphReader.rowCount

    enum Outcome {
        case unchanged
        case read(ReadResult, lastModified: String?, bytes: Int)
        case failed(String)
    }

    private let reader: GlyphReader
    private let session: URLSession

    init(reader: GlyphReader) {
        self.reader = reader
        let config = URLSessionConfiguration.ephemeral  // no cache on disk: we do our own If-Modified-Since
        config.timeoutIntervalForRequest = 20
        session = URLSession(configuration: config)
    }

    func fetch(site: String, ifModifiedSince: String?) async -> Outcome {
        var request = URLRequest(url: Self.url(site))
        request.setValue("bytes=\(Self.idatOffset)-\(Self.rangeEnd)", forHTTPHeaderField: "Range")
        if let ifModifiedSince { request.setValue(ifModifiedSince, forHTTPHeaderField: "If-Modified-Since") }
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { return .failed("no response") }
            if http.statusCode == 304 { return .unchanged }
            let lastModified = http.value(forHTTPHeaderField: "Last-Modified")
            let day = Self.day(lastModified)

            // 206 with an IDAT chunk where expected: read it. Anything else: download the whole file.
            if http.statusCode == 206, data.count > 8, String(decoding: data[data.startIndex + 4 ..< data.startIndex + 8], as: UTF8.self) == "IDAT",
               let result = try? decode(data, site: site, day: day) {
                return .read(result, lastModified: lastModified, bytes: data.count)
            }
            var full = URLRequest(url: Self.url(site))
            full.cachePolicy = .reloadIgnoringLocalCacheData
            let (whole, fullResponse) = try await session.data(for: full)
            guard (fullResponse as? HTTPURLResponse)?.statusCode == 200 else { return .failed("HTTP \((fullResponse as? HTTPURLResponse)?.statusCode ?? 0)") }
            let result = try decode(whole, site: site, day: day)
            return .read(result, lastModified: lastModified, bytes: data.count + whole.count)
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    func decode(_ data: Data, site: String, day: DateComponents) throws -> ReadResult {
        let (width, zlib) = try PNGRows.idat(data)
        let image = try PNGRows.rows(zlib: zlib, width: width ?? Self.width, count: Self.rows)
        return reader.read(rows: image.rows, width: image.width, site: site, day: day)
    }

    /// The NZ calendar day of a Last-Modified header (today if there's none).
    static func day(_ lastModified: String?) -> DateComponents {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        let date = lastModified.flatMap(f.date(from:)) ?? Date()
        return Calendar.nz.dateComponents([.year, .month, .day], from: date)
    }
}
