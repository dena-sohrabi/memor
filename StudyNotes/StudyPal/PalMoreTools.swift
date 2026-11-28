import EventKit
import SwiftData
import UIKit
import UserNotifications

/// What the study pal can do beyond your pages and library: open links
/// (a video, an article) for you, copy text, put study sessions in your
/// calendar, save PDFs from the web into your library, and see and cancel
/// the reminders she set.
@MainActor
enum PalMoreTools {
    static func definitions() -> [[String: Any]] {
        let text: (String) -> [String: Any] = { ["type": "string", "description": $0] }
        return [
            PalTools.function("open_link",
                              "Open a web link for them: a video (YouTube links open in the YouTube app), an article, a course, a site. It opens over Memor; they come back when they're done. Use it when they ask to watch or see something, after you've found a good link.",
                              ["url": text("The full https link.")]),
            PalTools.function("copy_to_clipboard",
                              "Copy text so they can paste it anywhere: a list of links, a study plan, an answer.",
                              ["text": text("What to copy.")]),
            PalTools.function("add_to_calendar",
                              "Put events in their calendar: study sessions from a plan, an exam, a deadline, a review. Give as many as the plan needs in one call. Memor asks them once to let it add events; you can add but not read, change or delete their calendar.",
                              ["events": [
                                "type": "array",
                                "items": [
                                    "type": "object",
                                    "properties": [
                                        "title": text("What it is, short, like “Biology: revise cell transport”."),
                                        "start": text("When it starts, in their local time: 2026-12-01T18:30. For a whole-day event, just the date: 2026-12-01."),
                                        "minutes": ["type": ["number", "null"], "description": "How long, in minutes. Null for a whole-day event."],
                                        "notes": ["type": ["string", "null"], "description": "What to do in it, links to use, or null."],
                                        "url": ["type": ["string", "null"], "description": "One link that goes with it (a video, a page), or null."],
                                        "alert_minutes_before": ["type": ["number", "null"], "description": "A heads-up this many minutes before, or null for none."],
                                    ] as [String: Any],
                                    "required": ["title", "start", "minutes", "notes", "url", "alert_minutes_before"],
                                    "additionalProperties": false,
                                ] as [String: Any],
                              ] as [String: Any]]),
            PalTools.function("save_pdf_from_web",
                              "Download a PDF from the web into their library: lecture notes, a past paper, a worksheet, a textbook chapter. Find a direct https link to the PDF file first. Then you can read it, open it and clip from it like their own.",
                              ["url": text("Direct https link to the PDF file."),
                               "title": ["type": ["string", "null"], "description": "What to call it in their library, or null to use the file's name."],
                               "open": ["type": "boolean", "description": "Open it afterwards."]]),
            PalTools.function("list_reminders",
                              "List the reminders you've set that haven't gone off yet (and repeating ones), with their ids and when they come.",
                              [:]),
            PalTools.function("cancel_reminder",
                              "Cancel reminders you set, by their ids from list_reminders.",
                              ["ids": ["type": "array", "items": ["type": "string"], "description": "Reminder ids."]]),
        ]
    }

    /// Runs one of these tools. Nil when `name` isn't one.
    static func run(name: String, input: [String: Any], context: PalTools.Context) async -> PalTools.Outcome? {
        switch name {
        case "open_link": return await openLink(input)
        case "copy_to_clipboard": return copy(input)
        case "add_to_calendar": return await PalCalendar.add(input["events"] as? [[String: Any]] ?? [])
        case "save_pdf_from_web": return await savePDF(input)
        case "list_reminders": return .text(await PalReminders.list())
        case "cancel_reminder": return PalReminders.cancel((input["ids"] as? [Any] ?? []).compactMap { $0 as? String })
        default: return nil
        }
    }

    static func status(for name: String) -> PalActivity? {
        switch name {
        case "open_link": PalActivity(text: "Opening it for you…", symbol: "play.rectangle")
        case "copy_to_clipboard": PalActivity(text: "Copying…", symbol: "doc.on.doc")
        case "add_to_calendar": PalActivity(text: "Adding to your calendar…", symbol: "calendar.badge.plus")
        case "save_pdf_from_web": PalActivity(text: "Saving the PDF…", symbol: "arrow.down.doc")
        case "list_reminders": PalActivity(text: "Checking your reminders…", symbol: "bell")
        case "cancel_reminder": PalActivity(text: "Cancelling a reminder…", symbol: "bell.slash")
        default: nil
        }
    }

    // MARK: Links and the clipboard

    private static func openLink(_ input: [String: Any]) async -> PalTools.Outcome {
        guard let url = webURL(input["url"]) else { return .text("`url` must be a full http or https link.", isError: true) }
        let opened = await UIApplication.shared.open(url)
        return opened ? .text("Opened \(url.absoluteString) for them.") : .text("That link couldn't be opened. Try another.", isError: true)
    }

    private static func copy(_ input: [String: Any]) -> PalTools.Outcome {
        guard let text = input["text"] as? String, !text.isEmpty else { return .text("`text` can't be empty.", isError: true) }
        UIPasteboard.general.string = text
        return .text("Copied it. They can paste it anywhere.")
    }

    // MARK: PDFs from the web

    private static func savePDF(_ input: [String: Any]) async -> PalTools.Outcome {
        guard let url = webURL(input["url"]), url.scheme?.lowercased() == "https" else {
            return .text("`url` must be a direct https link to a PDF.", isError: true)
        }
        let given = (input["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let fromLink = url.deletingPathExtension().lastPathComponent.removingPercentEncoding ?? ""
        let title = !given.isEmpty ? given : (fromLink.isEmpty || fromLink == "/" ? "PDF from the web" : fromLink)
        do {
            let data = try await PDFDownloader.fetch(url)
            let imported = try await Task.detached(priority: .userInitiated) { () throws -> ImportedPDF in
                let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                defer { try? FileManager.default.removeItem(at: folder) }
                let safeName = String(title.map { "/:\\".contains($0) ? "-" : $0 }.prefix(120))
                let file = folder.appendingPathComponent(safeName).appendingPathExtension("pdf")
                try data.write(to: file)
                return try PDFImporter.importFile(at: file)
            }.value
            guard let modelContext = PalLibrary.container?.mainContext else {
                FileStore.removeItem(at: FileStore.pdfURL(fileName: imported.fileName))
                return .text("The library isn't ready.", isError: true)
            }
            let item = PDFItem(id: imported.id, title: title, fileName: imported.fileName, pageCount: imported.pageCount)
            item.fileData = imported.data
            modelContext.insert(item)
            try? modelContext.save()
            if input["open"] as? Bool == true {
                AppNavigator.shared.open(.pdf(item.id), showingMainWindow: true)
            }
            let outcome = PalTools.Outcome.text("Saved “\(title)” (\(imported.pageCount) pages) to their library with item_id \(item.id.uuidString).", changedPage: true)
            PalRecentActions.shared.record("save_pdf_from_web → saved “\(title)”, item_id \(item.id.uuidString)")
            return outcome
        } catch is PDFImportError {
            return .text("That file isn't a PDF Memor can read. Try another link.", isError: true)
        } catch {
            return .text("\(error.localizedDescription) Try another link.", isError: true)
        }
    }

    private static func webURL(_ value: Any?) -> URL? {
        guard let text = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              let url = URL(string: text), let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http", url.host != nil else { return nil }
        return url
    }
}

// MARK: - Downloading PDFs

/// Downloads a PDF she found: HTTPS only, no cookies or cache, and only if
/// it really is a PDF.
enum PDFDownloader {
    private static let maxBytes = 500_000_000

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForRequest = 120
        return URLSession(configuration: configuration)
    }()

    static func fetch(_ url: URL) async throws -> Data {
        var request = URLRequest(url: url)
        request.setValue("application/pdf, */*", forHTTPHeaderField: "Accept")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw OpenAIError.other("The link didn't work.")
        }
        guard data.count <= maxBytes else { throw OpenAIError.other("That PDF is too large.") }
        // A PDF starts with "%PDF" (sometimes after a few stray bytes).
        guard data.prefix(1_024).range(of: Data("%PDF".utf8)) != nil else {
            throw OpenAIError.other("That link is a web page, not a PDF file.")
        }
        return data
    }
}

// MARK: - Calendar

/// Adds events to your calendar. Memor asks for write-only access, so she
/// can add events but never sees what's in your calendar.
@MainActor
enum PalCalendar {
    private static let store = EKEventStore()

    static func add(_ events: [[String: Any]]) async -> PalTools.Outcome {
        guard !events.isEmpty else { return .text("Give at least one event.", isError: true) }
        guard await allowed() else {
            return .text("Memor isn't allowed to add to their calendar. They can turn it on in Settings › Apps › Memor › Calendars.", isError: true)
        }
        guard let calendar = store.defaultCalendarForNewEvents else {
            return .text("Their iPad has no calendar to add events to.", isError: true)
        }
        var added: [String] = []
        var problems: [String] = []
        for event in events {
            let title = (event["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !title.isEmpty, let start = event["start"] as? String, let when = parse(start) else {
                problems.append("“\(title.isEmpty ? "untitled" : title)”: give a title and a start like 2026-12-01T18:30.")
                continue
            }
            let item = EKEvent(eventStore: store)
            item.calendar = calendar
            item.title = title
            if let minutes = (event["minutes"] as? NSNumber)?.doubleValue, minutes > 0, !when.isDateOnly {
                item.startDate = when.date
                item.endDate = when.date.addingTimeInterval(minutes * 60)
            } else {
                item.isAllDay = true
                item.startDate = when.date
                item.endDate = when.date
            }
            if let notes = event["notes"] as? String, !notes.isEmpty { item.notes = notes }
            if let link = event["url"] as? String, let url = URL(string: link) { item.url = url }
            if let before = (event["alert_minutes_before"] as? NSNumber)?.doubleValue, before >= 0 {
                item.addAlarm(EKAlarm(relativeOffset: -before * 60))
            }
            do {
                try store.save(item, span: .thisEvent, commit: false)
                added.append("“\(title)” \(item.isAllDay ? when.date.formatted(date: .abbreviated, time: .omitted) : when.date.formatted(date: .abbreviated, time: .shortened))")
            } catch {
                problems.append("“\(title)”: \(error.localizedDescription)")
            }
        }
        do {
            try store.commit()
        } catch {
            return .text("Couldn't save to their calendar: \(error.localizedDescription)", isError: true)
        }
        var lines: [String] = []
        if !added.isEmpty { lines.append("Added \(added.count) event\(added.count == 1 ? "" : "s") to their “\(calendar.title)” calendar: " + added.joined(separator: "; ") + ".") }
        if !problems.isEmpty { lines.append("Not added: " + problems.joined(separator: " ")) }
        return .text(lines.joined(separator: "\n"), isError: added.isEmpty)
    }

    private static func allowed() async -> Bool {
        switch EKEventStore.authorizationStatus(for: .event) {
        case .fullAccess, .writeOnly: return true
        case .notDetermined:
            return await withCheckedContinuation { continuation in
                store.requestWriteOnlyAccessToEvents { @Sendable granted, _ in continuation.resume(returning: granted) }
            }
        default: return false
        }
    }

    /// "2026-12-01T18:30" (local time, seconds or a time zone optional), or
    /// just "2026-12-01".
    private static func parse(_ text: String) -> (date: Date, isDateOnly: Bool)? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let withZone = ISO8601DateFormatter()
        if let date = withZone.date(from: text) { return (date, false) }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        for format in ["yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd HH:mm"] {
            formatter.dateFormat = format
            if let date = formatter.date(from: text) { return (date, false) }
        }
        formatter.dateFormat = "yyyy-MM-dd"
        if let date = formatter.date(from: text) { return (date, true) }
        return nil
    }
}
