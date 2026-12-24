import SwiftUI
import UserNotifications

@MainActor
final class ReleaseModel: ObservableObject {
    enum Scope: String, CaseIterable { case tracked = "Tracked", everything = "Everything" }

    @Published private(set) var tracked: [ReleaseSeries] = []
    /// Every known release of the tracked series, by series.
    @Published private(set) var history: [String: [Release]] = [:]
    /// What's coming for the tracked series, plus the last few weeks.
    @Published private(set) var upcoming: [Release] = []
    /// Every release of the weeks opened so far, by their Monday.
    @Published private(set) var weeks: [Day: [Release]] = [:]
    @Published private(set) var catalog: MangaCatalog?
    @Published private(set) var hasMetron = false
    @Published private(set) var isLoading = false
    @Published private(set) var problem: String?
    @Published private(set) var remindersOn = UserDefaults.standard.bool(forKey: "releaseReminders")
    @Published var message: String?

    /// The search sheet, and what to look for when it opens.
    @Published var isSearching = false
    var searchText = ""

    let store: ReleaseStore
    private var updating: Task<Void, Never>?
    /// Weeks where something failed to load, to try again next time.
    private var incomplete: Set<Day> = []

    init() {
        let files = FileManager.default
        let support = files.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let caches = files.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        try? files.createDirectory(at: support, withIntermediateDirectories: true)
        store = ReleaseStore(trackedFile: support.appendingPathComponent("releases.json"),
                             cache: caches.appendingPathComponent("Releases"))
        let token = Logins.metron.load()
        hasMetron = token != nil
        Task {
            if let token { await store.connect(to: MetronClient(token: token)) }
            tracked = await store.tracked()
            await showSaved()
            // Without this, a released app would only remind you after opening the tab.
            if !tracked.isEmpty { update() }
        }
    }

    // MARK: Metron

    func connectMetron(token: String) async throws {
        let client = MetronClient(token: token)
        _ = try await client.search("batman")
        Logins.metron.save(token)
        await store.connect(to: client)
        hasMetron = true
        weeks = [:]
        update()
    }

    func disconnectMetron() {
        Logins.metron.delete()
        hasMetron = false
        weeks = [:]
        Task { await store.connect(to: nil) }
    }

    // MARK: Tracking

    func isTracked(_ id: String) -> Bool { tracked.contains { $0.id == id } }

    func toggle(_ series: ReleaseSeries) {
        if let index = tracked.firstIndex(where: { $0.id == series.id }) {
            tracked.remove(at: index)
            upcoming.removeAll { $0.seriesID == series.id }
            history[series.id] = nil
        } else {
            tracked.append(series)
        }
        let list = tracked
        Task { await store.save(tracked: list) }
        update()
    }

    func toggle(_ release: Release) {
        toggle(ReleaseSeries(id: release.seriesID, kind: release.kind, name: release.series, detail: release.publisher ?? ""))
    }

    /// Opens the search for a series you already have.
    func find(_ name: String) {
        searchText = name.replacingOccurrences(of: #"\s*\(.*?\)"#, with: "", options: .regularExpression)
        isSearching = true
    }

    // MARK: Loading

    private var firstDay: Day { Day.today.adding(days: -21) }

    /// Fills the list from saved copies, so it shows at once.
    private func showSaved() async {
        var found: [Release] = []
        for series in tracked {
            if let id = series.metronID {
                found += await store.savedComics(series: id)
            } else if let catalog {
                found += catalog.releases(of: series.id)
            }
        }
        show(found)
    }

    private func show(_ releases: [Release]) {
        let ids = Set(tracked.map(\.id)), first = firstDay
        history = Dictionary(grouping: releases.filter { ids.contains($0.seriesID) }, by: \.seriesID)
        upcoming = releases.filter { $0.day >= first && $0.isUndated != true && ids.contains($0.seriesID) }.sorted { ($0.day, $0.title) < ($1.day, $1.title) }
        scheduleReminders()
    }

    func update(refresh: Bool = false) {
        updating?.cancel()
        updating = Task { await load(refresh: refresh) }
    }

    func refresh() async {
        update(refresh: true)
        await updating?.value
    }

    private func load(refresh: Bool) async {
        isLoading = true
        defer { if !Task.isCancelled { isLoading = false } }
        var trouble: Error?
        do {
            catalog = try await store.manga(refresh: refresh)
        } catch is CancellationError {
            return
        } catch {
            trouble = error
        }
        await showSaved()
        guard !Task.isCancelled else { return }
        var found = history.values.flatMap { $0 }.filter { $0.kind == .manga }
        for series in tracked {
            guard let id = series.metronID else { continue }
            do {
                found += try await store.comics(series: id, refresh: refresh)
            } catch is CancellationError {
                return
            } catch {
                trouble = error
                found += await store.savedComics(series: id)
            }
            guard !Task.isCancelled else { return }
        }
        show(found)
        problem = trouble?.localizedDescription
    }

    /// Everything on sale in a week, for the Everything view.
    func loadWeek(_ start: Day, refresh: Bool = false) async {
        guard refresh || weeks[start] == nil || incomplete.contains(start) else { return }
        var found: [Release] = []
        var trouble: Error?
        do {
            let catalog = try await store.manga()
            self.catalog = catalog
            found += catalog.releases(from: start, to: start.adding(days: 6))
        } catch is CancellationError {
            return
        } catch {
            trouble = error
        }
        if hasMetron {
            do {
                found += try await store.comics(week: start, refresh: refresh)
            } catch is CancellationError {
                return
            } catch {
                trouble = error
            }
        }
        problem = trouble?.localizedDescription
        if trouble == nil { incomplete.remove(start) } else { incomplete.insert(start) }
        if trouble == nil || !found.isEmpty { weeks[start] = found.sorted { ($0.day, $0.title) < ($1.day, $1.title) } }
    }

    // MARK: Reminders

    func setReminders(_ isOn: Bool) async {
        if isOn {
            let center = UNUserNotificationCenter.current()
            let allowed = (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
            guard allowed else {
                message = "iPadOS didn't allow notifications. In LiveContainer, open Riot Reader's settings and turn on “Fix Local Notification”, then restart the app and try again."
                return
            }
        }
        remindersOn = isOn
        UserDefaults.standard.set(isOn, forKey: "releaseReminders")
        scheduleReminders()
    }

    /// One reminder at 9 in the morning for each day with something tracked.
    private func scheduleReminders() {
        let center = UNUserNotificationCenter.current()
        guard remindersOn else {
            center.removeAllPendingNotificationRequests()
            return
        }
        let now = Date()
        let days = Dictionary(grouping: upcoming, by: \.day).sorted { $0.key < $1.key }
        var requests: [UNNotificationRequest] = []
        for (day, releases) in days {
            let when = DateComponents(year: day.year, month: day.month, day: day.day, hour: 9)
            guard let date = Calendar(identifier: .gregorian).date(from: when), date > now else { continue }
            let content = UNMutableNotificationContent()
            content.title = releases.count == 1 ? "Out today" : "\(releases.count) releases today"
            content.body = releases.prefix(4).map(\.title).joined(separator: ", ") + (releases.count > 4 ? " and more" : "")
            content.sound = .default
            requests.append(UNNotificationRequest(identifier: "release-\(day.iso)", content: content,
                                                  trigger: UNCalendarNotificationTrigger(dateMatching: when, repeats: false)))
        }
        center.removeAllPendingNotificationRequests()
        // iPadOS keeps at most 64 pending reminders per app.
        for request in requests.prefix(60) { center.add(request) }
    }
}
