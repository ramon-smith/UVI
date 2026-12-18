# UV Index app — Auckland (Leigh) live UVI reader

## Goal
App that shows the most recent *measured* UV Index for Auckland (within the last hour), polling every ~10 min, using as little data as possible.

## Data source (decided)
- Image: `https://niwa.co.nz/static/uv-data/uvi_today/uvi_today_leigh.png` (serves from webstatic.niwa.co.nz)
- Other sites, same format: `uvi_today_{paraparaumu,christchurch,lauder,invercargill}.png`
- "Auckland" measurement is actually Leigh Marine Observatory (~80 km north of the city).
- NIWA UV API (`api.niwa.co.nz/uv/data`) was ruled out: forecast only (clear/cloudy sky model), no measured values, needs API key.
- Site says data is for personal use only; no repackaging/on-selling.
- NIWA merged into Earth Sciences New Zealand (1 Jul 2025); URLs may change.

## Image facts (verified 16 Dec 2026)
- PNG 490x408, 8-bit RGBA (colour type 6), **non-interlaced** (rows stored top to bottom).
- File ~36.6 KB. Chunk order: IHDR, iCCP (2341), cHRM, bKGD, pHYs, tIME, IDAT (32768), IDAT, tEXt x4, IEND.
- **IDAT chunk starts at byte 2488**; zlib data starts at 2496. Offset only holds while pre-IDAT chunks keep their size.
- Server supports HTTP Range (returns 206) and sends `Last-Modified`.
- All 5 site images are regenerated together in one batch; same Last-Modified. Last update today was 18:05 NZDT for a 17:30 reading (~35 min lag). No updates after evening — readings freeze overnight.
- Top line text, e.g. `At 17:30(NZDT) UVI = 1.1`, lives in **rows 24–36**. Title is above (rows ~5–21), chart starts ~row 37.
- Text colour = UV category colour, which matches the **WHO standard colours**: Low #289500 (seen as 39,148,0), Moderate #F7E400 (seen exactly), High #F85900, Very high #D8001D, Extreme #6B49C8 (last three assumed, not yet seen). Background is pure white; edges are linear blends with white.
- Red and purple text have a non-zero blue channel, so coverage = (255 − p[ch]) / (255 − text[ch]) on the channel where the text colour is darkest (blue for green to red, green for purple). For green/yellow this equals the old (255 − B)/255.
- A site can have **no reading line at all** (Paraparaumu on 16 Dec) — handle as "no reading".

## Fetch plan
1. `GET` with `Range: bytes=2488-8191` and `If-Modified-Since: <last Last-Modified>`.
   - 304 → nothing new.
   - 206 → check bytes 4–7 of response == "IDAT"; if not, fall back to full download and locate IDAT by walking chunks.
2. Inflate the IDAT payload with a streaming inflater (truncated stream is fine; ignore missing CRC). ~8 KB from file start decoded 68 rows in testing; need ≥37 rows.
3. Undo PNG row filters (each row = 1 filter byte + 490*4 bytes; filters None/Sub/Up/Average/Paeth).
4. Take rows 24–36, compute coverage = (255 − B)/255 per pixel.
5. Segment glyphs: columns where max coverage > 0.35 are ink; runs of ink columns = glyphs.
6. Match glyphs with templates (below). Parse time (between "At" and "(") and value (after "=").
7. Also validate value against text colour → UV category.
8. Optional: stop polling after ~20:00 NZDT, resume early morning.

## Glyph matching (tested)
- Templates in `uvi_glyph_templates.json`: label → list of 13-row greyscale bitmaps (coverage 0–1), each cropped with 1 px padding.
- Compare: left-align both in a 12 px wide window, try shifts −1/0/+1 on the candidate, sum of absolute differences. Best label wins.
- Leave-one-out test on 4 sites: all known glyphs correct, scores 0–9.1. Nearest wrong match 15.5. **Reject if best > 12.**
- Same digit is NOT pixel-identical across images (sub-pixel positioning; "1" was 2, 3 or 4 px wide) — don't use exact equality.
- "." vs ":" are close by shape (3.0 vs 0.8 margin); disambiguate by position/height (colon has a top dot).
- Glyph sequence for a full line (19 segments): `At`(merged) `1 7 : 3 0 ( N Z D T ) U V I = d . d`. Constant text can be skipped.
- **Templates present: 0 1 2 3 4 5 7 8 9 : .**  **Missing: 6.** When a glyph scores >12, save the crop + image for labelling.
- **3 vs 8 is the weak spot.** Before the 8 template existed, an "8" matched "3" at 9.6 (under the 12 threshold → silent wrong read). With both templates, closest 3↔8 distance is 9.4, which overlaps the worst correct-match score seen (9.1, Leigh shifted). Add a guard: require best ≤ second − 3, and/or check left-side ink in rows ~4–6 of the glyph (8 has a left stroke there, 3 doesn't).
- 4 and 5 scored 33 and 19 before their templates existed → correctly rejected.

## Android app (built 17 Dec 2026)
- Project: `/Users/admin/AndroidStudioProjects/UVIndex` (package `co.ck.mon.uvindex`, minSdk 26, AGP 9 built-in Kotlin, WorkManager 2.12.0, RemoteViews widget; no Activity).
- `UviDecoder.kt`: PNG top-rows decoder and line reader (pure Kotlin, unit-tested). `UviFetcher.kt`: Range + If-Modified-Since, falls back to the whole file. `UvWorker.kt`: 15-min periodic work, skipped 21:00–06:00 NZ unless tapped. `UvWidget.kt`: category colour background, value, time, label.
- 1x1 (width < 130 dp and height < 150 dp) uses `uv_widget_icon.xml`: an app-icon-sized tile with the UVI, and the time below it in white with a shadow, like an app label (user request, 18 Dec). Larger sizes use `uv_widget.xml`, which fills the widget with colour.
- S23 FE One UI home grid (from `adb shell dumpsys appwidget`): 1x1 reports 64.7 x 93 dp, 2x2 150 x 206, 5x1 406 x 93 (column pitch 85.3 dp), `hsResizeRatio=0.833`, density 2.8125. The first tile (72% of the width, ~46 dp) looked about 2/3 the size of the app icons; now it fills the width (~65 dp) with 24 dp corners. Confirmed by screenshot 18 Dec: same size, top edge and label line as the neighbouring app icons.
- The tile has a subtle domed sheen (user request, 18 Dec): `icon_gloss.xml` is a separate overlay above the tinted `icon_bg`, because the colour filter would flatten any gradient in the tinted layer. It combines a top-light/bottom-shade gradient, a radial highlight from the top centre and a faint light 1 dp rim.
- The phone is reachable over wireless adb as `adb-R5CW92J94HD-4VtKqO._adb-tls-connect._tcp` (use `-s`; emulators are also listed). `adb exec-out screencap -p` gives a screenshot when the screen is on.
- Settings (user request, 18 Dec): `SettingsActivity` is the widget's configure activity (`widgetFeatures="reconfigurable"`). It opens when a widget is added and when it's tapped; tapping no longer just refreshes. Station is per widget (`UvSettings` "station.<widgetId>", default Leigh). The interval is global, 15–180 min in 5-min steps (Android's periodic minimum is 15), and applied with `ExistingPeriodicWorkPolicy.UPDATE`. Save forces an immediate check. Readings are stored per station (`UvStore(context, station)`, keys "<site>.*"); the worker checks every station that has a widget. 2x2 and larger show "Low · Leigh".
- GitHub: https://github.com/ramon-smith/nz-uv-widget (private, GPL-3.0, branch main; published 18 Dec). NIWA test images are git-ignored and stay local (personal-use terms); image tests skip without them. The template JSON now also lives in the repo at `tools/uvi_glyph_templates.json`, the generator's default input.
- `GlyphTemplates.kt` is generated: `python3 tools/gen_templates.py "<path>/uvi_glyph_templates.json"`.
- "6": real template since 18 Dec (Lauder 6.3); the rotated-9 stand-in is gone. A second "8" (Leigh red 8.1) added the same day; 18 Dec 14:30 images are test fixtures too (UVIndex dbc988b).
- 3/8 guard implemented: max coverage in rows 4–6, left third of the glyph's ink columns: 0 for every 3, 1 for the 8.
- ":"/"." decided by shape: colon has ink in rows 3–4 and 8–9 with a gap, dot only 8–9. This also stops "I" (scored 11.2 vs ":") being read as a colon. Letters like U/I score under 12 against digits, so the time and value are found by position (first `d?d:dd`, trailing `d?d.d`).
- Text colour is checked against the value (floor or rounded band) → mismatch = Unreadable (keeps the last reading, widget says "Can't read").
- Tests: `JAVA_HOME="/Applications/Android Studio.app/Contents/jbr/Contents/Home" ./gradlew :app:testDebugUnitTest`. Fixtures: 17 Dec 17:30 images of all sites, plus a real 2488–8191 range.
- Live check 17 Dec: first fetch 5,704 bytes → 17:30 1.8 Low; second → 304.

## Open questions
- ~~Does it update during the day at all?~~ **Resolved (user, 17 Dec):** yes, it updates through the day; it just stops at night because the reading is too low. The 18:05 / 17:30 timestamps seen on 16–17 Dec were the last update of each day. The exact daytime update interval is still unknown; log Last-Modified on the first day of running to tune the polling interval.
- Does DataHub (NIWA climate database) offer near-real-time measured UVI? Unverified.
- ~~Target platform~~ **Decided (17 Dec):**
  1. **Android home-screen widget** (primary). Square, or a resizable rectangle the user picks. The background is the UV category colour as on the NIWA site (green → yellow → orange → red → purple), with the latest reading time and UVI value printed on it.
  2. **Mac menu-bar icon** (nice-to-have). A simple dot or icon in the current UV category colour.
- User is on macOS.

## Mac menu bar app (built 18 Dec 2026)
- Native Swift/AppKit, no Xcode needed (Command Line Tools). `Sources/`: `PNGRows.swift` (partial PNG decode), `UVReader.swift` (glyph reading, categories), `Fetcher.swift` (304 / Range / full-file fallback), `App.swift` (menu bar).
- `./build.sh` builds `build/UVI.app`; `./build.sh install` copies it to /Applications and starts it; `./build.sh check [pngs]` runs the test tool (no args: all five sites live). `UVI --badges out.png` draws the menu bar badges to a picture.
- Menu bar: sun + value on a pill in the category colour; grey if over an hour old, "–" no reading, "?" unreadable. Menu: reading time, site picker, Refresh Now, Open NIWA Chart, Launch at Login, data used today.
- Checks every 10 min (timer tolerance 60 s) from 07:00 to 20:00 NZ time, and on wake. Unchanged = 304, 0 bytes; changed = ~5.7 KB range.
- Uses webstatic.niwa.co.nz directly (niwa.co.nz/static/... redirects there).
- Unreadable glyphs and the full chart are saved to `~/Library/Application Support/UVI/unknown/` for adding templates (e.g. the missing 6).
- Reader rules found in testing: an unknown glyph 1–6 px before the value is a digit (misread → "?"), `=` is ~12 px away; an image with no digits = no reading (the title's descenders reach row 24).
- Verified on 17 Dec images: Leigh 1.8, Christchurch 3.3, Lauder 4.0, Invercargill 3.5, Paraparaumu no reading; both whole file and range only.

## 18 Dec 2026 afternoon
- Updates seen: 17 Dec 18:05, 18 Dec 12:05, 18 Dec 15:05 (NZDT); each image shows a reading ~35 min older (Invercargill's can be 30 min older again). Checked every 5 min 13:12–14:12: no change. Not a cache (served straight from Azure blob storage, cf-cache-status DYNAMIC).
- The app now appends every image change to `~/Library/Application Support/UVI/updates.csv` (checked, site, image changed, reading time, value) to learn the update interval.
- Templates: "6" added (Lauder 6.3), and a second "8" (Leigh's red 8.1, which scored 3 better than 8). 3 vs 8 is now always decided by the upper-left stroke when both score within accept + margin.
- NIWA DataHub: no product for the five-site UVI series found; access is by account/order. Ask NIWA (https://data.niwa.co.nz/pages/contact).
