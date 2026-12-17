import AppKit
import EventKit
import ServiceManagement
import CoreLocation
import SwiftUI
import ImageIO

enum Page { case summary, month, weather, agenda, shelf, newEvent, newReminder }

enum ReminderDestination: String, CaseIterable, Identifiable {
    case life = "Life Reminder"
    case project = "Project Task"
    var id: Self { self }
}

struct ProjectTaskCommand: Encodable {
    let action = "create"
    let title: String
    let due: Date

    static let program = URL(fileURLWithPath: "/Applications/Daily Queue.app/Contents/MacOS/DailyQueue")
    static var available: Bool { FileManager.default.isExecutableFile(atPath: program.path) }

    func save() throws {
        let program = Self.program
        guard FileManager.default.isExecutableFile(atPath: program.path) else {
            throw CocoaError(.fileNoSuchFile)
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let payload = try encoder.encode(self)
        let process = Process()
        let input = Pipe()
        process.executableURL = program
        process.arguments = ["--project-task"]
        process.standardInput = input
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        defer { if process.isRunning { process.terminate() } }
        try input.fileHandleForWriting.write(contentsOf: payload)
        try input.fileHandleForWriting.close()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw CocoaError(.fileWriteUnknown) }
    }
}

struct Forecast: Decodable {
    struct Daily: Decodable {
        let time: [String]
        let temperature_2m_max: [Double]
        let temperature_2m_min: [Double]
        let precipitation_probability_max: [Int?]
    }
    struct Current: Decodable { let temperature_2m: Double }
    struct Hourly: Decodable {
        let time: [String]
        let precipitation_probability: [Int?]

        func chanceEndingNextHour(at date: Date, offset: Int) -> Int? {
            guard let zone = TimeZone(secondsFromGMT: offset) else { return nil }
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.calendar = Calendar(identifier: .gregorian)
            formatter.timeZone = zone
            formatter.dateFormat = "yyyy-MM-dd'T'HH:mm"
            let now = formatter.string(from: date)
            let horizon = formatter.string(from: date.addingTimeInterval(3600))
            return zip(time, precipitation_probability).first { $0.0 > now && $0.0 <= horizon }?.1
        }
    }
    let current: Current
    let daily: Daily
    let hourly: Hourly?
    let utc_offset_seconds: Int
}

struct AgendaItem: Identifiable {
    let id: String
    let title: String
    let date: Date
    let timed: Bool
    let fromCalendar: Bool
    var joinURL: URL? = nil

    static func calendarEvent(_ event: EKEvent) -> AgendaItem {
        let join = event.isAllDay || event.status == .canceled ? nil :
            MeetingLink.find(event.url, in: [event.location, event.notes])
        return AgendaItem(id: "event-" + event.eventIdentifier, title: event.title ?? "Untitled event",
                          date: event.startDate, timed: !event.isAllDay, fromCalendar: true, joinURL: join)
    }
}

enum MeetingLink {
    private static let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

    static func find(_ direct: URL?, in fields: [String?]) -> URL? {
        if let direct, isSupported(direct) { return direct }
        for text in fields.compactMap({ $0 }) {
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            for match in detector?.matches(in: text, range: range) ?? [] {
                if let url = match.url, isSupported(url) { return url }
            }
        }
        return nil
    }

    static func isSupported(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", let host = url.host?.lowercased(),
              url.user == nil, url.password == nil, url.port == nil || url.port == 443 else { return false }
        let path = url.path.lowercased()
        func domain(_ name: String) -> Bool { host == name || host.hasSuffix("." + name) }
        func hasRoute(_ routes: [String]) -> Bool { routes.contains { path.hasPrefix($0) && path.count > $0.count } }
        if host == "meet.google.com" {
            return path.range(of: #"^/[a-z]{3}-[a-z]{4}-[a-z]{3}/?$"#, options: .regularExpression) != nil
                || hasRoute(["/lookup/"])
        }
        if host == "teams.microsoft.com" || host == "teams.live.com" || host == "teams.cloud.microsoft" {
            return hasRoute(["/l/meetup-join/", "/meet/", "/l/meeting/"])
        }
        if domain("zoom.us") || domain("zoom.com") || domain("zoomgov.com") || domain("zoom.com.cn") {
            return hasRoute(["/j/", "/my/", "/wc/join/", "/w/"])
                || path.range(of: #"^/wc/[0-9]+/join/?$"#, options: .regularExpression) != nil
        }
        if host == "meeting.tencent.com" || domain("voovmeeting.com") {
            return hasRoute(["/dm/", "/s/", "/j/", "/join/"])
        }
        if ["vc.feishu.cn", "vc.larksuite.com", "vc.larkoffice.com"].contains(host) {
            return hasRoute(["/j/", "/join/"])
        }
        if ["applink.feishu.cn", "applink.larksuite.com", "applink.larkoffice.com"].contains(host) {
            return path == "/client/videochat/open" && url.query != nil
        }
        if host == "meeting.dingtalk.com" || host == "vc.dingtalk.com" {
            return path != "/" && !path.isEmpty
        }
        if host == "qr.dingtalk.com" || host == "h5.dingtalk.com" {
            return (path.contains("meeting") || path.contains("video")) && (path.contains("join") || url.query != nil)
        }
        return false
    }
}

enum MeetingCue: Equatable {
    case countdown(Int), title, join

    static func at(secondsLeft: TimeInterval) -> Self? {
        if secondsLeft > 0 && secondsLeft <= 180 { return .join }
        for minute in [30, 15, 10, 5, 4] {
            let elapsed = Double(minute * 60) - secondsLeft
            if elapsed >= 0 && elapsed < 1.8 { return .countdown(minute) }
            if (minute == 30 || minute == 15) && elapsed >= 1.8 && elapsed < 3.6 { return .title }
        }
        return nil
    }
}

struct Theme {
    let color: Color
    let left: String
    let right: String
    let greeting: String?

    static func current(_ date: Date, birthday: Date? = nil) -> Theme? {
        let day = Calendar.current.dateComponents([.month, .day], from: date)
        if let birthday {
            let birthdayDay = Calendar.current.dateComponents([.month, .day], from: birthday)
            if day.month == birthdayDay.month && day.day == birthdayDay.day {
                return Theme(color: .purple, left: "🎈✧", right: "🧁✦", greeting: "Happy Birthday!")
            }
        }
        switch (day.month, day.day) {
        case (12, 24), (12, 25): return Theme(color: .yellow, left: "🌲✦", right: "🔔🌿", greeting: nil)
        case (1, 1): return Theme(color: .yellow, left: "✷✧", right: "✦✷", greeting: nil)
        default:
            let lunar = Calendar(identifier: .chinese).dateComponents([.month, .day, .isLeapMonth], from: date)
            if lunar.month == 1 && lunar.day == 1 && lunar.isLeapMonth != true {
                return Theme(color: .red, left: "🧧✦", right: "🏮", greeting: nil)
            }
            return nil
        }
    }
}

@MainActor final class Drawer: NSObject, ObservableObject, @preconcurrency CLLocationManagerDelegate {
    @Published var city = UserDefaults.standard.string(forKey: "city") ?? ""
    @Published var savedCities = UserDefaults.standard.stringArray(forKey: "weatherCities") ?? []
    @Published var weatherMessage: String?
    static let localWeather = "@current-location"
    private var locationManager: CLLocationManager?
    private var locationRequestTime = Date.distantPast
    private var weatherGeneration = 0
    private var activeWeatherRequest: String?
    var weatherTitle: String { city == Self.localWeather ? "Current Location" : city }
    var changeWeather: ((String) -> Void)?

    override init() {
        super.init()
        if !city.isEmpty && city != Self.localWeather && !savedCities.contains(city) { savedCities.append(city) }
    }
    @Published var page: Page = .summary
    @Published var theme: Theme?
    @Published var greeting: String?
    @Published var animated = false
    @Published var forecast: Forecast.Daily?
    @Published var temperature: Double?
    @Published private var hourlyForecast: Forecast.Hourly?
    private var weatherUTCOffset = 0
    var nearTermRainChance: Int? {
        hourlyForecast?.chanceEndingNextHour(at: Date(), offset: weatherUTCOffset)
    }
    @Published var agenda: [AgendaItem] = []
    @Published var selected = Date()
    @Published var files: [URL] = []
    @Published var calendarConnected = false
    @Published var connectingCalendar = false
    @Published var calendarMessage: String?
    struct CalendarDot: Identifiable {
        let id: String
        let name: String
        let color: Color
    }

    @Published var markedDays: [Date: [CalendarDot]] = [:]
    @Published var eventCalendar: EKCalendar?
    @Published var eventTitle = ""
    @Published var eventStart = Date()
    @Published var eventEnd = Date()
    @Published var eventAllDay = false

    var eventRange: DateInterval? {
        if eventAllDay {
            let calendar = Calendar.current
            let start = calendar.startOfDay(for: eventStart)
            let lastDay = calendar.startOfDay(for: eventEnd)
            guard lastDay >= start, let end = calendar.date(byAdding: .day, value: 1, to: lastDay) else { return nil }
            return DateInterval(start: start, end: end)
        }
        guard eventEnd > eventStart else { return nil }
        return DateInterval(start: eventStart, end: eventEnd)
    }
    @Published var eventError: String?
    @Published var reminderTitle = ""
    @Published var reminderDue = Date()
    @Published var reminderDestination: ReminderDestination = .life
    @Published var reminderError: String?
    @Published var savingReminder = false
    @Published var remindersConnected = false
    @Published var connectingReminders = false
    var openCalendar: (() -> Void)?
    var editCity: (() -> Void)?
    @Published var notice: String?
    private let store = EKEventStore()
    private var lastWeatherCity: String?
    private var weatherUpdated = Date.distantPast
    private var generation = 0
    var changePage: ((Page) -> Void)?
    let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Glance/Shelf", isDirectory: true)
    static let screenshotFolder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Glance/Screenshots", isDirectory: true)
    @Published var shelfMessage: String?
    var resizeShelfPreview: ((Bool) -> Void)?

    nonisolated static func shelfName(for file: URL) -> String {
        let name = file.lastPathComponent
        guard isScreenshotImage(file),
              let prefix = name.range(of: #"^(?:screen[ -]?shot|截屏|截图)\s+(?=[^\s.])"#,
                                            options: [.regularExpression, .caseInsensitive])
        else { return name }
        return String(name[prefix.upperBound...])
    }

    nonisolated static func shelfThumbnail(_ file: URL) -> CGImage? {
        guard isScreenshotImage(file),
              let source = CGImageSourceCreateWithURL(file as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary)
        else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 700
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    private func isScreenshot(_ url: URL) -> Bool {
        url.deletingLastPathComponent().standardizedFileURL.path == Self.screenshotFolder.standardizedFileURL.path
    }

    nonisolated static func isScreenshotImage(_ url: URL) -> Bool {
        ["png", "jpg", "jpeg", "heic", "heif", "tiff", "gif", "pdf", "bmp"].contains(url.pathExtension.lowercased())
    }

    nonisolated static func saveDesktopCopy(of source: URL, to desktop: URL) throws -> URL {
        let manager = FileManager.default
        let filename = Self.shelfName(for: source) as NSString
        let stem = filename.deletingPathExtension
        let suffix = filename.pathExtension
        for index in 1...1000 {
            let name = index == 1 ? stem : "\(stem) \(index)"
            let target = desktop.appendingPathComponent(suffix.isEmpty ? name : name + "." + suffix)
            do {
                try manager.copyItem(at: source, to: target)
                return target
            } catch let error as CocoaError where error.code == .fileWriteFileExists { continue }
        }
        throw CocoaError(.fileWriteFileExists)
    }

    func saveToDesktop(_ file: URL) {
        guard let desktop = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first else { return }
        do {
            _ = try Self.saveDesktopCopy(of: file, to: desktop)
            shelfMessage = "Saved a copy to Desktop."
        } catch {
            shelfMessage = "Could not copy to Desktop. Check access in System Settings."
        }
    }

    private func keepKey(_ entry: URL) -> String { "keep-" + entry.lastPathComponent }

    func isKept(_ entry: URL) -> Bool {
        UserDefaults.standard.bool(forKey: keepKey(entry))
    }

    var upcoming: [AgendaItem] {
        let now = Date()
        return agenda.filter { $0.timed && $0.date >= now }
    }
    var agendaMeeting: AgendaItem? {
        let now = Date()
        return agenda.first { $0.date >= now && $0.joinURL != nil }
    }
    var joinMeeting: ((URL) -> Void)?

    func imminentMeetings(at now: Date) -> [AgendaItem] {
        guard EKEventStore.authorizationStatus(for: .event) == .fullAccess else { return [] }
        let end = now.addingTimeInterval(31 * 60)
        let predicate = store.predicateForEvents(withStart: now, end: end, calendars: nil)
        return store.events(matching: predicate).filter { $0.startDate > now && $0.startDate <= end }
            .map(AgendaItem.calendarEvent)
            .filter { $0.joinURL != nil }.sorted { $0.date < $1.date }
    }


    func prepare(explicit: Bool) {
        selected = Date()
        theme = Theme.current(selected, birthday: UserDefaults.standard.object(forKey: "birthday") as? Date)
        greeting = nil
        if explicit { greet() }
        animated = false
        generation += 1
        let current = generation
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(35))
            guard generation == current else { return }
            withAnimation(.easeOut(duration: 0.7)) { animated = true }
        }
        refreshAgenda()
        refreshShelf()
    }

    func greet() {
        guard let text = theme?.greeting else { return }
        let key = "greeted-" + Date().formatted(.iso8601.year().month().day().timeZone(separator: .omitted))
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        UserDefaults.standard.set(true, forKey: key)
        greeting = text
    }

    func refreshAgenda() {
        calendarConnected = EKEventStore.authorizationStatus(for: .event) == .fullAccess
        let calendar = Calendar.current
        let start = calendar.startOfDay(for: selected)
        let end = calendar.date(byAdding: .day, value: 1, to: start)!
        let events = calendarConnected ? store.events(matching: store.predicateForEvents(withStart: start, end: end, calendars: nil)) : []
        var combined = events.map(AgendaItem.calendarEvent)
        func key(_ title: String) -> String {
            title.split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased()
        }
        for item in queueItems(start: start, end: end) {
            if combined.contains(where: { key($0.title) == key(item.title) && abs($0.date.timeIntervalSince(item.date)) < 60 }) { continue }
            combined.append(item)
        }
        agenda = combined.sorted { $0.date < $1.date }
    }

    private func queueItems(start: Date, end: Date) -> [AgendaItem] {
        guard ProjectTaskCommand.available else { return [] }
        struct QueueTask: Decodable { let id: String; let title: String; let due: String; let done: Bool }
        let queueFolder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Codex/Daily Queue Tasks", isDirectory: true)
        let paths = (try? FileManager.default.contentsOfDirectory(at: queueFolder, includingPropertiesForKeys: nil)) ?? []
        let iso = ISO8601DateFormatter()
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions.insert(.withFractionalSeconds)
        return paths.filter { $0.pathExtension == "json" }.compactMap { path in
            guard let data = try? Data(contentsOf: path), let item = try? JSONDecoder().decode(QueueTask.self, from: data),
                  !item.done, let due = iso.date(from: item.due) ?? fractional.date(from: item.due), due >= start, due < end else { return nil }
            return AgendaItem(id: "queue-" + item.id, title: item.title, date: due, timed: true, fromCalendar: false)
        }
    }

    func refreshMonth() {
        let calendar = Calendar.current
        guard let month = calendar.dateInterval(of: .month, for: selected) else { markedDays = [:]; return }
        calendarConnected = EKEventStore.authorizationStatus(for: .event) == .fullAccess
        var days: [Date: [String: CalendarDot]] = [:]
        let queueDot = CalendarDot(id: "daily-queue", name: "Daily Queue", color: .gray)
        for item in queueItems(start: month.start, end: month.end) {
            days[calendar.startOfDay(for: item.date), default: [:]][queueDot.id] = queueDot
        }
        if calendarConnected {
            let predicate = store.predicateForEvents(withStart: month.start, end: month.end, calendars: nil)
            for event in store.events(matching: predicate) {
                guard let start = event.startDate, let end = event.endDate, let source = event.calendar else { continue }
                let dot = CalendarDot(id: source.calendarIdentifier, name: source.title,
                                      color: source.cgColor.map { Color(cgColor: $0) } ?? .blue)
                var day = calendar.startOfDay(for: max(start, month.start))
                let last = min(end, month.end)
                while day < month.end && (day < last || calendar.isDate(day, inSameDayAs: start)) {
                    days[day, default: [:]][dot.id] = dot
                    guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
                    day = next
                }
            }
        }
        markedDays = days.mapValues { sources in
            sources.values.sorted {
                if $0.id == "daily-queue" { return false }
                if $1.id == "daily-queue" { return true }
                return ($0.name, $0.id) < ($1.name, $1.id)
            }
        }
    }

    func beginEvent() {
        calendarConnected = EKEventStore.authorizationStatus(for: .event) == .fullAccess
        let preferred = calendarConnected ? store.defaultCalendarForNewEvents : nil
        eventCalendar = preferred?.allowsContentModifications == true ? preferred : nil
        eventTitle = ""
        eventError = nil
        let calendar = Calendar.current
        let now = Date()
        eventStart = calendar.isDate(selected, inSameDayAs: now)
            ? calendar.dateInterval(of: .hour, for: now)?.end ?? now
            : calendar.date(bySettingHour: 9, minute: 0, second: 0, of: selected) ?? selected
        eventEnd = eventStart.addingTimeInterval(1800)
        eventAllDay = false
    }

    func saveEvent() {
        let title = eventTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, let calendar = eventCalendar, let range = eventRange else { return }
        let event = EKEvent(eventStore: store)
        event.title = title
        event.isAllDay = eventAllDay
        event.startDate = range.start
        event.endDate = range.end
        event.calendar = calendar
        do {
            try store.save(event, span: .thisEvent)
            selected = eventStart
            refreshAgenda()
            changePage?(.month)
        } catch {
            eventError = "Could not save the event. Check Calendar access and try again."
        }
    }

    func beginReminder() {
        reminderTitle = ""
        reminderDestination = .life
        reminderError = nil
        let calendar = Calendar.current
        let now = Date()
        reminderDue = calendar.isDate(selected, inSameDayAs: now)
            ? calendar.dateInterval(of: .hour, for: now)?.end ?? now
            : calendar.date(bySettingHour: 9, minute: 0, second: 0, of: selected) ?? selected
        remindersConnected = EKEventStore.authorizationStatus(for: .reminder) == .fullAccess
    }

    func connectReminders() async {
        guard !connectingReminders else { return }
        connectingReminders = true
        defer { connectingReminders = false }
        do {
            remindersConnected = try await store.requestFullAccessToReminders()
            reminderError = remindersConnected ? nil : "Allow access in Privacy & Security → Reminders."
        } catch {
            reminderError = "Could not connect to Apple Reminders."
        }
    }

    private func lifeReminderList() -> EKCalendar? {
        let writable = store.calendars(for: .reminder).filter {
            let title = $0.title.lowercased()
            let source = $0.source?.title.lowercased() ?? ""
            return $0.allowsContentModifications && $0.source?.sourceType != .exchange
                && !source.contains("outlook") && !title.contains("outlook")
                && title != "project" && !title.contains("agentbar") && title != "work work calendar"
        }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        return writable.first { $0.title.caseInsensitiveCompare("Reminders") == .orderedSame || $0.title == "提醒事项" }
            ?? writable.first { $0.calendarIdentifier == store.defaultCalendarForNewReminders()?.calendarIdentifier }
            ?? writable.first
    }

    func saveReminder() async {
        let text = reminderTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !savingReminder else { return }
        savingReminder = true
        reminderError = nil
        defer { savingReminder = false }
        let due = reminderDue
        do {
            switch reminderDestination {
            case .life:
                guard EKEventStore.authorizationStatus(for: .reminder) == .fullAccess else {
                    remindersConnected = false
                    reminderError = "Connect Apple Reminders first."
                    return
                }
                guard let list = lifeReminderList() else {
                    reminderError = "No writable Life reminders list is available."
                    return
                }
                let reminder = EKReminder(eventStore: store)
                reminder.title = text
                reminder.calendar = list
                let calendar = Calendar.current
                var components = calendar.dateComponents([.year, .month, .day], from: due)
                components.calendar = calendar
                reminder.dueDateComponents = components
                try store.save(reminder, commit: true)
            case .project:
                let command = ProjectTaskCommand(title: text, due: due)
                try await Task.detached(priority: .utility) { try command.save() }.value
            }
            selected = due
            refreshAgenda()
            if page == .newReminder { changePage?(.agenda) }
        } catch {
            reminderError = reminderDestination == .project
                ? "Could not save the Project Task in Daily Queue."
                : "Could not save the Life Reminder."
        }
    }

    func connect() async {
        guard !connectingCalendar else { return }
        connectingCalendar = true
        calendarMessage = nil
        defer { connectingCalendar = false }
        do {
            if try await !store.requestFullAccessToEvents() {
                calendarMessage = "Allow Full Access in Privacy & Security → Calendars."
            }
        } catch {
            calendarMessage = "Calendar access could not be enabled."
        }
        refreshAgenda()
        refreshMonth()
    }

    func selectWeather(_ choice: String) {
        let name = savedCities.first { $0.caseInsensitiveCompare(choice) == .orderedSame } ?? choice
        if name != Self.localWeather && !savedCities.contains(name) {
            savedCities.append(name)
            UserDefaults.standard.set(savedCities, forKey: "weatherCities")
        }
        if city != name {
            city = name
            UserDefaults.standard.set(name, forKey: "city")
            forecast = nil
            temperature = nil
            hourlyForecast = nil
            weatherGeneration += 1
            activeWeatherRequest = nil
        }
        weatherMessage = nil
        if name == Self.localWeather {
            locationRequestTime = .distantPast
            let manager = managerForWeather()
            if manager.authorizationStatus == .notDetermined { manager.requestWhenInUseAuthorization() }
        }
        Task { await loadWeather() }
    }

    private func managerForWeather() -> CLLocationManager {
        if let locationManager { return locationManager }
        let manager = CLLocationManager()
        manager.desiredAccuracy = kCLLocationAccuracyKilometer
        manager.delegate = self
        locationManager = manager
        return manager
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        guard city == Self.localWeather else { return }
        locationRequestTime = .distantPast
        Task { await loadWeather() }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard city == Self.localWeather, let fix = locations.last, fix.horizontalAccuracy >= 0 else { return }
        let latitude = (fix.coordinate.latitude * 100).rounded() / 100
        let longitude = (fix.coordinate.longitude * 100).rounded() / 100
        Task { await fetchWeather(choice: Self.localWeather, coordinates: (latitude, longitude)) }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        guard city == Self.localWeather else { return }
        weatherMessage = "Location unavailable. Choose a saved city or try again."
    }

    func loadWeather() async {
        guard !city.isEmpty else { return }
        if city == Self.localWeather {
            let manager = managerForWeather()
            switch manager.authorizationStatus {
            case .authorizedAlways, .authorizedWhenInUse:
                guard Date().timeIntervalSince(locationRequestTime) >= (forecast == nil ? 20 : 900) else { return }
                locationRequestTime = Date()
                manager.requestLocation()
            case .denied, .restricted:
                forecast = nil
                temperature = nil
                hourlyForecast = nil
                weatherGeneration += 1
                activeWeatherRequest = nil
                weatherMessage = "Allow location access in Privacy & Security, or choose a city."
            default:
                weatherMessage = "Choose Current Location to allow access, or add a city."
            }
        } else {
            await fetchWeather(choice: city, coordinates: nil)
        }
    }

    private func fetchWeather(choice: String, coordinates: (Double, Double)?) async {
        guard choice == city else { return }
        let key = coordinates.map { "\($0.0),\($0.1)" } ?? choice
        guard activeWeatherRequest != key,
              lastWeatherCity != key || Date().timeIntervalSince(weatherUpdated) > 1800 || forecast == nil else { return }
        weatherGeneration += 1
        let generation = weatherGeneration
        activeWeatherRequest = key
        defer { if generation == weatherGeneration { activeWeatherRequest = nil } }
        struct Places: Decodable {
            struct Place: Decodable { let latitude: Double; let longitude: Double }
            let results: [Place]?
        }
        do {
            let location: (Double, Double)
            if let coordinates {
                location = coordinates
            } else {
                var request = URLComponents(string: "https://geocoding-api.open-meteo.com/v1/search")!
                request.queryItems = [.init(name: "name", value: choice), .init(name: "count", value: "1")]
                let (data, _) = try await URLSession.shared.data(from: request.url!)
                guard let place = try JSONDecoder().decode(Places.self, from: data).results?.first else { throw URLError(.resourceUnavailable) }
                location = (place.latitude, place.longitude)
            }
            var request = URLComponents(string: "https://api.open-meteo.com/v1/forecast")!
            request.queryItems = [.init(name: "latitude", value: String(location.0)), .init(name: "longitude", value: String(location.1)), .init(name: "timezone", value: "auto"), .init(name: "current", value: "temperature_2m"), .init(name: "hourly", value: "precipitation_probability"), .init(name: "daily", value: "temperature_2m_max,temperature_2m_min,precipitation_probability_max")]
            let (data, _) = try await URLSession.shared.data(from: request.url!)
            let result = try JSONDecoder().decode(Forecast.self, from: data)
            guard generation == weatherGeneration, choice == city else { return }
            forecast = result.daily
            temperature = result.current.temperature_2m
            weatherUTCOffset = result.utc_offset_seconds
            hourlyForecast = result.hourly
            weatherMessage = nil
            weatherUpdated = Date()
            lastWeatherCity = key
        } catch {
            guard generation == weatherGeneration, choice == city else { return }
            weatherMessage = "Weather unavailable for \(weatherTitle)."
        }
    }

    func refreshShelf() {
        let manager = FileManager.default
        let keys: Set<URLResourceKey> = [.creationDateKey, .contentModificationDateKey, .isRegularFileKey, .isSymbolicLinkKey]
        let shelf = (try? manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles])) ?? []
        let shots = (try? manager.contentsOfDirectory(at: Self.screenshotFolder, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles])) ?? []
        let screenshots = shots.filter { file in
            guard Self.isScreenshotImage(file), let values = try? file.resourceValues(forKeys: keys) else { return false }
            return values.isRegularFile == true && values.isSymbolicLink != true
        }
        let now = Date()
        files = (shelf + screenshots).compactMap { entry -> (URL, Date)? in
            let values = try? entry.resourceValues(forKeys: keys)
            let stamp = values?.creationDate ?? values?.contentModificationDate ?? now
            let expired = isScreenshot(entry) ? !Calendar.current.isDate(stamp, inSameDayAs: now) && stamp < now
                                               : now.timeIntervalSince(stamp) >= 86400
            if expired && !isKept(entry) {
                // Leave a screenshot saved just before midnight alone while macOS could still be writing it.
                if !isScreenshot(entry) || now.timeIntervalSince(values?.contentModificationDate ?? stamp) > 15 {
                    do { try manager.trashItem(at: entry, resultingItemURL: nil); return nil }
                    catch { }
                }
            }
            return (entry, stamp)
        }.sorted { $0.1 > $1.1 }.map(\.0)
    }

    func receive(_ urls: [URL]) {
        let manager = FileManager.default
        for source in urls where source.isFileURL {
            do {
                let container = folder.appendingPathComponent(UUID().uuidString, isDirectory: true)
                try manager.createDirectory(at: container, withIntermediateDirectories: true)
                do { try manager.copyItem(at: source, to: container.appendingPathComponent(source.lastPathComponent)) }
                catch { try? manager.removeItem(at: container); throw error }
            } catch { notice = error.localizedDescription }
        }
        refreshShelf()
    }

    func payload(_ entry: URL) -> URL? {
        if isScreenshot(entry) { return entry }
        return try? FileManager.default.contentsOfDirectory(at: entry, includingPropertiesForKeys: nil).first
    }

    func pin(_ entry: URL) {
        UserDefaults.standard.set(!isKept(entry), forKey: keepKey(entry))
        objectWillChange.send()
    }
}

struct DrawerView: View {
    @ObservedObject var model: Drawer
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var previewFile: URL?
    @State private var thumbnail: CGImage?
    private var calendar: Calendar {
        var result = Calendar.current
        result.firstWeekday = 2
        return result
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if model.page == .summary {
                HStack(spacing: 9) {
                    Button(Date().formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day().locale(Locale(identifier: "en_US")))) { go(.month) }
                        .foregroundStyle(model.theme?.color ?? .white)
                    Button { go(.weather) } label: {
                        HStack(spacing: 6) {
                            Text(model.temperature.map { "\(Int($0.rounded()))°" } ?? "Weather")
                            if let chance = model.nearTermRainChance {
                                Label("\(chance)%", systemImage: "cloud.rain")
                                    .font(.system(size: 11))
                                    .foregroundStyle(chance >= 40 ? Color.cyan : Color.secondary)
                                    .accessibilityLabel("\(chance) percent chance of precipitation in the hourly forecast")
                                    .help("Chance of precipitation through the next hourly forecast")
                            }
                        }
                        .monospacedDigit()
                        .fixedSize()
                    }
                    Divider().frame(height: 14)
                    let upcoming = model.upcoming
                    Button { go(.agenda) } label: {
                        HStack(spacing: 4) {
                            Text(model.greeting ?? upcoming.first.map { "\($0.date.formatted(date: .omitted, time: .shortened)) · \($0.title)" } ?? "Up Next")
                                .lineLimit(1)
                            if model.greeting == nil && upcoming.count > 1 {
                                Text("+\(upcoming.count - 1)")
                                    .font(.system(size: 10, weight: .medium))
                                    .foregroundStyle(.cyan)
                                    .fixedSize()
                            }
                        }
                    }
                    Spacer(minLength: 0)
                    Button { go(.shelf) } label: {
                        Image(systemName: model.files.isEmpty ? "tray" : "tray.fill")
                            .frame(width: 22, height: 24)
                            .contentShape(Rectangle())
                    }
                    .help("File Shelf")
                    .accessibilityLabel("Open File Shelf")
                    .foregroundStyle(model.files.isEmpty ? Color.secondary : Color.cyan)
                }
                .frame(height: 24)
                .overlay(alignment: .topLeading) {
                    if let theme = model.theme {
                        ornament(theme.left, offset: -8)
                            .offset(x: -7, y: -17)
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    if let theme = model.theme {
                        ornament(theme.right, offset: 7)
                            .offset(x: 7, y: 16)
                    }
                }
            } else {
                HStack {
                    Button { go(model.page == .newReminder ? .agenda : model.page == .newEvent ? .month : .summary) } label: { Image(systemName: "chevron.left") }
                        .accessibilityLabel("Back to drawer")
                    Text(title).fontWeight(.medium)
                    Spacer()
                    if model.page == .weather {
                        Menu {
                            Button("Current Location") { model.changeWeather?(Drawer.localWeather) }
                            ForEach(model.savedCities, id: \.self) { city in Button(city) { model.changeWeather?(city) } }
                            Divider()
                            Button("Add City…") { model.editCity?() }
                        } label: {
                            Label(model.weatherTitle.isEmpty ? "Location" : model.weatherTitle, systemImage: "location")
                                .lineLimit(1)
                        }
                        .fixedSize()
                    }
                    if model.page == .month || model.page == .agenda {
                        Menu {
                            Button("New Event") { go(.newEvent) }
                            Button("New Reminder") { go(.newReminder) }
                        } label: { Image(systemName: "plus") }
                        .menuIndicator(.hidden)
                        .fixedSize()
                        .help("Add to this day").accessibilityLabel("Add Event or Reminder")
                        Button { model.openCalendar?() } label: { Image(systemName: "arrow.up.right.square") }
                            .help("Open Calendar").accessibilityLabel("Open Calendar")
                    }
                    if model.page == .month {
                        Button { moveMonth(-1) } label: { Image(systemName: "chevron.left") }.accessibilityLabel("Previous month")
                        Button { moveMonth(1) } label: { Image(systemName: "chevron.right") }.accessibilityLabel("Next month")
                    }
                }
                detail
            }
        }
        .font(.system(size: 12))
        .buttonStyle(.plain)
        .foregroundStyle(.white)
        .padding(.horizontal, 13).padding(.vertical, 8)
        .background(Color(white: 0.075), in: RoundedRectangle(cornerRadius: 13))
        .overlay {
            if model.page == .summary, let theme = model.theme {
                RoundedRectangle(cornerRadius: 13).strokeBorder(theme.color.opacity(0.8), lineWidth: 1.5)
                    .allowsHitTesting(false)
            }
        }
        .padding(.horizontal, 11).padding(.vertical, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .preferredColorScheme(.dark)
    }

    private func ornament(_ text: String, offset: CGFloat) -> some View {
        Text(text).font(.system(size: 18))
            .opacity(model.animated || reduceMotion ? 1 : 0)
            .offset(y: model.animated || reduceMotion ? 0 : offset)
            .allowsHitTesting(false)
    }

    private var title: String {
        switch model.page {
        case .month: model.selected.formatted(.dateTime.month(.wide).year().locale(Locale(identifier: "en_US")))
        case .weather: "7-Day Forecast"
        case .agenda: "Up Next"
        case .shelf: "File Shelf"
        case .newEvent: "New Event"
        case .newReminder: "New Reminder"
        case .summary: ""
        }
    }

    @ViewBuilder private var detail: some View {
        switch model.page {
        case .month:
            let start = calendar.dateInterval(of: .month, for: model.selected)!.start
            let padding = (calendar.component(.weekday, from: start) + 5) % 7
            let count = calendar.range(of: .day, in: .month, for: start)!.count
            LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 7), spacing: 3) {
                ForEach(Array(["M", "T", "W", "T", "F", "S", "S"].enumerated()), id: \.offset) { _, day in Text(day).foregroundStyle(.secondary) }
                ForEach(0..<(padding + count), id: \.self) { index in
                    if index >= padding, let date = calendar.date(byAdding: .day, value: index - padding, to: start) {
                        let dots = model.markedDays[calendar.startOfDay(for: date)] ?? []
                        Button {
                            model.selected = date
                            model.refreshAgenda()
                            go(.agenda)
                        } label: {
                            VStack(spacing: 2) {
                                Text("\(index - padding + 1)")
                                HStack(spacing: 3) {
                                    ForEach(dots.prefix(3)) { dot in
                                        Circle().fill(dot.color).frame(width: 4, height: 4)
                                    }
                                    if dots.count > 3 { Image(systemName: "plus").font(.system(size: 5)) }
                                }
                                .frame(height: 5)
                                .accessibilityHidden(true)
                            }
                            .frame(maxWidth: .infinity, minHeight: 23)
                            .background(calendar.isDateInToday(date) ? Color.blue.opacity(0.5) : .clear, in: RoundedRectangle(cornerRadius: 4))
                        }
                        .accessibilityLabel(date.formatted(date: .complete, time: .omitted) + (dots.isEmpty ? "" : ", " + dots.map(\.name).joined(separator: ", ")))
                    } else { Color.clear.frame(height: 23) }
                }
            }
        case .weather:
            if let data = model.forecast {
                let days = min(data.time.count, data.temperature_2m_max.count, data.temperature_2m_min.count, data.precipitation_probability_max.count)
                HStack(alignment: .top, spacing: 2) {
                    VStack(spacing: 4) {
                        Text("—").hidden()
                        Text("—").hidden()
                        Text("—").hidden()
                        Image(systemName: "cloud.rain")
                            .foregroundStyle(.cyan)
                            .accessibilityLabel("Chance of rain")
                    }
                    .frame(width: 19)
                    ForEach(0..<days, id: \.self) { index in
                        let rain = data.precipitation_probability_max[index]
                        VStack(spacing: 4) {
                            Text(String(data.time[index].suffix(5)))
                            Text("\(Int(data.temperature_2m_max[index].rounded()))°")
                            Text("\(Int(data.temperature_2m_min[index].rounded()))°").foregroundStyle(.secondary)
                            Text(rain.map { "\($0)%" } ?? "—")
                                .foregroundStyle((rain ?? 0) >= 40 ? Color.cyan : Color.secondary)
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
                .monospacedDigit()
            } else if model.city.isEmpty {
                Button("Use Current Location") { model.changeWeather?(Drawer.localWeather) }
                    .foregroundStyle(.cyan)
            } else {
                Text(model.weatherMessage ?? "Loading forecast…").foregroundStyle(.secondary)
            }
        case .agenda:
            if !model.calendarConnected {
                Button(model.connectingCalendar ? "Waiting for Calendar permission…" : "Connect Calendar") {
                    Task { await model.connect() }
                }
                .disabled(model.connectingCalendar)
                if let message = model.calendarMessage { Text(message).foregroundStyle(.secondary) }
            }
            if model.agenda.isEmpty {
                Text("No events for this day").foregroundStyle(.secondary)
            } else {
                if let meeting = model.agendaMeeting, let url = meeting.joinURL {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(meeting.title).fontWeight(.medium).lineLimit(1)
                            Text(meeting.date.formatted(date: .omitted, time: .shortened))
                                .font(.system(size: 10)).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Join ↗") { model.joinMeeting?(url) }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                    }
                    .padding(6)
                    .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
                }
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(model.agenda) { item in
                                HStack(spacing: 4) {
                                    Text(item.timed ? item.date.formatted(date: .omitted, time: .shortened) : "All day")
                                        .foregroundStyle(.secondary).frame(width: 62, alignment: .leading)
                                    Text(item.title).lineLimit(1)
                                    Spacer(minLength: 0)
                                    if let url = item.joinURL {
                                        Button("Join ↗") { model.joinMeeting?(url) }.foregroundStyle(.cyan)
                                    }
                                }
                                .frame(minHeight: 21)
                                .id(item.id)
                            }
                        }
                    }
                    .frame(height: CGFloat(min(model.agenda.count, 5)) * 21)
                    .onAppear {
                        if let first = model.upcoming.first { proxy.scrollTo(first.id, anchor: .top) }
                    }
                }
                if model.agenda.count > 5 { Text("Scroll for more").font(.system(size: 10)).foregroundStyle(.secondary) }
            }
        case .shelf:
            if model.files.isEmpty { Text("No files yet. Take a screenshot or drop a file onto the notch.").foregroundStyle(.secondary) }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6) {
                    ForEach(model.files, id: \.self) { entry in
                        if let file = model.payload(entry) {
                            HStack {
                                Button(Drawer.shelfName(for: file)) { NSWorkspace.shared.open(file) }
                                    .lineLimit(1)
                                    .draggable(file)
                                    .onHover { hovered in
                                        if hovered && Drawer.isScreenshotImage(file) {
                                            thumbnail = nil
                                            previewFile = file
                                        } else if !hovered && previewFile == file {
                                            previewFile = nil
                                            thumbnail = nil
                                        }
                                    }
                                Spacer()
                                Button {
                                    model.saveToDesktop(file)
                                } label: { Image(systemName: "arrow.down.to.line") }
                                .help("Save a copy to Desktop")
                                .accessibilityLabel("Save a copy to Desktop")
                                Button(model.isKept(entry) ? "Kept" : "Keep") { model.pin(entry) }
                            }
                        }
                    }
                }
            }
            .frame(maxHeight: 112)
            if previewFile != nil {
                ZStack {
                    RoundedRectangle(cornerRadius: 8).fill(.white.opacity(0.06))
                    if let thumbnail {
                        Image(decorative: thumbnail, scale: 1)
                            .resizable()
                            .scaledToFit()
                            .padding(4)
                            .accessibilityLabel("Screenshot preview")
                    } else {
                        Image(systemName: "photo").foregroundStyle(.secondary)
                    }
                }
                .frame(height: 128)
            }
            Color.clear.frame(height: 0)
                .task(id: previewFile) {
                    guard let file = previewFile else { return }
                    let image = await Task.detached(priority: .userInitiated) { Drawer.shelfThumbnail(file) }.value
                    guard !Task.isCancelled, previewFile == file else { return }
                    thumbnail = image
                }
                .onChange(of: previewFile) { _, file in model.resizeShelfPreview?(file != nil) }
                .onDisappear { previewFile = nil; thumbnail = nil }
            if let message = model.shelfMessage { Text(message).font(.system(size: 10)).foregroundStyle(.secondary) }
        case .newEvent:
            if !model.calendarConnected {
                Button(model.connectingCalendar ? "Waiting for Calendar permission…" : "Connect Calendar") {
                    Task {
                        await model.connect()
                        if model.calendarConnected { model.beginEvent() }
                    }
                }
                .disabled(model.connectingCalendar)
                if let message = model.calendarMessage { Text(message).foregroundStyle(.secondary) }
            } else if model.eventCalendar == nil {
                Text("Set a writable default calendar in Apple Calendar.").foregroundStyle(.secondary)
                Button("Open Calendar") { model.openCalendar?() }
            } else {
                TextField("Event title", text: $model.eventTitle)
                    .textFieldStyle(.roundedBorder)
                Toggle("All-day", isOn: $model.eventAllDay)
                DatePicker("Start", selection: $model.eventStart,
                           displayedComponents: model.eventAllDay ? [.date] : [.date, .hourAndMinute])
                    .onChange(of: model.eventStart) { oldStart, newStart in
                        if model.eventAllDay {
                            let calendar = Calendar.current
                            let duration = calendar.dateComponents([.day], from: calendar.startOfDay(for: oldStart),
                                                                   to: calendar.startOfDay(for: model.eventEnd)).day ?? 0
                            model.eventEnd = calendar.date(byAdding: .day, value: max(duration, 0), to: newStart) ?? newStart
                        } else {
                            model.eventEnd = newStart.addingTimeInterval(max(60, model.eventEnd.timeIntervalSince(oldStart)))
                        }
                    }
                DatePicker("End", selection: $model.eventEnd,
                           displayedComponents: model.eventAllDay ? [.date] : [.date, .hourAndMinute])
                if model.eventRange == nil {
                    Text(model.eventAllDay ? "End date must be on or after Start." : "End must be after Start.")
                        .foregroundStyle(.secondary)
                }
                HStack {
                    Text(model.eventCalendar?.title ?? "Default Calendar").foregroundStyle(.secondary)
                    Spacer()
                    Button("Save Event") { model.saveEvent() }
                        .buttonStyle(.borderedProminent)
                        .disabled(model.eventRange == nil || model.eventTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                if let error = model.eventError { Text(error).foregroundStyle(.secondary) }
            }
        case .newReminder:
            TextField("Reminder title", text: $model.reminderTitle)
                .textFieldStyle(.roundedBorder)
            if ProjectTaskCommand.available {
                Picker("Save to", selection: $model.reminderDestination) {
                    ForEach(ReminderDestination.allCases) { option in Text(option.rawValue).tag(option) }
                }
            }
            DatePicker("Due", selection: $model.reminderDue,
                       displayedComponents: model.reminderDestination == .life ? [.date] : [.date, .hourAndMinute])
            HStack {
                Spacer()
                if model.reminderDestination == .life && !model.remindersConnected {
                    Button(model.connectingReminders ? "Waiting for permission…" : "Connect Reminders") {
                        Task { await model.connectReminders() }
                    }
                    .disabled(model.connectingReminders)
                } else {
                    Button(model.savingReminder ? "Saving…" : "Save Reminder") {
                        Task { await model.saveReminder() }
                    }
                    .disabled(model.savingReminder || model.reminderTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .buttonStyle(.borderedProminent)
            if let message = model.reminderError { Text(message).foregroundStyle(.secondary) }
        case .summary: EmptyView()
        }
    }

    private func go(_ page: Page) { model.changePage?(page) }
    private func moveMonth(_ delta: Int) {
        if let date = calendar.date(byAdding: .month, value: delta, to: model.selected) { model.selected = date; model.refreshMonth() }
    }
}

struct MeetProtection {
    // Return only a Boolean to the app. Tab URLs stay inside the local script.
    static let script = #"""
    const chrome = Application('com.google.Chrome');
    if (!chrome.running()) returnResult(false);
    else returnResult(chrome.windows().some(window => window.tabs.url().some(url =>
      /^https:\/\/meet\.google\.com\/[a-z]{3}-[a-z]{4}-[a-z]{3}(?:[/?#]|$)/i.test(url)
    )));
    function returnResult(active) { active ? console.log('meeting') : console.log('idle'); }
    """#

    static func probe() -> Bool? {
        let process = Process()
        let result = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-l", "JavaScript", "-e", script]
        process.standardOutput = result
        process.standardError = result
        do { try process.run() } catch { return nil }
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return nil }
        let output = String(decoding: result.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        switch output {
        case "meeting": return true
        case "idle": return false
        default: return nil
        }
    }
}

enum PresentationSignals {
    static let clients: Set<String> = ["com.tencent.meeting", "com.microsoft.teams2", "us.zoom.xos"]
    static let slideApps = ["com.apple.iWork.Keynote", "com.microsoft.Powerpoint"]
    static let controls: Set<String> = [
        "leave meeting", "end meeting", "end meeting for all", "stop sharing", "stop screen sharing",
        "结束会议", "离开会议", "退出会议", "停止共享", "结束共享", "停止屏幕共享"
    ]

    static func hasMeetingControl(_ labels: [String]) -> Bool {
        labels.contains { controls.contains($0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()) }
    }

    static func meetingActive() -> Bool {
        guard AXIsProcessTrusted() else { return false }
        return NSWorkspace.shared.runningApplications.contains { app in
            guard let id = app.bundleIdentifier, clients.contains(id), !app.isTerminated else { return false }
            let element = AXUIElementCreateApplication(app.processIdentifier)
            AXUIElementSetMessagingTimeout(element, 0.12)
            var pending = attribute(element, kAXWindowsAttribute) as? [AXUIElement] ?? []
            var remaining = 260
            while let node = pending.popLast(), remaining > 0 {
                remaining -= 1
                if let role = attribute(node, kAXRoleAttribute) as? String, role == kAXButtonRole {
                    let labels = [kAXTitleAttribute, kAXDescriptionAttribute, kAXHelpAttribute]
                        .compactMap { attribute(node, $0) as? String }
                    if hasMeetingControl(labels) { return true }
                }
                pending.append(contentsOf: (attribute(node, kAXChildrenAttribute) as? [AXUIElement] ?? []).reversed())
            }
            return false
        }
    }

    private static func attribute(_ element: AXUIElement, _ key: String) -> AnyObject? {
        var result: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, key as CFString, &result) == .success ? result : nil
    }

    static func slideShowActive(_ running: Set<String>) -> Bool? {
        var scripts: [String] = []
        if running.contains(slideApps[0]) {
            scripts.append("""
            try
            if application id "com.apple.iWork.Keynote" is running then
             tell application id "com.apple.iWork.Keynote" to if playing then return true
            end if
            end try
            """)
        }
        if running.contains(slideApps[1]) {
            scripts.append("""
            try
            if application id "com.microsoft.Powerpoint" is running then
             tell application id "com.microsoft.Powerpoint" to if (count of slide show windows) > 0 then return true
            end if
            end try
            """)
        }
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        let source = (scripts + ["return false"]).joined(separator: "\n")
        process.arguments = ["-e", "with timeout of 3 seconds\n" + source + "\nend timeout"]
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return nil }
        return String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines) == "true"
    }
}

final class DrawerPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

@MainActor final class App: NSObject, NSApplicationDelegate {
    let model = Drawer()
    private var status: NSStatusItem!
    private var panel: NSPanel!
    private var anchor: NSPanel!
    private var reminder: NSPanel!
    private var reminderText: NSTextField!
    private var meetingCuesOn: Bool { UserDefaults.standard.object(forKey: "meetingCues") as? Bool ?? true }
    private var reminderJoin: NSButton!
    private var reminderJoinURL: URL?
    private var reminderEvents: [AgendaItem] = []
    private var lastAgendaRefresh = Date.distantPast
    private var mouseSince: Date?
    private var pointerLeftAt: Date?
    private var timer: Timer?
    private var useAppSignals: Bool { UserDefaults.standard.bool(forKey: "useAppSignals") }
    private var meetingActive = false
    private var slideShowActive = false
    private var appCheckPending = false
    private var lastAppCheck = Date.distantPast
    private var protectMeet: Bool { UserDefaults.standard.bool(forKey: "protectMeet") }
    private var meetingPageOpen = false
    private var meetMonitorUnavailable = false
    private var meetCheckPending = false
    private var lastMeetCheck = Date.distantPast
    private var launchTest: Bool { CommandLine.arguments.contains("--interface-test") }
    private var presenting = UserDefaults.standard.bool(forKey: "presentationMode")
    private var suppressed = false
    private var lastSafetyCheck = Date.distantPast
    private var lastRefresh = Date.distantPast
    private var pinned = false
    private var screen: NSScreen? {
        let chosen = UserDefaults.standard.string(forKey: "displayChoice")
        return NSScreen.screens.first { displayKey($0) == chosen }
            ?? NSScreen.screens.first { $0.safeAreaInsets.top > 0 }
            ?? NSScreen.main
    }

    private func displayKey(_ screen: NSScreen) -> String {
        guard let display = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
              let identifier = CGDisplayCreateUUIDFromDisplayID(display.uint32Value)?.takeRetainedValue()
        else { return screen.localizedName }
        return CFUUIDCreateString(nil, identifier) as String
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        status.button?.image = NSImage(systemSymbolName: "rectangle.topthird.inset.filled", accessibilityDescription: "Glance")
        rebuildMenu()
        panel = makePanel()
        anchor = makePanel()
        reminder = makePanel()
        reminder.ignoresMouseEvents = true
        reminder.contentView = NSView()
        reminderText = NSTextField(labelWithString: "")
        reminderText.textColor = .white
        reminderText.font = .systemFont(ofSize: 11, weight: .medium)
        reminderText.alignment = .center
        reminderText.lineBreakMode = .byTruncatingTail
        reminderText.translatesAutoresizingMaskIntoConstraints = false
        let backdrop = reminder.contentView!
        backdrop.wantsLayer = true
        backdrop.layer?.backgroundColor = NSColor.black.cgColor
        backdrop.layer?.cornerRadius = 8
        reminderJoin = NSButton(title: "Join ↗", target: self, action: #selector(joinFromCue))
        reminderJoin.controlSize = .small
        reminderJoin.bezelStyle = .rounded
        reminderJoin.isHidden = true
        let content = NSStackView(views: [reminderText, reminderJoin])
        content.orientation = .horizontal
        content.alignment = .centerY
        content.spacing = 5
        content.translatesAutoresizingMaskIntoConstraints = false
        reminderText.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        backdrop.addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: backdrop.leadingAnchor, constant: 8),
            content.trailingAnchor.constraint(equalTo: backdrop.trailingAnchor, constant: -8),
            content.centerYAnchor.constraint(equalTo: backdrop.centerYAnchor)
        ])
        model.joinMeeting = { [weak self] url in self?.openMeeting(url) }
        let target = DropTarget(frame: .zero)
        target.clicked = { [weak self] in self?.activateDrawer() }
        target.allowed = { [weak self] in self?.isSafeNow() == true }
        target.dropped = { [weak self] urls in self?.model.receive(urls); self?.show(.shelf) }
        anchor.contentView = target
        model.openCalendar = { [weak self] in
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.iCal") else { return }
            self?.hide()
            NSWorkspace.shared.openApplication(at: url, configuration: .init())
        }
        model.resizeShelfPreview = { [weak self] open in
            guard let self, self.panel.isVisible, self.model.page == .shelf else { return }
            let frame = self.panel.frame
            let height: CGFloat = open ? 323 : 187
            self.panel.setFrame(CGRect(x: frame.minX, y: frame.maxY - height, width: frame.width, height: height),
                                display: true)
        }
        model.editCity = { [weak self] in self?.setCity() }
        model.changeWeather = { [weak self] choice in
            self?.model.selectWeather(choice)
            self?.rebuildMenu()
        }
        model.changePage = { [weak self] page in self?.show(page) }
        let hosting = NSHostingView(rootView: DrawerView(model: model)
            .dropDestination(for: URL.self) { [weak self] urls, _ in
                guard let self, self.isSafeNow() else { return false }
                self.model.receive(urls); self.show(.shelf); return true
            })
        hosting.sizingOptions = []
        panel.contentView = hosting
        if launchTest { runInterfaceTest(); return }
        let notifications = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.didLaunchApplicationNotification,
                     NSWorkspace.didActivateApplicationNotification, NSWorkspace.didTerminateApplicationNotification,
                     NSWorkspace.sessionDidResignActiveNotification] {
            notifications.addObserver(self, selector: #selector(privacyContextChanged), name: name, object: nil)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(privacyContextChanged),
                                               name: NSApplication.didChangeScreenParametersNotification, object: nil)
        timer = Timer.scheduledTimer(timeInterval: 0.035, target: self, selector: #selector(tick), userInfo: nil, repeats: true)
        tick()
    }

    private func makePanel() -> NSPanel {
        let result = DrawerPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        result.isOpaque = false
        result.backgroundColor = .clear
        result.hasShadow = false
        result.sharingType = .none
        result.isReleasedWhenClosed = false
        result.level = .statusBar
        result.collectionBehavior = [.moveToActiveSpace, .transient, .ignoresCycle]
        return result
    }

    private func rebuildMenu() {
        let menu = NSMenu()
        menu.addItem(withTitle: "Open Drawer", action: #selector(openFromMenu), keyEquivalent: "").target = self
        menu.addItem(withTitle: "File Shelf", action: #selector(openShelf), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Open Screenshot Folder", action: #selector(openScreenshotFolder), keyEquivalent: "").target = self
        let privacy = menu.addItem(withTitle: "Presentation Mode", action: #selector(togglePresentation), keyEquivalent: "")
        privacy.target = self; privacy.state = presenting ? .on : .off
        let automatic = menu.addItem(withTitle: "Detect Meetings and Slide Shows", action: #selector(toggleAppSignals), keyEquivalent: "")
        automatic.target = self
        automatic.state = useAppSignals ? .on : .off
        let browserItem = menu.addItem(
            withTitle: meetMonitorUnavailable ? "Google Meet Protection (Chrome Access Needed)" : "Protect Google Meet in Chrome",
            action: #selector(toggleMeetProtection), keyEquivalent: ""
        )
        browserItem.target = self
        browserItem.state = protectMeet ? .on : .off
        let displayItem = NSMenuItem(title: "Display", action: nil, keyEquivalent: "")
        let displayMenu = NSMenu()
        let chosen = UserDefaults.standard.string(forKey: "displayChoice") ?? ""
        for (title, key) in [("Automatic", "")] + NSScreen.screens.map({ ($0.localizedName, displayKey($0)) }) {
            let item = displayMenu.addItem(withTitle: title, action: #selector(selectDisplay(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = key
            item.state = key == chosen ? .on : .off
        }
        displayItem.submenu = displayMenu
        menu.addItem(displayItem)
        let cues = menu.addItem(withTitle: "Meeting Countdown & Join", action: #selector(toggleMeetingCues), keyEquivalent: "")
        cues.target = self
        cues.state = meetingCuesOn ? .on : .off
        let weather = NSMenuItem(title: "Weather Location", action: nil, keyEquivalent: "")
        let locations = NSMenu()
        for (label, value) in [("Current Location", Drawer.localWeather)] + model.savedCities.map({ ($0, $0) }) {
            let option = locations.addItem(withTitle: label, action: #selector(selectWeather(_:)), keyEquivalent: "")
            option.target = self
            option.representedObject = value
            option.state = model.city == value ? .on : .off
        }
        locations.addItem(.separator())
        locations.addItem(withTitle: "Add City…", action: #selector(setCity), keyEquivalent: "").target = self
        weather.submenu = locations
        menu.addItem(weather)
        menu.addItem(withTitle: "Birthday…", action: #selector(setBirthday), keyEquivalent: "").target = self
        let login = menu.addItem(withTitle: "Launch at Login", action: #selector(toggleLaunchAtLogin), keyEquivalent: "")
        login.target = self
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(withTitle: "Quit Glance", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        status.menu = menu
    }

    private var anchorFrame: CGRect {
        guard let screen else { return .zero }
        let height = max(24, screen.safeAreaInsets.top)
        let width: CGFloat
        if let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea {
            width = max(102, screen.frame.width - left.width - right.width)
        } else {
            width = 102
        }
        return CGRect(x: screen.frame.midX - width / 2, y: screen.frame.maxY - height, width: width, height: height)
    }

    private var hoverFrame: CGRect {
        let anchor = anchorFrame
        return CGRect(x: anchor.minX - 14, y: anchor.minY - 10,
                      width: anchor.width + 28, height: anchor.height + 10)
    }

    private func hide() {
        panel.orderOut(nil)
        pinned = false
        mouseSince = nil
        pointerLeftAt = nil
    }

    private func isSafeNow() -> Bool {
        guard !presenting else { return false }
        if meetingActive || slideShowActive { return false }
        if meetingPageOpen && (protectMeet || launchTest) { return false }
        if launchTest { return true }
        let displays = NSScreen.screens.compactMap { screen in
            (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
        }
        guard !displays.isEmpty, !displays.contains(where: { CGDisplayIsInMirrorSet($0) != 0 }),
              let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        else { return false }
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let bounds = displays.map(CGDisplayBounds)
        return !windows.contains { window in
            guard let owner = window[kCGWindowOwnerPID as String] as? Int32, owner != ownPID,
                  window[kCGWindowLayer as String] as? Int == 0,
                  let raw = window[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: raw) else { return false }
            return bounds.contains { display in
                let visible = rect.intersection(display)
                return visible.width >= display.width - 2 && visible.height >= display.height - 2
            }
        }
    }

    private func suppressWindows() {
        hide()
        anchor.orderOut(nil)
        reminder.orderOut(nil)
    }

    @objc private func privacyContextChanged(_ notification: Notification) {
        suppressWindows()
        suppressed = true
        lastSafetyCheck = .distantPast
        if notification.name == NSApplication.didChangeScreenParametersNotification { rebuildMenu() }
        // Let the WindowServer settle before enabling hover on a newly active Space.
        if notification.name == NSWorkspace.activeSpaceDidChangeNotification {
            lastSafetyCheck = Date().addingTimeInterval(0.55)
        }
    }

    @objc private func selectDisplay(_ sender: NSMenuItem) {
        UserDefaults.standard.set(sender.representedObject as? String, forKey: "displayChoice")
        suppressWindows()
        lastSafetyCheck = .distantPast
        tick()
        rebuildMenu()
    }

    @objc private func toggleMeetProtection() {
        UserDefaults.standard.set(!protectMeet, forKey: "protectMeet")
        meetingPageOpen = false
        meetMonitorUnavailable = false
        lastMeetCheck = .distantPast
        lastSafetyCheck = .distantPast
        rebuildMenu()
        tick()
    }

    private func refreshMeetProtection(_ now: Date) {
        guard protectMeet, !launchTest else { return }
        guard NSWorkspace.shared.runningApplications.contains(where: { $0.bundleIdentifier == "com.google.Chrome" && !$0.isTerminated }) else {
            if meetingPageOpen { lastSafetyCheck = .distantPast }
            meetingPageOpen = false
            return
        }
        guard !meetCheckPending, now.timeIntervalSince(lastMeetCheck) > (meetMonitorUnavailable ? 15 : 0.8) else { return }
        meetCheckPending = true
        lastMeetCheck = now
        Task {
            let result = await Task.detached(priority: .utility) { MeetProtection.probe() }.value
            meetCheckPending = false
            guard protectMeet else { return }
            if meetMonitorUnavailable != (result == nil) {
                meetMonitorUnavailable = result == nil
                rebuildMenu()
            }
            if let result, result != meetingPageOpen {
                meetingPageOpen = result
                lastSafetyCheck = .distantPast
                if result { suppressWindows() }
            }
        }
    }

    @objc private func toggleAppSignals() {
        UserDefaults.standard.set(!useAppSignals, forKey: "useAppSignals")
        if useAppSignals {
            let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(options)
        }
        meetingActive = false
        slideShowActive = false
        lastAppCheck = .distantPast
        lastSafetyCheck = .distantPast
        rebuildMenu()
        tick()
    }

    private func refreshAppSignals(_ now: Date) {
        guard useAppSignals, !launchTest, !appCheckPending, now.timeIntervalSince(lastAppCheck) > 0.7 else { return }
        let running = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        let slides = running.intersection(PresentationSignals.slideApps)
        let checkMeeting = !running.isDisjoint(with: PresentationSignals.clients)
        let checkSlides = !slides.isEmpty
        if !checkMeeting { meetingActive = false }
        if !checkSlides { slideShowActive = false }
        guard checkMeeting || checkSlides else { return }
        lastAppCheck = now
        appCheckPending = true
        Task {
            let results = await Task.detached(priority: .utility) {
                (checkMeeting && PresentationSignals.meetingActive(), checkSlides ? PresentationSignals.slideShowActive(slides) : false)
            }.value
            appCheckPending = false
            guard useAppSignals else { return }
            meetingActive = results.0
            if let slideResult = results.1 { slideShowActive = slideResult }
            lastSafetyCheck = .distantPast
            if meetingActive || slideShowActive { suppressWindows() }
        }
    }

    private func runInterfaceTest() {
        presenting = false
        suppressed = false
        precondition(hoverFrame.width == anchorFrame.width + 28)
        precondition(hoverFrame.minY == anchorFrame.minY - 10)
        anchor.setFrame(anchorFrame, display: true)
        anchor.orderFrontRegardless()
        model.forecast = Forecast.Daily(
            time: (1...7).map { "2026-12-0\($0)" },
            temperature_2m_max: Array(repeating: 18, count: 7),
            temperature_2m_min: Array(repeating: 9, count: 7),
            precipitation_probability_max: [0, 25, 40, 70, 100, nil, 15]
        )
        model.markedDays = [Calendar.current.startOfDay(for: model.selected): [
            .init(id: "work", name: "Work", color: .red), .init(id: "personal", name: "Personal", color: .blue)
        ]]
        let fixture = AgendaItem(id: "test-meeting", title: "Project review", date: Date().addingTimeInterval(120),
                                 timed: true, fromCalendar: true, joinURL: URL(string: "https://meet.google.com/abc-defg-hij"))
        model.agenda = [fixture] + (1...6).map {
            AgendaItem(id: "test-\($0)", title: "Item \($0)", date: fixture.date.addingTimeInterval(Double($0 * 900)),
                       timed: true, fromCalendar: false)
        }
        for page in [Page.summary, .month, .weather, .agenda, .shelf, .newEvent, .newReminder] {
            show(page)
            panel.contentView?.layoutSubtreeIfNeeded()
            precondition(panel.isVisible && model.page == page && panel.frame.height > 0)
            precondition(abs(panel.frame.maxY - (anchorFrame.minY + 12)) < 1)
            precondition(abs(panel.frame.midX - anchorFrame.midX) < 1)
        }
        renderCue(.countdown(30), event: fixture)
        precondition(reminderText.stringValue == "In 30 min" && reminder.ignoresMouseEvents)
        renderCue(.title, event: fixture)
        precondition(reminderText.stringValue == fixture.title && reminder.ignoresMouseEvents)
        renderCue(.join, event: fixture)
        precondition(reminder.isVisible && !reminderJoin.isHidden && !reminder.ignoresMouseEvents)
        precondition(reminderJoinURL == fixture.joinURL && abs(reminder.frame.maxY - anchorFrame.minY - 1) < 1)
        presenting = true
        suppressWindows()
        precondition(!panel.isVisible && !anchor.isVisible && !reminder.isVisible)
        precondition((anchor.contentView as? DropTarget)?.allowed?() == false)
        activateDrawer()
        show(.shelf)
        tick()
        precondition(!panel.isVisible && !anchor.isVisible && !reminder.isVisible)
        presenting = false
        lastSafetyCheck = .distantPast
        tick()
        precondition(anchor.isVisible)
        for signal in 0...2 {
            meetingPageOpen = signal == 0
            meetingActive = signal == 1
            slideShowActive = signal == 2
            lastSafetyCheck = .distantPast
            tick()
            activateDrawer()
            show(.shelf)
            precondition(!panel.isVisible && !anchor.isVisible && !reminder.isVisible)
            precondition((anchor.contentView as? DropTarget)?.allowed?() == false)
        }
        meetingPageOpen = false
        meetingActive = false
        slideShowActive = false
        lastSafetyCheck = .distantPast
        tick()
        precondition(anchor.isVisible)
        print("Native panel checks passed for seven pages, presentation mode, protected apps, the drop gate, and recovery")
        NSApp.terminate(nil)
    }

    @objc private func tick() {
        let now = Date()
        refreshMeetProtection(now)
        refreshAppSignals(now)
        if now.timeIntervalSince(lastSafetyCheck) > 0.25 {
            lastSafetyCheck = now
            suppressed = !isSafeNow()
        }
        if !launchTest && now.timeIntervalSince(lastRefresh) > 60 {
            lastRefresh = now
            model.refreshShelf()
        }
        if suppressed || presenting { hide(); anchor.orderOut(nil); reminder.orderOut(nil); return }
        let frame = anchorFrame
        if anchor.frame != frame { anchor.setFrame(frame, display: true) }
        (anchor.contentView as? DropTarget)?.drawSoftwareNotch = (screen?.safeAreaInsets.top ?? 0) == 0
        if !anchor.isVisible { anchor.orderFrontRegardless() }
        let point = NSEvent.mouseLocation
        if reminder.isVisible && reminderJoinURL != nil && reminder.frame.contains(point) {
            mouseSince = nil
            pointerLeftAt = nil
        } else if hoverFrame.contains(point) {
            pointerLeftAt = nil
            if mouseSince == nil { mouseSince = now }
            if !panel.isVisible, let mouseSince, now.timeIntervalSince(mouseSince) >= 0.07 { show(.summary) }
        } else {
            mouseSince = nil
            if panel.isVisible && (panel.frame.contains(point) || pinned) {
                pointerLeftAt = nil
                if pinned && NSEvent.pressedMouseButtons != 0 && !panel.frame.contains(point) { hide() }
            } else if panel.isVisible {
                if let left = pointerLeftAt {
                    if now.timeIntervalSince(left) >= 0.12 { hide() }
                } else { pointerLeftAt = now }
            }
        }
        updateReminder(now)
    }

    private func updateReminder(_ now: Date) {
        guard meetingCuesOn, !panel.isVisible, !launchTest else { reminder.orderOut(nil); return }
        if now.timeIntervalSince(lastAgendaRefresh) >= 8 {
            lastAgendaRefresh = now
            reminderEvents = model.imminentMeetings(at: now)
        }
        guard let event = reminderEvents.first(where: { $0.date > now }),
              let cue = MeetingCue.at(secondsLeft: event.date.timeIntervalSince(now)) else {
            reminderJoinURL = nil
            reminder.orderOut(nil)
            return
        }
        renderCue(cue, event: event)
    }

    private func renderCue(_ cue: MeetingCue, event: AgendaItem) {
        let message: String
        switch cue {
        case .countdown(let minute): message = "In \(minute) min"
        case .title, .join: message = event.title
        }
        let canJoin = cue == .join && event.joinURL != nil
        reminderJoinURL = canJoin ? event.joinURL : nil
        reminderJoin.isHidden = !canJoin
        reminder.ignoresMouseEvents = !canJoin
        if reminderText.stringValue != message { reminderText.stringValue = message }
        let width = max(anchorFrame.width, canJoin ? 235 : cue == .title ? 205 : 106)
        let frame = CGRect(x: anchorFrame.midX - width / 2, y: anchorFrame.minY - 23, width: width, height: 24)
        if reminder.frame != frame { reminder.setFrame(frame, display: true) }
        if !reminder.isVisible { reminder.orderFrontRegardless() }
    }

    private func openMeeting(_ url: URL) {
        guard isSafeNow(), MeetingLink.isSupported(url) else { return }
        suppressWindows()
        _ = NSWorkspace.shared.open(url)
    }

    @objc private func joinFromCue() {
        if let url = reminderJoinURL { openMeeting(url) }
    }

    @objc private func toggleMeetingCues() {
        UserDefaults.standard.set(!meetingCuesOn, forKey: "meetingCues")
        lastAgendaRefresh = .distantPast
        reminder.orderOut(nil)
        rebuildMenu()
    }

    private func activateDrawer() {
        guard isSafeNow() else { return }
        if panel.isVisible && pinned { hide(); return }
        pinned = true
        if panel.isVisible { model.greet() }
        else { show(.summary, explicit: true) }
    }

    private func show(_ page: Page, explicit: Bool = false) {
        guard isSafeNow() else { hide(); return }
        if page == .summary && !panel.isVisible {
            if !launchTest {
                model.prepare(explicit: explicit)
                Task { await model.loadWeather() }
            }
        }
        reminder.orderOut(nil)
        if page == .month && !launchTest { model.refreshMonth() }
        if page == .agenda && !launchTest { model.refreshAgenda() }
        if page == .newEvent && !launchTest {
            pinned = true
            model.beginEvent()
        }
        if page == .newReminder && !launchTest {
            pinned = true
            model.beginReminder()
        }
        if page == .shelf && !launchTest { model.refreshShelf() }
        model.page = page
        let heights: [Page: CGFloat] = [.summary: 65, .month: 249, .weather: 133, .agenda: 246, .shelf: 187, .newEvent: 255, .newReminder: 227]
        let size = CGSize(width: 365, height: heights[page]!)
        let frame = CGRect(x: anchorFrame.midX - size.width / 2, y: anchorFrame.minY - size.height + 12, width: size.width, height: size.height)
        panel.setFrame(frame, display: true)
        panel.orderFrontRegardless()
        if (page == .newEvent || page == .newReminder) && !launchTest { panel.makeKey() }
    }

    @objc private func openFromMenu() { pinned = true; show(.summary, explicit: true); if panel.isVisible { model.greet() } }
    @objc private func openScreenshotFolder() {
        let folder = Drawer.screenshotFolder
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            NSWorkspace.shared.open(folder)
        } catch {
            model.shelfMessage = "Could not open the screenshot folder."
            openShelf()
        }
    }

    @objc private func openShelf() { pinned = true; model.refreshShelf(); show(.shelf) }
    @objc private func toggleLaunchAtLogin() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            let alert = NSAlert()
            alert.messageText = "Couldn't change Launch at Login"
            alert.informativeText = "\(error.localizedDescription)\n\nMove Glance.app to /Applications and try again."
            alert.runModal()
        }
        rebuildMenu()
    }

    @objc private func togglePresentation() { presenting.toggle(); UserDefaults.standard.set(presenting, forKey: "presentationMode"); if presenting { suppressWindows() }; rebuildMenu() }
    @objc private func setBirthday() {
        let alert = NSAlert()
        alert.messageText = "Birthday"
        alert.informativeText = "Glance celebrates this month and day each year. The setting stays on this Mac."
        let picker = NSDatePicker(frame: CGRect(x: 0, y: 0, width: 220, height: 28))
        picker.datePickerElements = [.yearMonthDay]
        picker.dateValue = UserDefaults.standard.object(forKey: "birthday") as? Date ?? Date()
        alert.accessoryView = picker
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Remove Birthday")
        NSApp.activate()
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            UserDefaults.standard.set(picker.dateValue, forKey: "birthday")
        case .alertThirdButtonReturn:
            UserDefaults.standard.removeObject(forKey: "birthday")
        default: break
        }
    }

    @objc private func selectWeather(_ sender: NSMenuItem) {
        if let value = sender.representedObject as? String { model.changeWeather?(value) }
    }

    @objc private func setCity() {
        let alert = NSAlert()
        alert.messageText = "Add Weather City"
        NSApp.activate()
        let field = NSTextField(frame: CGRect(x: 0, y: 0, width: 220, height: 25))
        field.placeholderString = "City name"
        alert.accessoryView = field
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        if alert.runModal() == .alertFirstButtonReturn {
            let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if !name.isEmpty && name != Drawer.localWeather { model.changeWeather?(name) }
        }
    }
}

final class DropTarget: NSView {
    var clicked: (() -> Void)?
    var allowed: (() -> Bool)?
    var dropped: (([URL]) -> Void)?
    var drawSoftwareNotch = false {
        didSet { if oldValue != drawSoftwareNotch { needsDisplay = true } }
    }
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        registerForDraggedTypes([.fileURL])
    }
    required init?(coder: NSCoder) { nil }
    override func draw(_ dirtyRect: NSRect) {
        if drawSoftwareNotch {
            NSColor(white: 0.075, alpha: 1).setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 8, yRadius: 8).fill()
        }
    }
    override func mouseDown(with event: NSEvent) { clicked?() }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        allowed?() == true ? .copy : []
    }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard allowed?() == true,
              let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
              !urls.isEmpty else { return false }
        dropped?(urls)
        return true
    }
}

if CommandLine.arguments.contains("--self-test") {
    let formatter = ISO8601DateFormatter()
    for day in ["2026-12-24", "2026-12-25", "2027-01-01", "2027-02-06"] {
        precondition(Theme.current(formatter.date(from: day + "T12:00:00+08:00")!) != nil)
    }
    let birthday = formatter.date(from: "2000-04-20T12:00:00+08:00")!
    let birthdayThisYear = formatter.date(from: "2026-04-20T12:00:00+08:00")!
    precondition(Theme.current(birthdayThisYear) == nil)
    precondition(Theme.current(birthdayThisYear, birthday: birthday)?.greeting == "Happy Birthday!")
    precondition(Theme.current(formatter.date(from: "2026-12-05T12:00:00+08:00")!) == nil)
    precondition(PresentationSignals.hasMeetingControl(["Stop Sharing"]))
    precondition(PresentationSignals.hasMeetingControl(["离开会议"]))
    precondition(!PresentationSignals.hasMeetingControl(["Start meeting", "Share", "Edit Slide"]))
    MainActor.assumeIsolated {
        let draft = Drawer()
        let start = formatter.date(from: "2026-12-06T14:00:00+08:00")!
        draft.eventStart = start
        draft.eventEnd = start.addingTimeInterval(4500)
        precondition(draft.eventRange?.duration == 4500)
        draft.eventEnd = start
        precondition(draft.eventRange == nil)
        draft.eventAllDay = true
        let calendar = Calendar.current
        let day = calendar.startOfDay(for: start)
        precondition(draft.eventRange?.start == day)
        precondition(draft.eventRange?.end == calendar.date(byAdding: .day, value: 1, to: day))
        draft.eventEnd = calendar.date(byAdding: .day, value: 2, to: start)!
        precondition(draft.eventRange?.end == calendar.date(byAdding: .day, value: 3, to: day))
    }
    let hourly = Forecast.Hourly(time: ["2026-12-06T23:00", "2026-12-07T00:00", "2026-12-07T01:00"],
                                 precipitation_probability: [0, 55, 30])
    precondition(hourly.chanceEndingNextHour(at: formatter.date(from: "2026-12-06T23:45:00+08:00")!, offset: 28800) == 55)
    precondition(hourly.chanceEndingNextHour(at: formatter.date(from: "2026-12-07T00:00:00+08:00")!, offset: 28800) == 30)
    precondition(hourly.chanceEndingNextHour(at: formatter.date(from: "2026-12-07T01:05:00+08:00")!, offset: 28800) == nil)
    let examples = [
        "https://meeting.tencent.com/dm/Example",
        "https://teams.microsoft.com/l/meetup-join/fixture?context=test",
        "https://teams.microsoft.com/meet/123456?p=fake",
        "https://example.zoom.us/j/123456789?pwd=fake",
        "https://meet.google.com/abc-defg-hij",
        "https://vc.feishu.cn/j/123456789",
        "https://vc.larksuite.com/j/123456789",
        "https://meeting.dingtalk.com/join/123456789"
    ]
    for source in examples {
        let url = URL(string: source)!
        precondition(MeetingLink.find(nil, in: ["Join: \(source)"]) == url)
    }
    precondition(!MeetingLink.isSupported(URL(string: "https://meet.google.com.example.org/abc-defg-hij")!))
    precondition(!MeetingLink.isSupported(URL(string: "https://zoom.us/download")!))
    precondition(!MeetingLink.isSupported(URL(string: "http://meet.google.com/abc-defg-hij")!))
    for minute in [30, 15, 10, 5, 4] {
        let seconds = Double(minute * 60)
        precondition(MeetingCue.at(secondsLeft: seconds + 0.1) == nil)
        precondition(MeetingCue.at(secondsLeft: seconds - 0.1) == .countdown(minute))
        precondition(MeetingCue.at(secondsLeft: seconds - 2) == (minute >= 15 ? .title : nil))
        precondition(MeetingCue.at(secondsLeft: seconds - 4) == nil)
    }
    precondition(MeetingCue.at(secondsLeft: 180) == .join)
    precondition(MeetingCue.at(secondsLeft: 1) == .join)
    precondition(MeetingCue.at(secondsLeft: 0) == nil)
    try {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let source = scratch.appendingPathComponent("Screenshot.png")
        let contents = Data([1, 2, 3])
        try contents.write(to: source)
        let copy = try Drawer.saveDesktopCopy(of: source, to: scratch)
        precondition(copy.lastPathComponent == "Screenshot 2.png")
        let restored = try Data(contentsOf: copy)
        precondition(restored == contents)
        precondition(FileManager.default.fileExists(atPath: source.path))
        let capture = scratch.appendingPathComponent("Screenshot 2026-12-07 at 14.30.00.png")
        precondition(Drawer.shelfName(for: capture) == "2026-12-07 at 14.30.00.png")
        precondition(Drawer.shelfName(for: scratch.appendingPathComponent("My screenshot.png")) == "My screenshot.png")
        let tinyImage = NSImage(size: NSSize(width: 24, height: 24), flipped: false) { rect in
            NSColor.blue.setFill()
            rect.fill()
            return true
        }
        try tinyImage.tiffRepresentation!.write(to: capture)
        precondition(Drawer.shelfThumbnail(capture)?.width == 24)
        precondition(Drawer.isScreenshotImage(source))
        precondition(!Drawer.isScreenshotImage(scratch.appendingPathComponent("Recording.mov")))
    }()
    print("Forecast, event range, meeting links and timing, and File Shelf checks passed")
} else {
    MainActor.assumeIsolated {
        let application = NSApplication.shared
        let delegate = App()
        application.delegate = delegate
        application.run()
    }
}
