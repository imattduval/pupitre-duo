import SwiftUI

struct LibraryView: View {
    @Environment(Library.self) private var library
    @Environment(WorkList.self) private var workList
    @Environment(Concerts.self) private var concerts
    @Environment(OfflineLoader.self) private var offline
    /// Les morceaux étoilés (« Mes favoris ») ; `favorites` plus bas, ce sont les playlists favorites.
    @Environment(Favorites.self) private var favoriteSongs
    @Environment(PlayTransitions.self) private var transitions
    @Environment(Moods.self) private var moods
    @Environment(Backup.self) private var backup
    @Environment(BackupSheet.self) private var backupSheet
    @State private var loader = UGLoader()
    @State private var query = ""
    @State private var results: [SearchResult] = []
    @State private var searched = false
    @State private var isSearching = false
    @State private var playing: Song?
    @State private var browsing: BrowserTarget?
    @State private var loadingURL: String?
    @State private var message: String?

    @State private var playlist: Playlist?
    @State private var activeLetter: String?
    @State private var searchOrigin: Song?
    @State private var resumesPlayer = false
    @State private var isClosedScreen = false
    @State private var areFavoritesOpen = false
    @State private var isChoosingPlaylist = false
    @State private var isSearchPresented = false
    @State private var isManagingConcerts = false
    @State private var opensBackup = false
    @State private var pendingSong: Song?
    @State private var hasShownBlockedPage = false
    /// Recalculées seulement quand les concerts ou la bibliothèque changent : relier liens et morceaux coûte cher.
    @State private var concertPlaylists: [Playlist] = []
    @FocusState private var isSearchFocused: Bool
    @AppStorage("playlist.ouverte") private var savedPlaylist = ""
    @AppStorage("playlists.favorites") private var savedFavorites = ""

    private var isHistory: Bool { playlist?.isHistory == true }
    private var isMostPlayed: Bool { playlist?.name == Library.mostPlayedName }
    /// L'historique, « À travailler » et « Mes favoris » se relisent à chaque fois : ils changent pendant qu'on joue.
    private var current: Playlist? {
        if isHistory { return library.history }
        if isMostPlayed { return library.mostPlayed }
        if playlist?.name == WorkList.name { return workList.playlist(in: library) }
        if playlist?.name == Favorites.name { return favoriteSongs.playlist(in: library) }
        return playlist
    }
    private var scope: [Song] { library.songs(in: current) }

    private var filtered: [Song] {
        guard !query.isEmpty else { return scope }
        // Une recherche couvre toute la bibliothèque, pas seulement la playlist ouverte.
        return library.songs.filter { ($0.title + " " + $0.artist).localizedStandardContains(query) }
    }

    /// Les listes sont triées par titre, sauf celles qui ont leur ordre : historique, plus joués, concerts.
    private var isAlphabetical: Bool { !(current?.keepsOrder ?? false) }

    /// Cachées pendant la recherche : le champ du haut les décalerait, et on tape plutôt qu'on saute à une lettre.
    private var showsAlphabet: Bool { query.isEmpty && !isSearchPresented && !filtered.isEmpty && isAlphabetical }

    /// Recherche ouverte : une liste neuve à chaque frappe et à chaque résultat UG, donc toujours lue depuis le haut.
    /// Champ encore vide : même liste, pour qu'ouvrir puis annuler la recherche garde la position.
    private var listID: String {
        let name = current?.name ?? ""
        return isSearchPresented && !query.isEmpty ? "\(name)|recherche|\(query)|\(isSearching)" : name
    }

    private var allPlaylists: [Playlist] {
        [library.history, library.mostPlayed, workList.playlist(in: library), favoriteSongs.playlist(in: library)] + concertPlaylists
            + library.playlists + library.decadePlaylists + library.languagePlaylists
    }

    /// Jamais toute la bibliothèque d'un coup : seulement les listes faites à la main.
    private var canLoadOffline: Bool {
        guard let name = current?.name else { return false }
        return name == WorkList.name || name == Favorites.name || name.hasPrefix(Concerts.prefix) || library.playlists.contains { $0.name == name }
    }

    private var letterGroups: [(letter: String, songs: [Song])] {
        let groups = Dictionary(grouping: scope, by: \.initial)
        return Self.letters.compactMap { letter in groups[letter].map { (letter, $0) } }
    }

    private var countLabel: String {
        let ready = scope.filter(\.isReady).count
        return ready == scope.count ? "\(scope.count) morceaux" : "\(ready) sur \(scope.count) prêts"
    }

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
            List {
                if query.isEmpty, !library.songs.isEmpty {
                    favoritesSection
                }
                if query.isEmpty {
                    offlineSection
                }
                if !filtered.isEmpty {
                    if query.isEmpty, isAlphabetical {
                        Text(countLabel)
                            .font(.subheadline).foregroundStyle(.secondary)
                            .listRowBackground(Color.clear)
                        ForEach(letterGroups, id: \.letter) { group in
                            // Une vraie ligne, pas un titre de section : un saut la place sous la barre du haut.
                            Section {
                                Text(group.letter)
                                    .font(.title2.bold())
                                    .foregroundStyle(Palette.chord)
                                    .listRowBackground(Color.clear)
                                    .listRowSeparator(.hidden)
                                    .id("lettre-" + group.letter)
                            }
                            .listSectionSpacing(0)
                            Section {
                                ForEach(group.songs) { row($0) }
                                    .onDelete { offsets in deleteRows(offsets.map { group.songs[$0] }) }
                            }
                            .listSectionSpacing(14)
                        }
                    } else if query.isEmpty, isMostPlayed {
                        // Déjà triés du plus joué au moins joué : on coupe la liste par paliers.
                        Text(countLabel)
                            .font(.subheadline).foregroundStyle(.secondary)
                            .listRowBackground(Color.clear)
                        ForEach(Self.playTiers, id: \.title) { tier in
                            let songs = filtered.filter { tier.range.contains(library.playCounts[$0.url] ?? 0) }
                            if !songs.isEmpty {
                                Section(tier.title) {
                                    ForEach(songs) { row($0) }
                                        .onDelete { offsets in deleteRows(offsets.map { songs[$0] }) }
                                }
                            }
                        }
                    } else if query.isEmpty, isHistory {
                        // Les morceaux ouverts avant que l'app note les dates n'ont pas de place dans l'ordre : à part.
                        let undated = filtered.filter { library.playedAt[$0.url] == nil }
                        Text(countLabel)
                            .font(.subheadline).foregroundStyle(.secondary)
                            .listRowBackground(Color.clear)
                        // Une section par jour, dans l'ordre déjà trié du plus récent au plus ancien.
                        ForEach(historyDays, id: \.day) { group in
                            Section {
                                ForEach(group.songs) { row($0) }
                                    .onDelete { offsets in deleteRows(offsets.map { group.songs[$0] }) }
                            } header: {
                                Text(Self.dayTitle(group.day))
                                    .font(.headline).foregroundStyle(Palette.chord)
                                    .textCase(nil)
                            }
                        }
                        if !undated.isEmpty {
                            Section("Sans date (ouverts avant le suivi)") {
                                ForEach(undated) { row($0) }
                                    .onDelete { offsets in deleteRows(offsets.map { undated[$0] }) }
                            }
                        }
                    } else {
                        Section(countLabel) {
                            ForEach(filtered) { row($0) }
                                .onDelete { offsets in deleteRows(offsets.map { filtered[$0] }) }
                        }
                    }
                }
                if isSearching {
                    Section("Ultimate Guitar") {
                        HStack { ProgressView(); Text("Recherche…").foregroundStyle(.secondary) }
                    }
                } else if searched {
                    Section("Ultimate Guitar") {
                        if results.isEmpty {
                            Text("Aucun morceau en accords trouvé.").foregroundStyle(.secondary)
                        }
                        ForEach(results) { resultRow($0) }
                    }
                }
            }
            // Nouvelle playlist ou nouvelle recherche : liste reconstruite d'un coup, plus rapide que comparer 995 lignes une à une,
            // et elle repart d'en haut au lieu de garder la position d'avant (résultats vus à partir du milieu).
            .id(listID)
            // Les dernières lignes remontent au-dessus du gros bouton « Rechercher ».
            .contentMargins(.bottom, isSearchPresented ? 0 : 84, for: .scrollContent)
            // Largeur fixe : la liste ne bouge pas quand les lettres s'effacent.
            .padding(.trailing, 46)
            .overlay(alignment: .trailing) {
                alphabetBar(proxy)
                    .opacity(showsAlphabet ? 1 : 0)
                    .allowsHitTesting(showsAlphabet)
                    // Le clavier passe par-dessus : les lettres gardent leur taille et leur place.
                    .ignoresSafeArea(.keyboard)
            }
            }
            // Champ en haut, seulement pendant la recherche : rien à toucher près de la barre d'accueil (Siri).
            .safeAreaInset(edge: .top, spacing: 0) {
                if isSearchPresented { searchField }
            }
            .overlay {
                if isMostPlayed, scope.isEmpty, query.isEmpty {
                    ContentUnavailableView("Rien de compté pour l'instant",
                                           systemImage: "chart.bar",
                                           description: Text("Les écoutes sont comptées depuis cette version : un morceau compte quand il reste ouvert plus de 10 secondes."))
                } else if isHistory, scope.isEmpty, query.isEmpty {
                    ContentUnavailableView("Aucun morceau joué",
                                           systemImage: "clock",
                                           description: Text("Les morceaux ouverts s'ajoutent ici, du plus récent au plus ancien."))
                } else if current?.name == WorkList.name, scope.isEmpty, query.isEmpty {
                    ContentUnavailableView("Rien à travailler",
                                           systemImage: WorkList.icon,
                                           description: Text("Dans le lecteur, touche le drapeau d'un morceau pour le retrouver ici."))
                } else if current?.name == Favorites.name, scope.isEmpty, query.isEmpty {
                    ContentUnavailableView("Aucun favori",
                                           systemImage: Favorites.icon,
                                           description: Text("Dans le lecteur, touche l'étoile d'un morceau pour le retrouver ici."))
                } else if library.songs.isEmpty && !searched && !isSearching {
                    ContentUnavailableView("Cherche un morceau",
                                           systemImage: "music.note.list",
                                           description: Text("Touche « Rechercher » en bas, écris un titre ou un artiste, puis valide."))
                }
            }
            // Champ vidé puis clavier fermé (touche Rechercher) : retour à la liste, comme « Annuler ».
            // Pas pendant le chargement d'un morceau touché : c'est lui qui a fermé le clavier.
            .onChange(of: isSearchFocused) { wasFocused, isFocused in
                if wasFocused, !isFocused, query.isEmpty, isSearchPresented, loadingURL == nil { closeSearch() }
            }
            .task(id: query) {
                // Cherche seul dès que la frappe s'arrête.
                guard query.count >= 3 else {
                    results = []
                    searched = false
                    isSearching = false
                    return
                }
                try? await Task.sleep(for: .seconds(0.7))
                if !Task.isCancelled { await search() }
            }
            .navigationTitle(playlist?.name ?? "Toutes les tabs")
            // Titre fixe : la colonne de lettres ne bouge pas pendant le défilement.
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button("Playlists", systemImage: "music.note.list") { isChoosingPlaylist = true }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button("Ultimate Guitar", systemImage: "globe") {
                        browsing = BrowserTarget(url: Self.home)
                    }
                }
            }
            // Empilés pour ne jamais se recouvrir : message, retour à la tab, puis le gros bouton tout en bas.
            .overlay(alignment: .bottom) {
                VStack(spacing: 12) {
                    if let message {
                        Text(message)
                            .padding(.horizontal, 14).padding(.vertical, 10)
                            .background(.black, in: .rect(cornerRadius: 12))
                    }
                    if searchOrigin != nil, query.isEmpty {
                        Button(action: returnToSong) {
                            Label("Annuler – revenir à la tab", systemImage: "arrow.uturn.backward")
                                .font(.headline)
                                .padding(.horizontal, 20)
                                .frame(minHeight: 52)
                                .background(Palette.button, in: .capsule)
                                .foregroundStyle(.black)
                                .contentShape(.capsule)
                        }
                        .transition(.opacity)
                        .task {
                            try? await Task.sleep(for: .seconds(5))
                            if !Task.isCancelled {
                                withAnimation(.easeOut(duration: 0.8)) { searchOrigin = nil }
                            }
                        }
                    }
                    if !isSearchPresented { searchButton }
                }
                // Au-dessus de la barre d'accueil, jamais au ras du bord.
                .padding(.bottom, 12)
                // Fondu aussi quand la frappe commence ; limité à ces boutons pour ne pas fondre la liste reconstruite.
                .animation(.easeOut(duration: 0.3), value: query.isEmpty)
            }
        }
        .environment(loader)
        // L'écran fermé fait 466 points sur son petit côté, l'écran ouvert plus de 620.
        // Mesuré sans le clavier : l'ouvrir ne doit pas faire croire à l'écran fermé.
        .background {
            Color.clear
                .onGeometryChange(for: Bool.self) { min($0.size.width, $0.size.height) < 560 } action: { closed in
                    #if DEBUG
                    if ProcessInfo.processInfo.arguments.contains("-ferme") { isClosedScreen = true; return }
                    #endif
                    isClosedScreen = closed
                }
                .ignoresSafeArea(.keyboard)
        }
        // Le morceau d'un concert s'ouvre une fois les feuilles refermées : deux présentations à la fois échouent.
        .sheet(isPresented: $isChoosingPlaylist, onDismiss: {
            if opensBackup {
                opensBackup = false
                backupSheet.isShown = true
            } else if let song = pendingSong { pendingSong = nil; play(song) } else { openBlockedPage() }
        }) { stores(playlistChooser) }
        .task {
            // Rouvre la dernière playlist utilisée.
            refreshConcerts()
            playlist = allPlaylists.first { $0.name == savedPlaylist }
        }
        .onChange(of: concerts.all) { old, _ in refreshConcerts(previous: old) }
        .onChange(of: library.songs.count) { refreshConcerts() }
        .task(id: offline.state) {
            if offline.state != .blocked { hasShownBlockedPage = false }
            switch offline.state {
            case .blocked:
                show("Ultimate Guitar ne répond plus ou demande une vérification.")
                openBlockedPage()
            case .finished where offline.failed == 0:
                // Des morceaux non chargés : le bandeau reste, avec Réessayer.
                try? await Task.sleep(for: .seconds(5))
                if !Task.isCancelled { offline.stop() }
            default:
                break
            }
        }
        #if DEBUG
        // Test sur appareil : ouvre un morceau déjà chargé (devicectl ne peut pas toucher l'écran).
        .task {
            let arguments = ProcessInfo.processInfo.arguments
            if let index = arguments.firstIndex(of: "-ouvrir"), index + 1 < arguments.count {
                playing = library.ready.first { $0.title.localizedCaseInsensitiveContains(arguments[index + 1]) }
            }
            if let index = arguments.firstIndex(of: "-favoris"), index + 1 < arguments.count {
                savedFavorites = arguments[index + 1].replacingOccurrences(of: ",", with: "\n")
            }
            if arguments.contains("-boutonRecherche") {
                try? await Task.sleep(for: .seconds(2))
                openSearch()
            }
            if let index = arguments.firstIndex(of: "-chercher"), index + 1 < arguments.count {
                isSearchPresented = true
                query = arguments[index + 1]
            }
        }
        #endif
        // Un morceau ouvert depuis la recherche : au retour, la barre est vide et refermée.
        .onChange(of: playing?.id) { _, id in
            guard id != nil, !query.isEmpty || isSearchPresented else { return }
            query = ""
            results = []
            searched = false
            isSearchPresented = false
        }
        .fullScreenCover(item: $playing, onDismiss: { resumesPlayer = false; openBlockedPage() }) { song in
            stores(PlayerView(song: song, playlist: current, resume: resumesPlayer, onSearch: { openSearch(from: $0) }))
        }
        .sheet(item: $browsing) { target in
            stores(BrowserView(start: target.url))
        }
    }

    /// Une fois par arrêt, dès que rien n'est ouvert par-dessus : aussi à la fermeture du lecteur ou des playlists.
    private func openBlockedPage() {
        guard offline.state == .blocked, !hasShownBlockedPage, playing == nil, !isChoosingPlaylist, browsing == nil,
              let url = offline.blockedURL else { return }
        hasShownBlockedPage = true
        browsing = BrowserTarget(url: url)
    }

    /// Le lecteur et les feuilles sont présentés hors de la pile : on leur repasse ce qu'elle partage.
    private func stores(_ view: some View) -> some View {
        view.environment(loader).environment(workList).environment(concerts).environment(offline)
            .environment(favoriteSongs).environment(transitions).environment(moods).environment(backup)
    }

    /// Concert renommé, supprimé ou réordonné : la playlist ouverte et les favoris suivent.
    private func refreshConcerts(previous: [Concert]? = nil) {
        concertPlaylists = concerts.all.map { concerts.playlist($0, in: library) }
        for concert in previous ?? concerts.all {
            let oldName = Concerts.prefix + concert.name
            let newName = concerts.all.first { $0.id == concert.id }.map { Concerts.prefix + $0.name }
            if newName != oldName, favoriteNames.contains(oldName) {
                savedFavorites = favoriteNames.compactMap { $0 == oldName ? newName : $0 }.joined(separator: "\n")
            }
            if playlist?.name == oldName {
                playlist = concertPlaylists.first { $0.name == newName }
                savedPlaylist = playlist?.name ?? ""
            }
        }
    }

    /// Dans un concert, « À travailler » ou « Mes favoris », balayer retire le morceau de la liste, pas de la bibliothèque.
    private func deleteRows(_ removed: [Song]) {
        let name = query.isEmpty ? current?.name : nil
        if let name, let concert = concerts.concert(forPlaylistName: name) {
            let urls = Set(removed.map(\.url))
            // Les positions comptent dans concert.urls, qui peut garder des liens sans morceau.
            let offsets = concert.urls.indices.filter { index in
                library.song(matching: concert.urls[index]).map { urls.contains($0.url) } ?? false
            }
            concerts.remove(at: IndexSet(offsets), from: concert.id)
        } else if name == WorkList.name {
            removed.forEach { workList.remove($0.url) }
        } else if name == Favorites.name {
            removed.forEach { favoriteSongs.remove($0.url) }
        } else {
            removed.forEach(library.remove)
        }
    }

    private func startConcert(_ concert: Concert) {
        let item = concerts.playlist(concert, in: library)
        pendingSong = library.songs(in: item).first
        isManagingConcerts = false
        select(item)
    }

    private func play(_ song: Song) {
        if song.isReady {
            playing = song
        } else {
            Task { await open(url: song.url) }
        }
    }

    private var favoriteNames: [String] {
        savedFavorites.split(separator: "\n").map(String.init)
    }

    private var favorites: [Playlist] {
        favoriteNames.compactMap { name in allPlaylists.first { $0.name == name } }
    }

    private func toggleFavorite(_ name: String) {
        var names = favoriteNames
        if let index = names.firstIndex(of: name) { names.remove(at: index) } else { names.append(name) }
        savedFavorites = names.joined(separator: "\n")
    }

    /// Grosses tuiles en haut de l'accueil pour passer d'une playlist favorite à l'autre.
    private var favoritesSection: some View {
        // « À travailler » et « Mes favoris » ont toujours leur tuile : elles ne doivent pas apparaître deux fois.
        let work = workList.playlist(in: library)
        let starred = favoriteSongs.playlist(in: library)
        let isWorkSelected = playlist?.name == WorkList.name
        let isStarredSelected = playlist?.name == Favorites.name
        let others = favorites.filter { $0.name != WorkList.name && $0.name != Favorites.name }
        return Section {
            if isClosedScreen && !areFavoritesOpen {
                // Écran fermé : une seule tuile, les favoris se déplient quand on la touche.
                HStack(spacing: 8) {
                    Button {
                        areFavoritesOpen = true
                    } label: {
                        HStack {
                            Text(playlist?.name ?? "Toutes les tabs").font(.title3.bold()).lineLimit(1)
                            Spacer()
                            Text("\(scope.count)").monospacedDigit().opacity(0.7)
                            Image(systemName: "chevron.down").font(.headline)
                        }
                        .padding(.horizontal, 14)
                        .frame(maxWidth: .infinity, minHeight: 60)
                        .background(Palette.button, in: .rect(cornerRadius: 14))
                        .foregroundStyle(.black)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    closedSquare(WorkList.name, icon: WorkList.icon, isSelected: isWorkSelected) { select(work) }
                    closedSquare(Favorites.name, icon: Favorites.icon, isSelected: isStarredSelected) { select(starred) }
                }
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 180), spacing: 8)], spacing: 8) {
                    favoriteTile("Toutes les tabs", count: library.songs.count, isSelected: playlist == nil) { select(nil) }
                    favoriteTile(WorkList.name, icon: WorkList.icon, count: work.ids.count, isSelected: isWorkSelected) { select(work) }
                    favoriteTile(Favorites.name, icon: Favorites.icon, count: starred.ids.count, isSelected: isStarredSelected) { select(starred) }
                    ForEach(others) { item in
                        favoriteTile(item.name, count: item.ids.count, isSelected: playlist?.name == item.name) { select(item) }
                    }
                }
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
                if others.isEmpty {
                    Button {
                        isChoosingPlaylist = true
                    } label: {
                        Label("Choisir mes playlists favorites", systemImage: "star")
                            .font(.headline)
                            .frame(maxWidth: .infinity, minHeight: 60)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Palette.chord)
                }
            }
        }
    }

    /// Carré de 60 points à côté de la tuile repliée de l'écran fermé.
    private func closedSquare(_ name: String, icon: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: isSelected ? icon + ".fill" : icon)
                .font(.title2.bold())
                .frame(width: 60, height: 60)
                .background(isSelected ? Palette.button : Palette.panel, in: .rect(cornerRadius: 14))
                .foregroundStyle(isSelected ? Color.black : Palette.chord)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(name)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func favoriteTile(_ name: String, icon: String? = nil, count: Int, isSelected: Bool,
                              action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    if let icon { Image(systemName: icon).font(.headline) }
                    Text(name).font(.title3.bold()).lineLimit(2).minimumScaleFactor(0.7)
                }
                Text("\(count)").font(.subheadline).monospacedDigit().opacity(0.7)
            }
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity, minHeight: 76, alignment: .leading)
            .background(isSelected ? Palette.button : Palette.panel, in: .rect(cornerRadius: 14))
            .foregroundStyle(isSelected ? Color.black : Color.white)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    private static let letters = (65...90).map { String(UnicodeScalar($0)) } + ["#"]
    /// Morceaux datés de l'historique, regroupés par jour sans changer leur ordre.
    private var historyDays: [(day: Date, songs: [Song])] {
        var groups: [(day: Date, songs: [Song])] = []
        for song in filtered {
            guard let date = library.playedAt[song.url] else { continue }
            let day = Calendar.current.startOfDay(for: date)
            if groups.last?.day == day { groups[groups.count - 1].songs.append(song) } else { groups.append((day, [song])) }
        }
        return groups
    }

    private static func dayTitle(_ day: Date) -> String {
        if Calendar.current.isDateInToday(day) { return "Aujourd'hui" }
        if Calendar.current.isDateInYesterday(day) { return "Hier" }
        return day.formatted(.dateTime.weekday(.wide).day().month(.wide)).capitalized(with: Locale(identifier: "fr_FR"))
    }

    private static let playTiers: [(title: String, range: ClosedRange<Int>)] = [
        ("Plus de 100 fois", 100...Int.max),
        ("Plus de 50 fois", 50...99),
        ("Plus de 10 fois", 10...49),
        ("Moins de 10 fois", 0...9),
    ]

    /// Grosses lettres à droite : toucher ou glisser le doigt va au premier titre de la lettre.
    private func alphabetBar(_ proxy: ScrollViewProxy) -> some View {
        let present = Set(scope.map(\.initial))
        return GeometryReader { geometry in
            VStack(spacing: 0) {
                ForEach(Self.letters, id: \.self) { letter in
                    Text(letter)
                        .font(.system(size: min(26, geometry.size.height / 27 * 0.95), weight: .heavy))
                        .minimumScaleFactor(0.5)
                        .foregroundStyle(present.contains(letter) ? Palette.chord : Color.secondary.opacity(0.35))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .contentShape(.rect)
            .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                let index = Int(value.location.y / geometry.size.height * CGFloat(Self.letters.count))
                let letter = Self.letters[min(Self.letters.count - 1, max(0, index))]
                guard letter != activeLetter else { return }
                activeLetter = letter
                if scope.contains(where: { $0.initial == letter }) {
                    proxy.scrollTo("lettre-" + letter, anchor: .top)
                    // Après un grand saut, la position n'est juste qu'une fois les lignes mesurées.
                    Task {
                        try? await Task.sleep(for: .milliseconds(80))
                        proxy.scrollTo("lettre-" + letter, anchor: .top)
                    }
                    UISelectionFeedbackGenerator().selectionChanged()
                }
            }.onEnded { _ in activeLetter = nil })
        }
        .frame(width: 46)
        .padding(.bottom, 56)
        .accessibilityHidden(true)
    }

    private func openSearch(from song: Song? = nil) {
        let fromPlayer = playing != nil
        playing = nil
        searchOrigin = song
        query = ""
        isSearchPresented = true
        Task {
            // Le clavier ne s'ouvre qu'une fois le lecteur refermé ; depuis la liste, dès que le champ est posé.
            try? await Task.sleep(for: .seconds(fromPlayer ? 0.6 : 0.1))
            isSearchFocused = true
        }
    }

    private func closeSearch() {
        query = ""
        isSearchFocused = false
        isSearchPresented = false
    }

    /// Gros bouton jaune en bas, toujours là hors recherche : la petite barre système se ratait.
    private var searchButton: some View {
        Button { openSearch() } label: {
            Label("Rechercher", systemImage: "magnifyingglass")
                .font(.title3.bold())
                .frame(maxWidth: .infinity, minHeight: 64)
                .background(Palette.button, in: .capsule)
                .foregroundStyle(.black)
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        // Deux tiers de l'écran, centré : loin de la colonne de lettres à droite.
        .containerRelativeFrame(.horizontal) { width, _ in width * 2 / 3 }
    }

    /// Le champ de recherche, posé sous la barre du haut pendant la recherche.
    private var searchField: some View {
        HStack(spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Titre ou artiste", text: $query)
                    .focused($isSearchFocused)
                    .submitLabel(.search)
                    .textInputAutocapitalization(.never)
                    .onSubmit { Task { await search() } }
                if !query.isEmpty {
                    Button { query = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                            .frame(width: 40, height: 48)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Effacer la recherche")
                }
            }
            .font(.title3)
            .padding(.leading, 14)
            .padding(.trailing, query.isEmpty ? 14 : 4)
            .frame(minHeight: 52)
            .background(Palette.panel, in: .capsule)
            Button("Annuler", action: closeSearch)
                .font(.headline)
                .foregroundStyle(Palette.chord)
                .frame(minHeight: 52)
                .contentShape(.rect)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        // Fond plein jusqu'en haut de l'écran : les lignes ne transparaissent ni sous le champ ni sous le titre.
        .background(Palette.background)
    }

    /// Annule un clic par erreur sur la recherche : le morceau rouvre au même endroit.
    private func returnToSong() {
        guard let song = searchOrigin.flatMap({ library.song(matching: $0.url) }) else { return }
        searchOrigin = nil
        query = ""
        isSearchFocused = false
        isSearchPresented = false
        dismissKeyboard()
        resumesPlayer = true
        playing = song
    }

    private func select(_ item: Playlist?) {
        playlist = item
        savedPlaylist = item?.name ?? ""
        isChoosingPlaylist = false
        areFavoritesOpen = false
    }

    private var playlistChooser: some View {
        NavigationStack {
            List {
                Button {
                    select(nil)
                } label: {
                    chooserLabel("Toutes les tabs", count: library.songs.count, selected: playlist == nil)
                }
                // Listes tenues par l'app, à part des playlists venues d'Ultimate Guitar.
                Section("Mes listes") {
                    fixedRow(workList.playlist(in: library), icon: WorkList.icon)
                    fixedRow(favoriteSongs.playlist(in: library), icon: Favorites.icon)
                    chooserRow(library.history, icon: "clock")
                    chooserRow(library.mostPlayed, icon: "chart.bar")
                }
                Section("Concerts") {
                    ForEach(concertPlaylists) { chooserRow($0) }
                    Button {
                        isManagingConcerts = true
                    } label: {
                        Label("Gérer les concerts", systemImage: "list.number")
                            .font(.headline)
                            .foregroundStyle(Palette.chord)
                            .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
                            .contentShape(.rect)
                    }
                }
                chooserSection("Mes playlists", library.playlists)
                chooserSection("Par décennie", library.decadePlaylists)
                chooserSection("Par langue", library.languagePlaylists)
                Section("Réglages") {
                    Button {
                        // Ouverte à la racine une fois cette feuille refermée : deux présentations à la fois échouent.
                        opensBackup = true
                        isChoosingPlaylist = false
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: backupNote == nil ? "icloud" : "exclamationmark.icloud")
                                .foregroundStyle(Palette.chord)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Sauvegarde iCloud Drive").font(.headline)
                                if let backupNote {
                                    Text(backupNote).font(.subheadline).foregroundStyle(Palette.chord).lineLimit(2)
                                }
                            }
                            Spacer()
                        }
                        .frame(minHeight: 52)
                        .contentShape(.rect)
                    }
                }
            }
            .buttonStyle(.plain)
            .navigationTitle("Playlists")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Fermer") { isChoosingPlaylist = false }
                }
            }
            .sheet(isPresented: $isManagingConcerts) {
                ConcertsView(onStart: startConcert)
            }
        }
    }

    /// Liste tenue par l'app (« À travailler », « Mes favoris ») : sans étoile de playlist favorite.
    private func fixedRow(_ item: Playlist, icon: String) -> some View {
        Button {
            select(item)
        } label: {
            chooserLabel(item.name, icon: icon, count: item.ids.count, selected: playlist?.name == item.name)
        }
    }

    /// Ce qui demande d'aller voir la sauvegarde, en petit sous sa ligne.
    private var backupNote: String? {
        backup.lastError ?? (backup.awaitsChoice ? "Automatique en pause : une sauvegarde attend ton choix." : nil)
    }

    @ViewBuilder
    private func chooserSection(_ title: String, _ items: [Playlist]) -> some View {
        if !items.isEmpty {
            Section(title) {
                ForEach(items) { chooserRow($0) }
            }
        }
    }

    private func chooserRow(_ item: Playlist, icon: String? = nil) -> some View {
        HStack(spacing: 0) {
            Button {
                select(item)
            } label: {
                chooserLabel(item.name, icon: icon, count: item.ids.count, selected: playlist?.name == item.name)
            }
            Button {
                toggleFavorite(item.name)
            } label: {
                Image(systemName: favoriteNames.contains(item.name) ? "star.fill" : "star")
                    .font(.title2)
                    .foregroundStyle(Palette.chord)
                    .frame(width: 56, height: 52)
                    .contentShape(.rect)
            }
            .accessibilityLabel(favoriteNames.contains(item.name) ? "Retirer des favoris" : "Mettre en favori")
        }
    }

    private func chooserLabel(_ name: String, icon: String? = nil, count: Int, selected: Bool) -> some View {
        HStack {
            if let icon { Image(systemName: icon).foregroundStyle(Palette.chord) }
            Text(name).font(.headline)
            Spacer()
            Text("\(count)").foregroundStyle(.secondary).monospacedDigit()
            if selected {
                Image(systemName: "checkmark").foregroundStyle(Palette.chord)
            }
        }
        .frame(minHeight: 52)
        .contentShape(.rect)
    }

    private func row(_ song: Song) -> some View {
        Button {
            play(song)
        } label: {
            HStack {
                labels(title: song.title, artist: song.artist)
                Spacer()
                if isMostPlayed, query.isEmpty {
                    Text("\(library.playCounts[song.url] ?? 0) ×")
                        .font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
                } else if isHistory, query.isEmpty {
                    if let date = library.playedAt[song.url] {
                        // « 04/12 21:30 » : date courte et heure.
                        Text(date, format: .dateTime.day(.twoDigits).month(.twoDigits).hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
                            .font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
                    }
                }
                if loadingURL == song.url || offline.currentURL == song.url {
                    ProgressView()
                } else if !song.isReady {
                    Text("À charger").font(.subheadline).foregroundStyle(Palette.chord)
                }
            }
            .frame(minHeight: 44)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(loadingURL != nil)
    }

    /// En haut d'une playlist : de quoi la charger pour jouer sans réseau, puis où en est le chargement.
    @ViewBuilder
    private var offlineSection: some View {
        if offline.state != .idle {
            Section { offlineBanner }
        } else if canLoadOffline {
            let missing = scope.filter { !$0.isReady }
            if !missing.isEmpty {
                Section {
                    Button {
                        offline.start(missing, playlistName: current?.name ?? "", library: library, loader: loader)
                    } label: {
                        Label("Charger pour jouer hors ligne (\(missing.count) \(missing.count == 1 ? "morceau" : "morceaux"))",
                              systemImage: "arrow.down.circle")
                            .font(.headline)
                            .foregroundStyle(Palette.chord)
                            .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var offlineBanner: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let name = offline.playlistName {
                Text(name).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            }
            switch offline.state {
            case .finished where offline.failed == 0:
                Label("Prêt pour jouer sans réseau", systemImage: "checkmark.circle.fill")
                    .font(.headline)
                    .foregroundStyle(Palette.chord)
            case .finished:
                Text("\(offline.done) sur \(offline.total) chargés · \(offline.failed) non \(offline.failed == 1 ? "chargé" : "chargés")")
                    .font(.headline).monospacedDigit()
                HStack(spacing: 8) {
                    bannerButton("Réessayer", "arrow.clockwise", primary: true) { offline.retry() }
                    bannerButton("Fermer", "xmark") { offline.stop() }
                }
            case .blocked:
                Text("Ultimate Guitar ne répond plus ou demande une vérification").font(.headline)
                // Pleine largeur : sur l'écran fermé, trois boutons côte à côte coupaient « Ouvrir la page ».
                bannerButton("Ouvrir la page", "safari", primary: true) {
                    hasShownBlockedPage = true
                    browsing = offline.blockedURL.map { BrowserTarget(url: $0) }
                }
                HStack(spacing: 8) {
                    bannerButton("Reprendre", "play.fill") { offline.resume() }
                    bannerButton("Arrêter", "stop.fill") { offline.stop() }
                }
            default:
                Text("\(offline.done) sur \(offline.total) chargés").font(.headline).monospacedDigit()
                ProgressView(value: Double(offline.done + offline.failed), total: Double(max(offline.total, 1)))
                Text("Un morceau à la fois, en Wi-Fi").font(.subheadline).foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    if offline.state == .paused {
                        bannerButton("Reprendre", "play.fill", primary: true) { offline.resume() }
                    } else {
                        bannerButton("Pause", "pause.fill", primary: true) { offline.pause() }
                    }
                    bannerButton("Arrêter", "stop.fill") { offline.stop() }
                }
            }
        }
        .padding(.vertical, 6)
    }

    private func bannerButton(_ title: String, _ icon: String, primary: Bool = false,
                              action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.headline)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .padding(.horizontal, 8)
                .frame(maxWidth: .infinity, minHeight: 48)
                .background(primary ? Palette.button : Palette.background, in: .rect(cornerRadius: 12))
                .foregroundStyle(primary ? Color.black : Color.white)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    private func resultRow(_ result: SearchResult) -> some View {
        Button {
            Task { await open(url: result.url, fallbackTitle: result.title, fallbackArtist: result.artist) }
        } label: {
            HStack {
                labels(title: result.title + ((result.version ?? 1) > 1 ? " (ver \(result.version!))" : ""),
                       artist: result.artist)
                Spacer()
                if loadingURL == result.url {
                    ProgressView()
                } else if let rating = result.rating, let votes = result.votes {
                    Text("★ \(rating, format: .number.precision(.fractionLength(1))) · \(votes)")
                        .font(.footnote).foregroundStyle(.secondary).monospacedDigit()
                }
            }
            .frame(minHeight: 44)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(loadingURL != nil)
    }

    private func labels(title: String, artist: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.headline)
            if !artist.isEmpty {
                Text(artist).font(.subheadline).foregroundStyle(.secondary)
            }
        }
    }

    private func search() async {
        let text = query.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return }
        isSearching = true
        do {
            let found = try await loader.search(text)
            // Une frappe plus récente a relancé la recherche : c'est elle qui affichera ses résultats.
            guard !Task.isCancelled, query.trimmingCharacters(in: .whitespaces) == text else { return }
            results = found.sorted { ($0.votes ?? 0) > ($1.votes ?? 0) }
            isSearching = false
            searched = true
        } catch is CancellationError {
            return
        } catch LoadError.needsBrowser {
            isSearching = false
            searched = true
            results = []
            offline.pause()
            show("Ultimate Guitar demande une vérification.")
            browsing = BrowserTarget(url: Self.home)
        } catch {
            guard !Task.isCancelled else { return }
            isSearching = false
            searched = true
            results = []
            show("Ultimate Guitar ne répond pas sur ce réseau. Essaie en Wi-Fi.")
        }
    }

    /// Charge le morceau choisi en arrière-plan, l'enregistre sur le téléphone et l'ouvre.
    private func open(url: String, fallbackTitle: String? = nil, fallbackArtist: String? = nil) async {
        if let saved = library.song(matching: url), saved.isReady {
            playing = saved
            return
        }
        isSearchFocused = false
        dismissKeyboard()
        loadingURL = url
        defer { loadingURL = nil }
        do {
            let loaded = try await loader.song(at: url)
            library.store(url: url,
                          title: fallbackTitle ?? loaded.title,
                          artist: fallbackArtist ?? loaded.artist,
                          text: loaded.text)
            playing = library.song(matching: url)
        } catch LoadError.needsBrowser {
            offline.pause()
            browsing = URL(string: url).map { BrowserTarget(url: $0) }
        } catch {
            // Les tabs interactives (Official, Tabs) ne sont souvent pas du texte : on montre la page.
            if let song = library.songs.first(where: { $0.url == url }),
               let type = song.type, !type.contains("Chords") {
                browsing = URL(string: url).map { BrowserTarget(url: $0) }
            } else {
                show("Chargement impossible. Essaie en Wi-Fi.")
            }
        }
    }

    private func show(_ text: String) {
        message = text
        Task {
            try? await Task.sleep(for: .seconds(3))
            if message == text { message = nil }
        }
    }

    private static let home = URL(string: "https://www.ultimate-guitar.com/")!
}

struct BrowserTarget: Identifiable {
    let url: URL
    var id: URL { url }
}
