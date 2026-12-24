import SwiftUI

/// Contenu de l'onglet « Découvrir », à poser dans la liste de LibraryView.
/// Rien ne part vers UG à l'affichage : choisir une puce ou toucher un bouton est le geste qui demande une page.
struct DiscoverView: View {
    @Environment(Library.self) private var library
    @Environment(UGLoader.self) private var loader
    @Environment(Discover.self) private var discover
    @Environment(MyPlaylists.self) private var myPlaylists
    private let open: (TabInfo) -> Void

    /// Le classement choisi, en JSON ; vide = « Pour toi ».
    @AppStorage("decouvrir.puce") private var savedChoice = Data()
    /// Ajoutés pendant cette visite : ils gardent leur place dans « Pour toi », avec la coche.
    @State private var added: Set<String> = []
    @State private var page: BrowserTarget?

    private static let home = URL(string: "https://www.ultimate-guitar.com/")!
    private static let french = Locale(identifier: "fr_FR")

    init(open: @escaping (TabInfo) -> Void) { self.open = open }

    private var chosen: Chart? { try? JSONDecoder().decode(Chart.self, from: savedChoice) }

    var body: some View {
        chips
        if let chart = chosen {
            chartRows(chart, LibraryIndex(library.songs))
        } else {
            forYouRows
        }
    }

    // MARK: Puces

    private var chips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                chipButton("Pour toi", isSelected: chosen == nil) { savedChoice = Data() }
                ForEach([Chart.topFrance, .topWorld], id: \.self) { chart in
                    chipButton(chart.title, isSelected: chosen == chart) { choose(chart) }
                }
                chartMenu("Par décennie", Chart.decades.map { .decade($0) })
                chartMenu("Par genre", Chart.genres.map { .genre($0.id, name: $0.name) })
            }
        }
        .listRowInsets(EdgeInsets())
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
    }

    /// La puce prend le nom de la décennie ou du genre choisi, comme dans la Bibliothèque.
    private func chartMenu(_ title: String, _ charts: [Chart]) -> some View {
        let selected = charts.first { $0 == chosen }
        return Menu {
            ForEach(charts, id: \.self) { chart in
                Button(chart.title) { choose(chart) }
            }
        } label: {
            chip(selected?.title ?? title, isSelected: selected != nil)
        }
        .accessibilityLabel(selected.map { "\(title) : \($0.title)" } ?? title)
        .accessibilityAddTraits(selected != nil ? .isSelected : [])
    }

    private func choose(_ chart: Chart) {
        savedChoice = (try? JSONEncoder().encode(chart)) ?? Data()
        load(chart)
    }

    private func load(_ chart: Chart, force: Bool = false) {
        Task { await discover.load(chart, loader: loader, force: force) }
    }

    private func chipButton(_ title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) { chip(title, isSelected: isSelected) }
            .buttonStyle(.plain)
            .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func chip(_ title: String, isSelected: Bool) -> some View {
        Text(title)
            .font(.subheadline.weight(.semibold))
            .lineLimit(1)
            .padding(.horizontal, 18)
            .frame(minHeight: 44)
            .background(isSelected ? Color.white : Palette.panel, in: .capsule)
            .foregroundStyle(isSelected ? Palette.background : Color.white)
            .contentShape(.capsule)
    }

    // MARK: Pour toi

    @ViewBuilder
    private var forYouRows: some View {
        let picks = discover.picks(library: library, keeping: added)
        let canFindMore = discover.canFindMore(library: library)
        Group {
            Text("Pour toi").font(.title2.weight(.heavy))
            if picks.isEmpty {
                Text("Cette liste se remplit quand tu ouvres des tabs : chacune amène des morceaux proches que tu n'as pas encore.")
                    .foregroundStyle(.secondary)
            }
        }
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
        if let progress = discover.progress {
            Section {
                VStack(alignment: .leading, spacing: 10) {
                    Text("\(progress.done) sur \(progress.total)").font(.headline).monospacedDigit()
                    ProgressView(value: Double(progress.done), total: Double(progress.total))
                    Text("Un morceau à la fois, d'après ceux que tu joues le plus").font(.subheadline).foregroundStyle(.secondary)
                    wideButton("Annuler", "xmark") { discover.cancelSearch() }
                }
                .padding(.vertical, 6)
            }
        } else if let failure = discover.searchFailure {
            Section { issueRow(failure.error, page: failure.page) { findMore() } }
        } else if canFindMore, picks.isEmpty {
            Section {
                wideButton("Trouver des morceaux", "sparkle.magnifyingglass", primary: true) { findMore() }.padding(.vertical, 6)
            }
        } else if canFindMore {
            Section {
                Button { findMore() } label: { actionLabel("Trouver d'autres morceaux", "sparkle.magnifyingglass") }
                    .buttonStyle(.plain)
            }
        }
        if !picks.isEmpty {
            Section {
                ForEach(picks) { pick in
                    row(pick.tab, note: pick.because.map { "Proche de \($0)" }, saved: pick.owned)
                }
            }
        }
    }

    private func findMore() {
        Task { await discover.findMore(library: library, loader: loader) }
    }

    // MARK: Classements

    @ViewBuilder
    private func chartRows(_ chart: Chart, _ index: LibraryIndex) -> some View {
        let saved = discover.savedChart(chart)
        let state = discover.state(of: chart)
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                Text(chart.title).font(.title2.weight(.heavy))
                if let saved {
                    Text(Self.updated(saved.date)).font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            if saved != nil {
                if state == .loading {
                    ProgressView().frame(width: 52, height: 52)
                } else {
                    Button { load(chart, force: true) } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.title3)
                            .foregroundStyle(Palette.chord)
                            .frame(width: 52, height: 52)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Actualiser le classement")
                }
            }
        }
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
        if case .failed(let error) = state {
            Section { issueRow(error, page: Self.home) { load(chart, force: true) } }
        }
        if let saved {
            Section { playlistRow(chart, saved, index) }
            Section {
                ForEach(Array(saved.tabs.enumerated()), id: \.element.url) { place, tab in
                    row(tab, rank: place + 1, saved: index.song(for: tab))
                }
            }
        } else if state == .loading {
            Section { HStack { ProgressView(); Text("Chargement du classement…").foregroundStyle(.secondary) } }
        } else if state == nil {
            Section {
                wideButton("Afficher le classement", "list.number", primary: true) { load(chart) }.padding(.vertical, 6)
            }
        }
    }

    /// Titres et liens seulement : les paroles se chargent ensuite morceau par morceau, comme partout.
    @ViewBuilder
    private func playlistRow(_ chart: Chart, _ saved: Discover.SavedChart, _ index: LibraryIndex) -> some View {
        let name = "\(chart.title) · " + saved.date.formatted(.dateTime.day().month(.abbreviated).locale(Self.french))
        let missing = saved.tabs.filter { index.song(for: $0) == nil }
        if myPlaylists.lists.contains(where: { $0.name == name }) {
            actionLabel("Enregistrée dans tes playlists", "checkmark")
        } else {
            Button { discover.isConfirmingPlaylist = true } label: { actionLabel("Enregistrer comme playlist", "text.badge.plus") }
                .buttonStyle(.plain)
                .alert("Enregistrer « \(name) » ?", isPresented: Binding(get: { discover.isConfirmingPlaylist }, set: { discover.isConfirmingPlaylist = $0 })) {
                    Button("Enregistrer") { savePlaylist(name, saved.tabs, index) }
                    Button("Annuler", role: .cancel) {}
                } message: {
                    Text(missing.isEmpty
                         ? "\(saved.tabs.count) morceaux, tous déjà dans ta bibliothèque."
                         : "\(saved.tabs.count) morceaux, dont \(missing.count) à ajouter à ta bibliothèque : titres et liens seulement, marqués « À charger ».")
                }
        }
    }

    private func savePlaylist(_ name: String, _ tabs: [TabInfo], _ index: LibraryIndex) {
        library.addList(tabs.filter { index.song(for: $0) == nil }.map(Self.link))
        // La version déjà dans la bibliothèque plutôt qu'une seconde, et chaque morceau une fois : toggle retirerait un doublon.
        var seen = Set<String>()
        let urls = tabs.map { index.song(for: $0)?.url ?? $0.url }.filter { seen.insert(LibraryIndex.number($0)).inserted }
        // shortcut: MyPlaylists réécrit son fichier à chaque morceau (100 fois au plus) ; ajouter en lot si l'enregistrement se sent.
        let list = myPlaylists.create(name: name, with: urls.first)
        urls.dropFirst().forEach { myPlaylists.toggle($0, in: list.id) }
    }

    private static func link(_ tab: TabInfo) -> ImportedLink {
        ImportedLink(url: tab.url, title: tab.title, artist: tab.artist)
    }

    private static func updated(_ date: Date) -> String {
        let time = date.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits).locale(french))
        if Calendar.current.isDateInToday(date) { return "Mis à jour aujourd'hui \(time)" }
        if Calendar.current.isDateInYesterday(date) { return "Mis à jour hier \(time)" }
        return "Mis à jour le \(date.formatted(.dateTime.day().month(.abbreviated).locale(french))) \(time)"
    }

    // MARK: Lignes

    /// Toucher ouvre le morceau ; à droite, l'ajouter sans l'ouvrir, puis la coche.
    private func row(_ tab: TabInfo, rank: Int? = nil, note: String? = nil, saved: Song?) -> some View {
        HStack(spacing: 0) {
            Button {
                // Une autre version est déjà dans la bibliothèque : on ouvre celle-là, avec ses réglages.
                // Ouvert par erreur, il reste dans la liste, coché, au retour.
                if saved == nil { added.insert(LibraryIndex.key(tab)) }
                open(saved.map { TabInfo($0) } ?? tab)
            } label: {
                HStack(spacing: 12) {
                    if let rank {
                        Text("\(rank)").font(.headline).monospacedDigit().foregroundStyle(.secondary)
                            .frame(minWidth: 32, alignment: .trailing)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(tab.title).font(.headline)
                        if !tab.artist.isEmpty {
                            Text(tab.artist).font(.subheadline).foregroundStyle(.secondary)
                        }
                        if let note { Text(note).font(.footnote).foregroundStyle(.secondary) }
                        if saved != nil {
                            Text("Dans ta bibliothèque").font(.footnote.weight(.semibold)).foregroundStyle(Palette.section)
                        }
                    }
                    Spacer(minLength: 8)
                }
                .frame(minHeight: 52)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            if saved != nil {
                Image(systemName: "checkmark")
                    .font(.title3.bold())
                    .foregroundStyle(Palette.chord)
                    .frame(width: 52, height: 52)
                    // Déjà dit par « Dans ta bibliothèque ».
                    .accessibilityHidden(true)
            } else {
                Button {
                    added.insert(LibraryIndex.key(tab))
                    library.addList([Self.link(tab)])
                } label: {
                    Image(systemName: "plus")
                        .font(.title3)
                        .foregroundStyle(Palette.chord)
                        .frame(width: 52, height: 52)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Ajouter à la bibliothèque : \(tab.title)")
            }
        }
    }

    /// Dans la liste, jamais par-dessus : le reste de l'écran marche toujours.
    private func issueRow(_ error: LoadError, page address: URL?, retry: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(Self.message(for: error)).font(.headline)
            if error == .needsBrowser, let address {
                wideButton("Ouvrir la page", "safari", primary: true) { page = BrowserTarget(url: address) }
            }
            wideButton("Réessayer", "arrow.clockwise", primary: error != .needsBrowser, action: retry)
        }
        .padding(.vertical, 6)
        .sheet(item: $page) { target in
            BrowserView(start: target.url).presentationSizing(.page)
                .onAppear { discover.isPageOpen = true }
                .onDisappear { discover.isPageOpen = false }
        }
    }

    private static func message(for error: LoadError) -> String {
        switch error {
        case .needsBrowser: "Ultimate Guitar demande une vérification. Ouvre la page, puis réessaie."
        case .timedOut: "Ultimate Guitar met trop de temps à répondre."
        case .failed, .noText: "Rien reçu d'Ultimate Guitar. Vérifie le réseau."
        }
    }

    private func actionLabel(_ title: String, _ icon: String) -> some View {
        Label(title, systemImage: icon)
            .font(.headline)
            .foregroundStyle(Palette.chord)
            .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
            .contentShape(.rect)
    }

    private func wideButton(_ title: String, _ icon: String, primary: Bool = false,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.headline)
                .padding(.horizontal, 8)
                .frame(maxWidth: .infinity, minHeight: 52)
                .background(primary ? Palette.button : Palette.background, in: .rect(cornerRadius: 12))
                .foregroundStyle(primary ? Color.black : Color.white)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}
