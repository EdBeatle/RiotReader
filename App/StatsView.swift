import SwiftUI

struct StatsView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var shelves: Shelves
    @Environment(\.theme) private var theme
    /// Everything Komga has as read, whether or not it has a date here.
    @State private var read: [Book] = []
    @State private var year = Day(Date()).year
    @State private var dating: Book?
    @State private var error: String?

    private var dated: [FinishedComic] { shelves.data.finished.values.sorted { ($1.day, $0.book.title) < ($0.day, $1.book.title) } }
    private var undated: [Book] { (localRead + read).filter { shelves.data.finished[$0.id] == nil } }
    private var localRead: [Book] {
        let here = model.comics.map(\.book) + model.cloudBooks, ids = Set(here.map(\.id))
        // Finished ones whose files are gone still count.
        let past = (shelves.data.past ?? [:]).values.filter { !ids.contains($0.id) }.sorted { $0.title < $1.title }
        return here.filter { $0.readProgress?.completed == true } + past
    }
    private var years: [Int] { Set(dated.map(\.day.year) + [Day(Date()).year]).sorted(by: >) }

    var body: some View {
        let stats = YearStats(year: year, finished: dated)
        List {
            Section {
                HStack(alignment: .top, spacing: 12) {
                    tile("\(stats.comics)", stats.comics == 1 ? "comic in \(String(year))" : "comics in \(String(year))")
                    tile("\(stats.pages)", "pages in \(String(year))")
                    tile("\(dated.count + undated.count)", "finished in total")
                }
                MonthChart(months: stats.months)
            } header: {
                Picker("Year", selection: $year) {
                    ForEach(years, id: \.self) { Text(String($0)).tag($0) }
                }
                .pickerStyle(.menu)
                .labelsHidden()
            }
            .listRowBackground(theme.surface)

            Section {
                ForEach(dated.filter { $0.day.year == year }) { comic in
                    row(comic.book, "Finished " + comic.day.date.formatted(date: .long, time: .omitted))
                }
                if stats.comics == 0 {
                    Text("Nothing dated \(String(year)) yet.").foregroundStyle(theme.secondary)
                }
            } header: {
                Text("Finished in \(String(year))")
            }
            .listRowBackground(theme.surface)

            if !undated.isEmpty {
                Section {
                    ForEach(undated) { row($0, "Add the date you finished it") }
                } header: {
                    Text("No date yet (\(undated.count))")
                } footer: {
                    Text("Marked as read. They count toward your total, and toward a year once you add a date.")
                }
                .listRowBackground(theme.surface)
            }
            if let error {
                Section { Text(error).foregroundStyle(theme.secondary) }.listRowBackground(theme.surface)
            }
        }
        .scrollContentBackground(.hidden)
        .navigationTitle("Stats")
        .sheet(item: $dating) { FinishDateSheet(book: $0) }
        .task(id: model.refresh) { await load() }
    }

    private func tile(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(.largeTitle.bold()).foregroundStyle(theme.text)
            Text(label).font(.subheadline).foregroundStyle(theme.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func row(_ book: Book, _ detail: String) -> some View {
        Button { dating = book } label: {
            ComicRow(cover: .book(id: book.id, version: book.lastModified), title: book.title,
                     detail: [book.seriesLine, detail].compactMap { $0 }.joined(separator: " · "))
        }
    }

    private func load() async {
        let offline = model.downloads.map(\.book).filter { $0.readProgress?.completed == true }
        guard let client = model.client else { return }
        do {
            var all: [Book] = []
            var number = 0
            while true {
                let page = try await client.books(filter: .read, sort: "readProgress.readDate,desc", page: number, size: 200)
                all += page.content
                if page.last ?? true || page.content.isEmpty { break }
                number += 1
            }
            read = all
            error = nil
        } catch is CancellationError {
        } catch {
            if read.isEmpty { read = offline }
            self.error = "Can't reach Komga, so comics without a date may be missing here."
        }
    }
}

struct MonthChart: View {
    let months: [Int]
    @Environment(\.theme) private var theme

    var body: some View {
        let tallest = max(1, months.max() ?? 1)
        HStack(alignment: .bottom, spacing: 8) {
            ForEach(Array(months.enumerated()), id: \.offset) { month, count in
                VStack(spacing: 4) {
                    Text(count > 0 ? "\(count)" : " ").font(.caption).foregroundStyle(theme.text)
                    RoundedRectangle(cornerRadius: 3)
                        .fill(count > 0 ? theme.progress : theme.secondary.opacity(0.25))
                        .frame(height: count > 0 ? max(6, 110 * CGFloat(count) / CGFloat(tallest)) : 3)
                    Text(Calendar.current.veryShortMonthSymbols[month]).font(.caption).foregroundStyle(theme.secondary)
                }
                .frame(maxWidth: .infinity)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(Calendar.current.monthSymbols[month]): \(count)")
            }
        }
        .frame(height: 160, alignment: .bottom)
    }
}

struct FinishDateSheet: View {
    let book: Book
    @EnvironmentObject private var shelves: Shelves
    @Environment(\.dismiss) private var dismiss
    @State private var date = Date()

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ComicRow(cover: .book(id: book.id, version: book.lastModified), title: book.title, detail: book.seriesLine ?? "")
                    DatePicker("Date finished", selection: $date, in: ...Date(), displayedComponents: .date)
                        .datePickerStyle(.graphical)
                }
                if shelves.finishDay(book.id) != nil {
                    Section {
                        Button("Remove date", role: .destructive) {
                            shelves.setFinished(book, on: nil)
                            dismiss()
                        }
                    }
                }
            }
            .navigationTitle("Date finished")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        shelves.setFinished(book, on: Day(date))
                        dismiss()
                    }
                }
            }
        }
        .onAppear { if let day = shelves.finishDay(book.id) { date = min(day.date, Date()) } }
    }
}
