import SwiftUI
import UIKit

enum KindFilter: String, CaseIterable { case all = "Comics and manga", comics = "Comics only", manga = "Manga only" }
enum FormatFilter: String, CaseIterable { case all = "Print and digital", print = "Print only", digital = "Digital only" }

struct ReleasesView: View {
    @EnvironmentObject private var releases: ReleaseModel
    @Environment(\.theme) private var theme
    @Environment(\.horizontalSizeClass) private var width
    @AppStorage("releaseScope") private var scope = ReleaseModel.Scope.everything
    @AppStorage("releaseKind") private var kind = KindFilter.all
    @AppStorage("releaseFormat") private var format = FormatFilter.all
    @State private var selected = Day.today
    @State private var month = Day.today
    @State private var connecting = false
    @State private var managing = false

    private func matches(_ release: Release) -> Bool {
        switch kind {
        case .all: break
        case .comics: if release.kind != .comic { return false }
        case .manga: if release.kind != .manga { return false }
        }
        switch format {
        case .all: return true
        case .print: return release.isPrint
        case .digital: return release.kind == .comic || release.isDigital
        }
    }

    private var tracked: [Release] { releases.upcoming.filter(matches) }

    private var sections: [(day: Day, items: [Release])] {
        let items = scope == .tracked
            ? tracked.filter { $0.day >= min(selected, Day.today).adding(days: -7) }
            : (releases.weeks[selected.startOfWeek] ?? []).filter(matches)
        return Dictionary(grouping: items, by: \.day).sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
    }

    var body: some View {
        GeometryReader { area in
            if width == .regular && area.size.width > 900 {
                HStack(alignment: .top, spacing: 0) {
                    ScrollView { calendar.padding(20) }.frame(width: 360)
                    list
                }
            } else {
                VStack(spacing: 0) {
                    calendar.padding(.horizontal, 20).padding(.vertical, 10)
                    list
                }
            }
        }
        .navigationTitle("Releases")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker("Show", selection: $scope) {
                    ForEach(ReleaseModel.Scope.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .frame(width: 240)
            }
            ToolbarItem(placement: .topBarLeading) {
                NavigationLink(value: Place.discovery) { Label("Discovery", systemImage: "newspaper").labelStyle(.titleAndIcon) }
            }
            ToolbarItem(placement: .primaryAction) {
                Button { releases.searchText = ""; releases.isSearching = true } label: { Label("Find a series", systemImage: "magnifyingglass") }
            }
            ToolbarItem(placement: .primaryAction) { options }
        }
        .sheet(isPresented: $connecting) { MetronSheet() }
        .sheet(isPresented: $managing) { TrackedSheet() }
        .alert("Releases", isPresented: Binding(get: { releases.message != nil }, set: { if !$0 { releases.message = nil } })) {
            Button("OK") {}
        } message: {
            Text(releases.message ?? "")
        }
        .task { releases.update() }
        .task(id: "\(scope.rawValue)\(selected.startOfWeek.iso)\(releases.hasMetron)") {
            if scope == .everything { await releases.loadWeek(selected.startOfWeek) }
        }
    }

    // MARK: Calendar

    private var calendar: some View {
        let marks = Dictionary(grouping: tracked, by: \.day).mapValues(\.count)
        return VStack(spacing: 8) {
            HStack {
                Text(month.date.formatted(.dateTime.month(.wide).year())).font(.title3.bold()).foregroundStyle(theme.text)
                Spacer()
                Button("Today") { select(.today) }
                arrow("Previous month", "chevron.left") { month = month.adding(months: -1) }
                arrow("Next month", "chevron.right") { month = month.adding(months: 1) }
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: 7), spacing: 2) {
                ForEach(Array(["M", "T", "W", "T", "F", "S", "S"].enumerated()), id: \.offset) { _, name in
                    Text(name).font(.caption).foregroundStyle(theme.secondary).accessibilityHidden(true)
                }
                ForEach(Array(month.monthGrid.enumerated()), id: \.offset) { _, day in
                    if let day { cell(day, count: marks[day] ?? 0) } else { Color.clear.frame(height: 38) }
                }
            }
        }
    }

    private func arrow(_ title: String, _ icon: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Label(title, systemImage: icon).labelStyle(.iconOnly).frame(width: 36, height: 36) }
    }

    private func cell(_ day: Day, count: Int) -> some View {
        let isSelected = day == selected
        let isShown = scope == .everything && day.startOfWeek == selected.startOfWeek
        return Button { select(day) } label: {
            VStack(spacing: 2) {
                Text("\(day.day)")
                    .font(.callout.weight(day == .today ? .bold : .medium))
                    .foregroundStyle(isSelected ? theme.background : day == .today ? theme.accent : theme.text)
                Circle().fill(count > 0 ? (isSelected ? theme.background : theme.badge ?? theme.accent) : Color.clear).frame(width: 5, height: 5)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 38)
            .background(isSelected ? theme.accent : isShown ? theme.surface : Color.clear, in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(day.date.formatted(date: .long, time: .omitted) + (count > 0 ? ", \(count) tracked" : ""))
    }

    private func select(_ day: Day) {
        selected = day
        month = day
    }

    // MARK: List

    private var list: some View {
        ScrollViewReader { scroll in
            List {
                if !releases.hasMetron && kind != .manga {
                    Section {
                        Button { connecting = true } label: {
                            Label("Connect Metron to see comics", systemImage: "link").foregroundStyle(theme.accent)
                        }
                    }
                    .listRowBackground(theme.surface)
                }
                if let problem = releases.problem {
                    Section { Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(theme.text) }
                        .listRowBackground(theme.surface)
                }
                ForEach(sections, id: \.day) { section in
                    Section {
                        ForEach(section.items) { ReleaseRow(release: $0) }
                    } header: {
                        Text(heading(section.day)).foregroundStyle(section.day == .today ? theme.accent : theme.secondary)
                    }
                    .listRowBackground(theme.surface)
                    .id(section.day)
                }
            }
            .scrollContentBackground(.hidden)
            .overlay { if sections.isEmpty { empty } }
            .refreshable {
                await releases.refresh()
                if scope == .everything { await releases.loadWeek(selected.startOfWeek, refresh: true) }
            }
            .onChange(of: selected) { jump(scroll) }
            .onChange(of: sections.map(\.day)) { jump(scroll) }
        }
    }

    /// Goes to the chosen day, or the first one after it with something on.
    private func jump(_ scroll: ScrollViewProxy) {
        guard let day = sections.map(\.day).first(where: { $0 >= selected }) ?? sections.last?.day else { return }
        withAnimation { scroll.scrollTo(day, anchor: .top) }
    }

    private func heading(_ day: Day) -> String {
        let text = day.date.formatted(.dateTime.weekday(.wide).month(.wide).day())
        if day == .today { return "Today, \(text)" }
        return day == Day.today.adding(days: 1) ? "Tomorrow, \(text)" : text
    }

    @ViewBuilder private var empty: some View {
        if scope == .tracked && releases.tracked.isEmpty {
            VStack(spacing: 14) {
                Notice(title: "Track a series", icon: "bell", message: "Follow comics and manga to see when the next one comes out.")
                Button("Find a series") { releases.searchText = ""; releases.isSearching = true }.buttonStyle(.borderedProminent)
            }
            .fixedSize(horizontal: false, vertical: true)
        } else if releases.isLoading || (scope == .everything && releases.weeks[selected.startOfWeek] == nil && releases.problem == nil) {
            ProgressView()
        } else if releases.problem == nil {
            Notice(title: scope == .tracked ? "Nothing announced yet" : "Nothing this week", icon: "calendar",
                   message: scope == .tracked ? "Dates appear here as publishers announce them." : "Check the filters, or choose another week.")
        }
    }

    // MARK: Options

    private var options: some View {
        Menu {
            Picker("Show", selection: $kind) { ForEach(KindFilter.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
            Picker("Manga format", selection: $format) { ForEach(FormatFilter.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
            Toggle("Remind me on release day", isOn: Binding(get: { releases.remindersOn }, set: { on in Task { await releases.setReminders(on) } }))
            Button { managing = true } label: { Label("Tracked series (\(releases.tracked.count))", systemImage: "list.bullet") }
            if releases.hasMetron {
                Button(role: .destructive) { releases.disconnectMetron() } label: { Label("Disconnect Metron", systemImage: "link") }
            } else {
                Button { connecting = true } label: { Label("Connect Metron", systemImage: "link") }
            }
        } label: {
            Label("Options", systemImage: "ellipsis.circle")
        }
    }
}

struct ReleaseRow: View {
    let release: Release
    @EnvironmentObject private var releases: ReleaseModel
    @Environment(\.theme) private var theme
    @Environment(\.openURL) private var openURL

    var body: some View {
        HStack(spacing: 14) {
            Button { if let link = release.link { openURL(link) } } label: {
                HStack(spacing: 14) {
                    ReleaseCover(urls: release.covers)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(release.title).foregroundStyle(theme.text).lineLimit(2)
                        Text(release.kind == .comic ? "Comic" : release.detail).font(.subheadline).foregroundStyle(theme.secondary).lineLimit(1)
                    }
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Opens its page in the browser")
            TrackButton(isOn: releases.isTracked(release.seriesID)) { releases.toggle(release) }
        }
    }
}

struct TrackButton: View {
    let isOn: Bool
    let action: () -> Void
    @Environment(\.theme) private var theme

    var body: some View {
        Button(action: action) {
            Label(isOn ? "Stop tracking" : "Track this series", systemImage: isOn ? "bell.fill" : "bell")
                .labelStyle(.iconOnly)
                .font(.title3)
                .frame(width: 44, height: 44)
        }
        .buttonStyle(.plain)
        .foregroundStyle(isOn ? theme.badge ?? theme.accent : theme.secondary)
    }
}

/// Tries each address in turn; upcoming books often have no cover yet.
struct ReleaseCover: View {
    let urls: [URL]
    @EnvironmentObject private var model: AppModel
    @Environment(\.theme) private var theme
    @State private var image: UIImage?

    var body: some View {
        RoundedRectangle(cornerRadius: 4)
            .fill(theme.background)
            .frame(width: 50, height: 74)
            .overlay {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    Image(systemName: "book.closed").foregroundStyle(theme.secondary)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 4))
            .task(id: urls) {
                image = nil
                for url in urls {
                    let found = try? await model.images.web(url)
                    if Task.isCancelled { return }
                    if let found {
                        image = found
                        return
                    }
                }
            }
            .accessibilityHidden(true)
    }
}

// MARK: Sheets

struct ReleaseSearch: View {
    @EnvironmentObject private var releases: ReleaseModel
    @Environment(\.theme) private var theme
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var manga: [ReleaseSeries] = []
    @State private var comics: [ReleaseSeries] = []
    @State private var searched = ""
    @State private var problem: String?

    var body: some View {
        NavigationStack {
            List {
                if let problem { Section { Text(problem).foregroundStyle(theme.secondary) }.listRowBackground(theme.surface) }
                results("Manga", manga)
                results("Comics", comics)
                if !releases.hasMetron, !searched.isEmpty {
                    Section { Text("To find comics too, connect Metron from the menu in Releases.").foregroundStyle(theme.secondary) }
                        .listRowBackground(theme.surface)
                }
            }
            .scrollContentBackground(.hidden)
            .background { Backdrop() }
            .overlay {
                if manga.isEmpty && comics.isEmpty {
                    if searched.isEmpty {
                        Notice(title: "Find a series to track", icon: "magnifyingglass", message: "Different editions of a manga are listed separately.")
                    } else if problem == nil {
                        Notice(title: "No results for “\(searched)”", icon: "magnifyingglass", message: "Try fewer words, or the English title.")
                    }
                }
            }
            .navigationTitle("Track a series")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $text, prompt: "Comic or manga")
            .autocorrectionDisabled()
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .onAppear { text = releases.searchText }
        .task(id: text) { await search() }
    }

    @ViewBuilder private func results(_ title: String, _ list: [ReleaseSeries]) -> some View {
        if !list.isEmpty {
            Section {
                ForEach(list) { series in
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(series.name).foregroundStyle(theme.text)
                            Text(detail(series)).font(.subheadline).foregroundStyle(theme.secondary)
                        }
                        Spacer()
                        TrackButton(isOn: releases.isTracked(series.id)) { releases.toggle(series) }
                    }
                }
            } header: {
                Text(title)
            }
            .listRowBackground(theme.surface)
        }
    }

    private func detail(_ series: ReleaseSeries) -> String {
        guard series.kind == .manga else { return series.detail }
        let next = series.next.map { "\($0.number) on \($0.day.date.formatted(date: .abbreviated, time: .omitted))" } ?? "Nothing announced"
        return series.detail.isEmpty ? next : "\(series.detail) · \(next)"
    }

    private func search() async {
        let query = text.trimmingCharacters(in: .whitespaces)
        guard query.count > 1 else {
            manga = []; comics = []; searched = ""; problem = nil
            return
        }
        do {
            try await Task.sleep(nanoseconds: 500_000_000)      // wait for typing to pause
            let catalog = try await releases.store.manga()
            manga = await Task.detached { catalog.search(query) }.value
            problem = nil
        } catch is CancellationError {
            return
        } catch {
            problem = error.localizedDescription
        }
        do {
            let found = try await releases.store.search(comics: query)
            guard !Task.isCancelled else { return }
            comics = found
        } catch is CancellationError {
            return
        } catch {
            problem = error.localizedDescription
        }
        searched = query
    }
}

struct TrackedSheet: View {
    @EnvironmentObject private var releases: ReleaseModel
    @Environment(\.theme) private var theme
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                ForEach(releases.tracked.sorted { $0.name < $1.name }) { series in
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(series.name).foregroundStyle(theme.text)
                            Text(next(series)).font(.subheadline).foregroundStyle(theme.secondary)
                        }
                        Spacer()
                        TrackButton(isOn: true) { releases.toggle(series) }
                    }
                    .listRowBackground(theme.surface)
                }
            }
            .scrollContentBackground(.hidden)
            .background { Backdrop() }
            .overlay { if releases.tracked.isEmpty { Notice(title: "No tracked series", icon: "bell") } }
            .navigationTitle("Tracked series")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }

    private func next(_ series: ReleaseSeries) -> String {
        guard let next = releases.upcoming.first(where: { $0.seriesID == series.id && $0.day >= .today }) else { return "Nothing announced" }
        return "\(next.number) on \(next.day.date.formatted(date: .long, time: .omitted))"
    }
}

struct MetronSheet: View {
    @EnvironmentObject private var releases: ReleaseModel
    @Environment(\.dismiss) private var dismiss
    @State private var token = ""
    @State private var working = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if let site = URL(string: "https://metron.cloud") { Link("Open metron.cloud", destination: site) }
                    SecureField("API token", text: $token)
                } footer: {
                    Text("Metron is a free community comic database. Sign in there, open your account page, choose API Tokens and create one. It is shown only once, so copy it right away.")
                }
                Section {
                    Button(working ? "Connecting…" : "Connect", action: connect).disabled(working || token.isEmpty)
                    if let error { Text(error).foregroundStyle(.red) }
                }
            }
            .navigationTitle("Connect Metron")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
    }

    private func connect() {
        working = true
        error = nil
        Task {
            do {
                try await releases.connectMetron(token: token.trimmingCharacters(in: .whitespacesAndNewlines))
                dismiss()
            } catch {
                self.error = error.localizedDescription
            }
            working = false
        }
    }
}
