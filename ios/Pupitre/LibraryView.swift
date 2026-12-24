import SwiftUI

/// Les six onglets du haut ; le texte affiché sert aussi de valeur retenue.
enum LibraryTab: String, CaseIterable {
    case library = "Bibliothèque"
    case history = "Historique"
    case mostPlayed = "Plus joués"
    case favorites = "Favoris"
    case playlists = "Playlists"
    case discover = "Découvrir"
}

struct LibraryView: View {
    @Environment(Library.self) private var library
    @Environment(WorkList.self) private var workList
    @Environment(Concerts.self) private var concerts
    @Environment(OfflineLoader.self) private var offline
    /// Les morceaux étoilés (« Mes favoris »).
    @Environment(Favorites.self) private var favoriteSongs
    @Environment(MyPlaylists.self) private var myPlaylists
    @Environment(PlayTransitions.self) private var transitions
    @Environment(Moods.self) private var moods
    @Environment(Discover.self) private var discover
    @Environment(Backup.self) private var backup
    @Environment(BackupSheet.self) private var backupSheet
    @Environment(CloudSync.self) private var cloud: CloudSync?
    /// Cette fenêtre auprès de la synchro : chaque fenêtre de l'iPad retient ou libère la sienne.
    @State private var cloudHolder = UUID()
    @State private var loader = UGLoader()
    @State private var query = ""
    @State private var results: [SearchResult] = []
    /// Texte dont les résultats UG sont affichés ; nil tant qu'aucune recherche n'a abouti.
    @State private var searchedText: String?
    /// Pourquoi la dernière recherche UG n'a rien donné ; nil si UG a répondu.
    @State private var searchProblem: LoadingCard.Status?
    /// Recherche UG en cours.
    @State private var askedText: String?
    @State private var isSearching = false
    /// Change quand la liste de recherche doit repartir d'en haut.
    @State private var searchTurn = 0
    /// Morceaux chargés depuis ces résultats : pas listés plus haut avant la frappe suivante, leur ligne décalerait la liste au retour.
    @State private var addedFromResults: Set<String> = []
    @State private var playing: Song?
    /// Ouverture du lecteur ; nil quand il se ferme pour une nouvelle recherche, que son retour ne doit pas vider.
    @State private var playerOpenedAt: ContinuousClock.Instant?
    @State private var browsing: BrowserTarget?
    /// Le morceau demandé à UG ; après un échec, il reste dans la carte du bas pour réessayer.
    @State private var asked: TabInfo?
    @State private var loadStatus = LoadingCard.Status.loading
    @State private var openTask: Task<Void, Never>?
    @State private var cardHeight: CGFloat = 0
    @State private var message: String?

    @State private var activeLetter: String?
    @State private var searchOrigin: Song?
    @State private var resumesPlayer = false
    @State private var isClosedScreen = false
    @State private var isSearchPresented = false
    @State private var isManagingConcerts = false
    @State private var pendingSong: Song?
    /// Filtre de la Bibliothèque : vide pour tout, `readyName`, ou le nom d'une liste par décennie ou par langue.
    @State private var filterName = ""
    @State private var editMode: EditMode = .inactive
    @State private var isCreatingPlaylist = false
    @State private var newPlaylistName = ""
    @State private var pendingDeletion: UserList?
    /// Recalculées seulement quand les concerts ou la bibliothèque changent : relier liens et morceaux coûte cher.
    @State private var concertPlaylists: [UUID: Playlist] = [:]
    /// Largeur de la liste, colonne de lettres exclue : sur iPad, les lignes sont centrées d'après elle.
    @State private var listWidth: CGFloat = 0
    @FocusState private var isSearchFocused: Bool
    @AppStorage("liste.onglet") private var tab: LibraryTab = .library
    @AppStorage("playlists.plusJoues") private var sortsByPlays = false
    /// Entrée ouverte dans l'onglet Playlists (clé de MyPlaylists) ; vide = la liste des playlists.
    /// Même réglage qu'avant (sauvegardé avec le reste) : un ancien nom de playlist ne correspond à aucune clé et ouvre la liste.
    @AppStorage("playlist.ouverte") private var openedKey = ""

    private static let readyName = "Chargés"
    /// iPad : au-delà, le titre d'une ligne s'éloigne trop de son étoile.
    private static let readableWidth: CGFloat = 720

    /// Morceau, navigateur, feuille, saisie ou chargement en cours : ils réécriraient l'ancien état après une synchro.
    /// Pas la recherche : elle garde texte, résultats et position, et laissée ouverte elle bloquerait la synchro sans fin.
    private var isBusy: Bool {
        playing != nil || browsing != nil || loadingURL != nil || isManagingConcerts || pendingSong != nil || isCreatingPlaylist
            || pendingDeletion != nil || offline.state == .running || discover.isPageOpen || discover.isConfirmingPlaylist
    }

    private var loadingURL: String? { loadStatus == .loading ? asked?.url : nil }
    /// Quelque chose recouvre la liste : un morceau qui arrive ne doit pas s'ouvrir par-dessus.
    private var isCovered: Bool {
        playing != nil || browsing != nil || isManagingConcerts || isCreatingPlaylist || pendingDeletion != nil
            || backupSheet.isShown || discover.isPageOpen || discover.isConfirmingPlaylist
    }
    /// Place laissée en bas des listes par la carte de chargement.
    private var cardMargin: CGFloat { asked == nil ? 0 : cardHeight + 12 }

    private var isEditing: Bool { editMode.isEditing }

    /// Ce que montre une ligne de l'onglet Playlists.
    private struct Entry {
        let title: String
        let subtitle: String?
        let count: Int
    }

    /// L'entrée ouverte ; nil = la liste des playlists, aussi quand l'entrée a été supprimée entre-temps.
    private var opened: Entry? { tab == .playlists ? entry(openedKey) : nil }
    private var showsIndex: Bool { tab == .discover || (tab == .playlists && opened == nil) }

    /// L'historique, les favoris et les listes se relisent à chaque fois : ils changent pendant qu'on joue.
    private var current: Playlist? {
        switch tab {
        case .library:
            if filterName == Self.readyName { return Playlist(name: Self.readyName, ids: library.ready.compactMap(\.tabID)) }
            return (library.decadePlaylists + library.languagePlaylists).first { $0.name == filterName }
        case .history: return library.history
        case .mostPlayed: return library.mostPlayed
        case .favorites: return favoriteSongs.playlist(in: library)
        case .playlists:
            guard let list = playlist(forKey: openedKey), sortsByPlays, !list.keepsOrder else { return playlist(forKey: openedKey) }
            // À égalité d'écoutes, l'ordre alphabétique reste.
            let ids = library.songs(in: list).enumerated()
                .sorted { (plays($0.element), $1.offset) > (plays($1.element), $0.offset) }
                .compactMap(\.element.tabID)
            return Playlist(name: list.name, ids: ids, keepsOrder: true)
        case .discover: return nil
        }
    }
    /// « Les plus joués » au lieu de A–Z dans les playlists ; un concert garde l'ordre de la soirée.
    private var isSorted: Bool { opened != nil && sortsByPlays && playlist(forKey: openedKey)?.keepsOrder == false }
    private func plays(_ song: Song) -> Int { library.playCounts[song.url] ?? 0 }
    /// Vide sur la liste des playlists et dans Découvrir : pas de morceaux de la bibliothèque à montrer.
    private var scope: [Song] { showsIndex ? [] : library.songs(in: current) }

    /// Une recherche couvre toute la bibliothèque, pas seulement l'onglet ouvert.
    private var matches: [Song] {
        library.songs.filter {
            !addedFromResults.contains($0.url) && ($0.title + " " + $0.artist).localizedStandardContains(query)
        }
    }

    private var searchText: String { query.trimmingCharacters(in: .whitespaces) }

    /// Les listes sont triées par titre, sauf celles qui ont leur ordre : historique, plus joués, concerts.
    private var isAlphabetical: Bool { !showsIndex && !(current?.keepsOrder ?? false) }

    /// Dans une petite playlist, les lettres ne serviraient qu'à éloigner les titres du haut de l'écran.
    private var showsAlphabet: Bool { !scope.isEmpty && isAlphabetical && (opened == nil || scope.count >= 40) }

    /// La recherche n'y entre pas : elle a sa propre liste, celle de l'onglet garde sa position dessous.
    private var listID: String {
        [tab.rawValue, tab == .playlists ? openedKey : "", tab == .library ? filterName : "", isSorted ? "plays" : ""].joined(separator: "|")
    }

    private var letterGroups: [(letter: String, songs: [Song])] {
        let groups = Dictionary(grouping: scope, by: \.initial)
        return Self.letters.compactMap { letter in groups[letter].map { (letter, $0) } }
    }

    private func countLabel(_ songs: [Song]) -> String {
        let ready = songs.filter(\.isReady).count
        return ready == songs.count ? "\(songs.count) morceaux" : "\(ready) sur \(songs.count) prêts"
    }

    var body: some View {
        NavigationStack {
            ZStack {
                // Reste en place, cachée, pendant la recherche : fermée, on retrouve la liste exactement où on l'avait laissée.
                tabList.opacity(isSearchPresented ? 0 : 1)
                if isSearchPresented { searchList }
            }
            .onChange(of: query) { addedFromResults = [] }
            .task(id: query) {
                // iOS peut relancer cette tâche au retour du lecteur : ces résultats sont déjà là, on ne redemande rien à UG.
                guard searchText != searchedText else {
                    isSearching = false
                    return
                }
                // Cherche seul dès que la frappe s'arrête.
                guard query.count >= 3 else {
                    results = []
                    searchedText = nil
                    isSearching = false
                    return
                }
                try? await Task.sleep(for: .seconds(0.7))
                if !Task.isCancelled, searchText != searchedText { await search() }
            }
            .navigationTitle("Dm9")
            // Titre fixe : la colonne de lettres ne bouge pas pendant le défilement.
            // Grand à gauche sur l'écran ouvert ; centré sur l'écran fermé, où la caméra occupe le coin haut gauche.
            .toolbarTitleDisplayMode(isClosedScreen ? .inline : .inlineLarge)
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    // Ce qui demande d'aller voir la sauvegarde se voit à l'icône ; le détail est dans la feuille.
                    Button(backupNote.map { "Réglages et sauvegarde : \($0)" } ?? "Réglages et sauvegarde",
                           systemImage: backupNote == nil ? "gearshape" : "exclamationmark.icloud") {
                        backupSheet.isShown = true
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button("Ultimate Guitar", systemImage: "globe") {
                        browsing = BrowserTarget(url: Self.home)
                    }
                }
            }
            .alert("Nouvelle playlist", isPresented: $isCreatingPlaylist) {
                TextField("Nom de la playlist", text: $newPlaylistName)
                Button("Créer") {
                    let name = newPlaylistName.trimmingCharacters(in: .whitespacesAndNewlines)
                    withAnimation { _ = myPlaylists.create(name: name.isEmpty ? "Nouvelle playlist" : name, with: nil) }
                }
                Button("Annuler", role: .cancel) {}
            }
            .alert("Supprimer « \(pendingDeletion?.name ?? "") » ?",
                   isPresented: Binding(get: { pendingDeletion != nil }, set: { if !$0 { pendingDeletion = nil } }),
                   presenting: pendingDeletion) { list in
                Button("Supprimer", role: .destructive) { withAnimation { myPlaylists.delete(list.id) } }
                Button("Annuler", role: .cancel) {}
            } message: { _ in
                Text("Les morceaux restent dans la bibliothèque.")
            }
            // Empilés pour ne jamais se recouvrir : message, retour à la tab, puis le gros bouton tout en bas.
            .overlay(alignment: .bottom) {
                VStack(spacing: 12) {
                    if let message {
                        Text(message)
                            .padding(.horizontal, 14).padding(.vertical, 10)
                            .background(.black, in: .rect(cornerRadius: 12))
                    }
                    if let asked {
                        LoadingCard(title: asked.title, status: loadStatus,
                                    onClose: cancelOpening,
                                    onRetry: { open(asked) },
                                    onOpenSite: { browsing = URL(string: asked.url).map { BrowserTarget(url: $0) } },
                                    onSearch: { openSearch(another: asked) })
                            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { cardHeight = $0 }
                            .transition(.opacity)
                    }
                    if showsReturnButton {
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
                .animation(.easeOut(duration: 0.2), value: asked)
                .animation(.easeOut(duration: 0.2), value: loadStatus)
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
                    isClosedScreen = closed && !isPad
                }
                .ignoresSafeArea(.keyboard)
        }
        // Le morceau d'un concert s'ouvre une fois la feuille refermée : deux présentations à la fois échouent.
        .sheet(isPresented: $isManagingConcerts, onDismiss: {
            if let song = pendingSong { pendingSong = nil; play(song) }
        }) { stores(ConcertsView(onStart: startConcert)) }
        .onAppear {
            loader.onSong = { discover.remember($0.recommended, from: $0.url) }
            loader.onBlocked = { offline.pause(); discover.cancelSearch() }
        }
        // Un échec affiché survit à la page d'UG : on y répond, on revient, on réessaie.
        .onChange(of: isCovered) { _, covered in if covered, loadingURL != nil { cancelOpening() } }
        // Il se remet à écrire : le morceau demandé avant ne vient plus l'interrompre.
        .onChange(of: isSearchFocused) { _, focused in if focused { cancelOpening() } }
        // Aussi quand la synchro remplace la bibliothèque : l'écran n'est pas recréé.
        .task(id: ObjectIdentifier(library)) { refreshConcerts() }
        .onChange(of: concerts.all) { refreshConcerts() }
        .onChange(of: library.songs.count) { refreshConcerts() }
        .task(id: offline.state) {
            switch offline.state {
            case .blocked:
                // Le site ne s'ouvre jamais seul : le bandeau de la liste a son bouton « Ouvrir la page ».
                show("Ultimate Guitar ne répond plus ou demande une vérification.")
            case .finished where offline.failed == 0:
                // Des morceaux non chargés : le bandeau reste, avec Réessayer.
                try? await Task.sleep(for: .seconds(5))
                if !Task.isCancelled { offline.stop() }
            default:
                break
            }
        }
        #if DEBUG
        // Test sur appareil : ouvre un morceau déjà chargé ou un onglet (devicectl ne peut pas toucher l'écran).
        .task {
            let arguments = ProcessInfo.processInfo.arguments
            // Captures en paysage sur simulateur, que simctl ne sait pas faire pivoter.
            if arguments.contains("-paysage"), let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene {
                scene.requestGeometryUpdate(.iOS(interfaceOrientations: .landscapeRight))
            }
            if let index = arguments.firstIndex(of: "-ouvrir"), index + 1 < arguments.count {
                playing = library.ready.first { $0.title.localizedCaseInsensitiveContains(arguments[index + 1]) }
            }
            if let index = arguments.firstIndex(of: "-onglet"), index + 1 < arguments.count,
               let chosen = LibraryTab(rawValue: arguments[index + 1]) {
                tab = chosen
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
        // Refermé avant 10 secondes, c'était un toucher par erreur (même règle que l'historique) : la recherche reste telle quelle.
        // Au-delà, elle est vidée et refermée.
        .onChange(of: playing?.id) { _, id in
            if id != nil {
                playerOpenedAt = .now
                // « Annuler – revenir à la tab » rouvrirait l'ancien morceau à la position de celui-ci.
                searchOrigin = nil
            } else if let playerOpenedAt, .now - playerOpenedAt >= .seconds(10) {
                closeSearch()
            }
        }
        // La synchro attend que tout soit refermé pour remplacer les fichiers.
        // La synchro est créée après le premier affichage : elle compte aussi ce qui était déjà ouvert à son arrivée.
        .onChange(of: cloud != nil && isBusy, initial: true) { _, busy in cloud?.setBusy(busy, for: cloudHolder) }
        .onChange(of: cloud?.busyCheck) { cloud?.setBusy(cloud != nil && isBusy, for: cloudHolder) }
        .onDisappear { cloud?.setBusy(false, for: cloudHolder) }
        .fullScreenCover(item: $playing, onDismiss: { resumesPlayer = false }) { song in
            stores(PlayerView(song: song, playlist: current, resume: resumesPlayer, onSearch: { openSearch(from: $0, another: $1) }))
                .essaiFenetre()
        }
        .sheet(item: $browsing) { target in
            // iPad : une page web entière plutôt qu'une petite fenêtre centrée ; sur iPhone, rien ne change.
            stores(BrowserView(start: target.url)).presentationSizing(.page)
        }
    }

    /// Le lecteur et les feuilles sont présentés hors de la pile : on leur repasse ce qu'elle partage.
    private func stores(_ view: some View) -> some View {
        view.environment(loader).environment(workList).environment(concerts).environment(offline)
            .environment(favoriteSongs).environment(myPlaylists).environment(transitions).environment(moods)
            .environment(backup)
    }

    private func refreshConcerts() {
        concertPlaylists = Dictionary(concerts.all.map { ($0.id, concerts.playlist($0, in: library)) },
                                      uniquingKeysWith: { first, _ in first })
    }

    // MARK: Listes

    private var tabList: some View {
        ScrollViewReader { proxy in
            framed(List {
                header
                offlineSection
                if !scope.isEmpty {
                    songSections
                } else if let emptyMessage {
                    emptyRow(emptyMessage)
                }
            }
            .environment(\.editMode, $editMode)
            // Nouvel onglet : liste reconstruite d'un coup, plus rapide que comparer 995 lignes une à une, et elle repart d'en haut.
            .id(listID)
            // Les dernières lignes remontent au-dessus du gros bouton « Rechercher » et de la carte de chargement.
            .contentMargins(.bottom, 84 + cardMargin, for: .scrollContent))
            .overlay(alignment: .trailing) {
                alphabetBar(proxy)
                    .opacity(showsAlphabet ? 1 : 0)
                    .allowsHitTesting(showsAlphabet)
                    // Le clavier passe par-dessus : les lettres gardent leur taille et leur place.
                    .ignoresSafeArea(.keyboard)
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            VStack(spacing: 0) {
                tabBar
                if let opened {
                    openedBar(opened)
                    // Sous la barre, et non en tête de liste : lancé en bas d'une longue playlist, le bandeau serait hors de vue.
                    if offline.state != .idle {
                        offlineBanner
                            .padding(.horizontal, 16).padding(.vertical, 4)
                            .frame(maxWidth: isPad ? Self.readableWidth : .infinity, alignment: .leading)
                            .background(Palette.panel, in: .rect(cornerRadius: 16))
                            .padding(.horizontal, 16).padding(.bottom, 8)
                            .frame(maxWidth: .infinity)
                            .background(Palette.background)
                    }
                }
            }
        }
        .overlay {
            Group {
                if emptyMessage == nil, library.songs.isEmpty, !showsIndex {
                    ContentUnavailableView("Cherche un morceau",
                                           systemImage: "music.note.list",
                                           description: Text("Touche « Rechercher » en bas, écris un titre ou un artiste, puis valide."))
                }
            }
            // Rien à toucher dedans : le retour aux playlists et les puces restent accessibles dessous.
            .allowsHitTesting(false)
        }
    }

    /// Champ encore vide : l'historique, pour retrouver un morceau joué sans rien écrire.
    private var showsSearchHistory: Bool { isSearchPresented && query.isEmpty }
    private var showsReturnButton: Bool { searchOrigin != nil && query.isEmpty }

    private var searchList: some View {
        framed(List {
            if query.isEmpty {
                let played = library.songs(in: library.history)
                if played.isEmpty {
                    emptyRow(Self.emptyHistory)
                } else {
                    titleRow("Historique", songs: played)
                    historySections
                }
            } else {
                let found = matches
                if !found.isEmpty {
                    Section {
                        ForEach(found) { row($0) }
                            .onDelete { offsets in deleteRows(offsets.map { found[$0] }) }
                    } header: {
                        sectionHeader("Dans la bibliothèque · \(found.count)")
                    }
                }
                if isSearching {
                    Section {
                        HStack { ProgressView(); Text("Recherche…").foregroundStyle(.secondary) }
                    } header: { sectionHeader("Ultimate Guitar") }
                } else if searchedText != nil {
                    Section {
                        if let searchProblem {
                            LoadingCard(title: query, status: searchProblem,
                                        onRetry: { Task { await search() } },
                                        onOpenSite: { browsing = BrowserTarget(url: Self.home) })
                                .listRowInsets(EdgeInsets())
                                .listRowBackground(Color.clear)
                        } else if results.isEmpty {
                            Text("Aucun morceau en accords trouvé.").foregroundStyle(.secondary)
                        }
                        ForEach(results) { resultRow($0) }
                    } header: { sectionHeader("Ultimate Guitar") }
                }
            }
        }
        // Une liste neuve à chaque frappe et à chaque résultat UG : toujours lue depuis le haut, jamais à partir du milieu.
        .id("\(query)|\(searchTurn)"))
        // La liste s'arrête au-dessus de « Annuler – revenir à la tab » et de la carte de chargement : ils ne recouvrent aucune ligne.
        .padding(.bottom, (showsReturnButton ? 76 : 0) + cardMargin)
        // Le champ prend la place des onglets : rien à toucher près de la barre d'accueil (Siri).
        .safeAreaInset(edge: .top, spacing: 0) { searchField }
    }

    /// Même cadre pour les deux listes.
    private func framed(_ list: some View) -> some View {
        list
            // Sans ces deux réglages, iOS laisse un grand vide au-dessus de la première ligne et entre les blocs.
            .contentMargins(.top, 8, for: .scrollContent)
            .listSectionSpacing(14)
            // iPad : lignes de 720 points au plus, centrées sur l'écran comme les onglets ; le défilement garde toute la largeur.
            .contentMargins(.leading, isPad ? max(20, (listWidth + 46 - Self.readableWidth) / 2) : nil, for: .scrollContent)
            .contentMargins(.trailing, isPad ? max(20, (listWidth - 46 - Self.readableWidth) / 2) : nil, for: .scrollContent)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { listWidth = $0 }
            // Largeur fixe : la liste ne bouge pas quand les lettres s'effacent, et les lettres ne couvrent pas les étoiles.
            .padding(.trailing, 46)
    }

    /// Dans la liste, sous l'en-tête : posé par-dessus, il recouvrait le titre de la playlist (Duo fermé en paysage).
    private func emptyRow(_ empty: EmptyMessage) -> some View {
        ContentUnavailableView(empty.title, systemImage: empty.icon, description: Text(empty.text))
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
    }

    // MARK: Onglets

    /// Six onglets sous le titre ; trop larges pour l'écran (fermé, grand texte), ils défilent de côté au lieu de rétrécir.
    private var tabBar: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 4) {
                ForEach(LibraryTab.allCases, id: \.self) { tabButton($0, fills: true) }
            }
            .padding(4)
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        ForEach(LibraryTab.allCases, id: \.self) { tabButton($0, fills: false).id($0) }
                    }
                    .padding(4)
                }
                .onAppear { proxy.scrollTo(tab, anchor: .center) }
                .onChange(of: tab) { _, chosen in withAnimation { proxy.scrollTo(chosen, anchor: .center) } }
            }
        }
        .background(Palette.panel, in: .rect(cornerRadius: 16))
        .clipShape(.rect(cornerRadius: 16))
        .frame(maxWidth: isPad ? Self.readableWidth : nil)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity)
        // Fond plein jusqu'en haut de l'écran : les lignes ne transparaissent pas sous les onglets.
        .background(Palette.background)
    }

    private func tabButton(_ item: LibraryTab, fills: Bool) -> some View {
        let isSelected = item == tab
        return Button { choose(item) } label: {
            Text(item.rawValue)
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
                .fixedSize()
                // Les six tiennent côte à côte sur l'écran ouvert ; quand la barre défile, chacun reprend ses aises.
                .padding(.horizontal, fills ? 8 : 12)
                .frame(maxWidth: fills ? .infinity : nil, minHeight: 52)
                .background(isSelected ? Palette.button : Color.clear, in: .rect(cornerRadius: 12))
                .foregroundStyle(isSelected ? Color.black : Color.white)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func choose(_ item: LibraryTab) {
        editMode = .inactive
        // Retoucher « Playlists » revient à la liste des playlists, comme une barre d'onglets.
        if item == .playlists, tab == .playlists { openedKey = "" }
        tab = item
    }

    // MARK: Haut de chaque onglet

    @ViewBuilder
    private var header: some View {
        switch tab {
        case .library:
            if !library.songs.isEmpty { filterChips }
        case .history:
            titleRow("Historique", songs: scope)
        case .mostPlayed:
            titleRow(Library.mostPlayedName, songs: scope)
        case .favorites:
            titleRow("Favoris", songs: scope)
        case .playlists:
            // Ouverte, son titre est sous les onglets, hors de la liste : voir openedBar.
            if opened == nil { playlistsIndex }
        case .discover:
            DiscoverView(open: open)
        }
    }

    private func titleRow(_ title: String, subtitle: String? = nil, songs: [Song]) -> some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.title2.weight(.heavy))
                if let subtitle {
                    Text(subtitle).font(.subheadline).foregroundStyle(.secondary)
                }
            }
            Spacer()
            if !songs.isEmpty {
                Text(countLabel(songs)).font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
            }
        }
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
    }

    /// Une seule ligne sous les onglets : retour, nom, tri et chargement hors ligne restent à portée en défilant,
    /// et le premier titre vient tout de suite dessous.
    private func openedBar(_ entry: Entry) -> some View {
        let missing = scope.filter { !$0.isReady }
        return HStack(spacing: 4) {
            Button { openedKey = "" } label: {
                Image(systemName: "chevron.backward")
                    .font(.title3.bold())
                    .foregroundStyle(Palette.chord)
                    .frame(width: 44, height: 52)
                    .contentShape(.rect)
            }
            .accessibilityLabel("Retour aux playlists")
            VStack(alignment: .leading, spacing: 0) {
                Text(entry.title).font(.title3.weight(.heavy)).lineLimit(1).minimumScaleFactor(0.75)
                Text([entry.subtitle, countLabel(scope)].compactMap(\.self).joined(separator: " · "))
                    .font(.footnote).monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 4)
            if !missing.isEmpty, offline.state == .idle {
                Button {
                    offline.start(missing, playlistName: entry.title, library: library, loader: loader)
                } label: {
                    Image(systemName: "arrow.down.circle")
                        .font(.title3.bold())
                        .foregroundStyle(Palette.chord)
                        .frame(width: 48, height: 52)
                        .contentShape(.rect)
                }
                .accessibilityLabel("Charger pour jouer hors ligne, \(missing.count) \(missing.count == 1 ? "morceau" : "morceaux")")
            }
            if playlist(forKey: openedKey)?.keepsOrder == false {
                Button { sortsByPlays.toggle() } label: {
                    Label(sortsByPlays ? "Plus joués" : "A–Z", systemImage: "arrow.up.arrow.down")
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 12)
                        .frame(minHeight: 44)
                        .background(Palette.panel, in: .rect(cornerRadius: 12))
                        .contentShape(.rect)
                }
                .accessibilityLabel(sortsByPlays ? "Trié par les plus joués. Toucher pour trier de A à Z"
                                                 : "Trié de A à Z. Toucher pour trier par les plus joués")
            }
        }
        .buttonStyle(.plain)
        .frame(maxWidth: isPad ? Self.readableWidth : nil)
        .padding(.leading, 8).padding(.trailing, 16)
        .frame(maxWidth: .infinity)
        .background(Palette.background)
    }

    /// Puces de la Bibliothèque ; elles défilent de côté si l'écran est trop étroit.
    private var filterChips: some View {
        let decades = library.decadePlaylists
        let languages = library.languagePlaylists
        let isReady = filterName == Self.readyName
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                chipButton("Tout · \(library.songs.count)", isSelected: filterName.isEmpty) { filterName = "" }
                if !decades.isEmpty { listMenu(decades, title: "Par décennie") }
                if !languages.isEmpty { listMenu(languages, title: "Par langue") }
                chipButton(isReady ? "\(Self.readyName) · \(scope.count)" : Self.readyName, isSelected: isReady) {
                    filterName = isReady ? "" : Self.readyName
                }
            }
        }
        .listRowInsets(EdgeInsets())
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
    }

    /// Choix d'une liste automatique (décennie ou langue) ; la puce prend son nom une fois choisie.
    private func listMenu(_ items: [Playlist], title: String) -> some View {
        let isSelected = items.contains { $0.name == filterName }
        return Menu {
            ForEach(items) { item in
                Button("\(item.name) · \(item.ids.count)") { filterName = item.name }
            }
        } label: {
            chip(isSelected ? "\(filterName) · \(scope.count)" : title, isSelected: isSelected)
        }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func chipButton(_ title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) { chip(title, isSelected: isSelected) }
            .buttonStyle(.plain)
            .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    /// Puce claire quand elle est choisie, comme sur la maquette : le jaune reste à l'onglet.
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

    // MARK: Onglet Playlists

    private func entry(_ key: String) -> Entry? {
        if key == MyPlaylists.workKey {
            return Entry(title: WorkList.name, subtitle: "drapeau dans le lecteur", count: workList.urls.count)
        }
        if let list = userList(forKey: key) { return Entry(title: list.name, subtitle: nil, count: list.urls.count) }
        if let concert = savedConcert(forKey: key) { return Entry(title: concert.name, subtitle: "concert", count: concert.urls.count) }
        return nil
    }

    private func userList(forKey key: String) -> UserList? {
        myPlaylists.lists.first { MyPlaylists.listKey($0.id) == key }
    }

    private func savedConcert(forKey key: String) -> Concert? {
        concerts.all.first { MyPlaylists.concertKey($0.id) == key }
    }

    private func playlist(forKey key: String) -> Playlist? {
        if key == MyPlaylists.workKey { return workList.playlist(in: library) }
        if let list = userList(forKey: key) { return myPlaylists.playlist(list, in: library) }
        return savedConcert(forKey: key).map { concertPlaylists[$0.id] ?? concerts.playlist($0, in: library) }
    }

    /// Épinglées d'abord, puis le reste, dans l'ordre choisi ; Modifier pour réordonner et épingler, balayer pour supprimer.
    @ViewBuilder
    private var playlistsIndex: some View {
        let keys = myPlaylists.orderedKeys(concerts: concerts.all)
        let pinnedCount = keys.prefix { myPlaylists.pinned.contains($0) }.count
        let pinned = Array(keys.prefix(pinnedCount))
        let others = Array(keys.dropFirst(pinnedCount))
        HStack {
            Text(isEditing ? "Mode Modifier : glisser pour réordonner" : keys.count == 1 ? "1 playlist" : "\(keys.count) playlists")
                .font(.subheadline).foregroundStyle(.secondary)
            Spacer()
            Button {
                withAnimation { editMode = isEditing ? .inactive : .active }
            } label: {
                Text(isEditing ? "Terminé" : "Modifier")
                    .font(.subheadline.bold())
                    .padding(.horizontal, 18)
                    .frame(minHeight: 44)
                    .background(isEditing ? Palette.button : Palette.panel, in: .capsule)
                    .foregroundStyle(isEditing ? Color.black : Color.white)
                    .contentShape(.capsule)
            }
            .buttonStyle(.plain)
        }
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
        if !pinned.isEmpty {
            Section {
                ForEach(pinned, id: \.self) { playlistRow($0) }
                    .onMove { myPlaylists.move(fromOffsets: $0, toOffset: $1, concerts: concerts.all) }
                    // Maquette : en mode Modifier, ni rond rouge ni décalage ; on supprime en balayant hors de ce mode.
                    .onDelete(perform: isEditing ? nil : { offsets in pendingDeletion = offsets.first.flatMap { userList(forKey: pinned[$0]) } })
            } header: {
                sectionHeader("Épinglées en haut")
            }
        }
        Section {
            ForEach(others, id: \.self) { playlistRow($0) }
                // move compte les positions dans toute la liste, épinglées comprises.
                .onMove { source, destination in
                    myPlaylists.move(fromOffsets: IndexSet(source.map { $0 + pinnedCount }),
                                     toOffset: destination + pinnedCount, concerts: concerts.all)
                }
                .onDelete(perform: isEditing ? nil : { offsets in pendingDeletion = offsets.first.flatMap { userList(forKey: others[$0]) } })
            Button {
                newPlaylistName = ""
                isCreatingPlaylist = true
            } label: {
                actionLabel("Nouvelle playlist", icon: "plus")
            }
            .buttonStyle(.plain)
            Button {
                isManagingConcerts = true
            } label: {
                actionLabel("Gérer les concerts", icon: "list.number")
            }
            .buttonStyle(.plain)
        } header: {
            sectionHeader("Mes playlists")
        }
        let automatic = library.decadePlaylists + library.languagePlaylists
        if !automatic.isEmpty {
            Section {
                // Ces listes sont des filtres de la Bibliothèque : on y va avec la puce déjà choisie.
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), spacing: 8)], spacing: 8) {
                    ForEach(automatic) { item in
                        Button {
                            filterName = item.name
                            choose(.library)
                        } label: {
                            chip(item.name, isSelected: false).frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
            } header: {
                sectionHeader("Par époque et par langue")
            }
        }
    }

    private func playlistRow(_ key: String) -> some View {
        let item = entry(key)
        let title = item?.title ?? ""
        let isPinned = myPlaylists.pinned.contains(key)
        return HStack(spacing: 0) {
            Button {
                guard !isEditing else { return }
                openedKey = key
            } label: {
                HStack(spacing: 12) {
                    if key == MyPlaylists.workKey {
                        Image(systemName: WorkList.icon).font(.headline).foregroundStyle(Palette.chord)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title).font(.headline)
                        if let subtitle = item?.subtitle {
                            Text(subtitle).font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    Text("\(item?.count ?? 0)").monospacedDigit().foregroundStyle(.secondary)
                    if !isEditing {
                        Image(systemName: "chevron.forward").font(.footnote.bold()).foregroundStyle(.tertiary)
                    }
                }
                .frame(minHeight: 52)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            // « À travailler » reste épinglée en tête, comme sur la maquette.
            if isEditing, !(key == MyPlaylists.workKey && isPinned) {
                Button {
                    withAnimation { myPlaylists.togglePin(key) }
                } label: {
                    Image(systemName: isPinned ? "star.fill" : "star")
                        .font(.title3)
                        .foregroundStyle(isPinned ? Palette.chord : Color.secondary)
                        .frame(width: 52, height: 52)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                // 8 points avant la poignée système : un toucher au bord de l'étoile ne tombe pas dessus.
                .padding(.trailing, 8)
                .accessibilityLabel(isPinned ? "Désépingler la playlist \(title)" : "Épingler la playlist \(title)")
            }
        }
        .moveDisabled(!isEditing)
        // Seules les listes à moi se suppriment ici ; les concerts se gèrent dans leur feuille.
        .deleteDisabled(userList(forKey: key) == nil)
    }

    private func actionLabel(_ title: String, icon: String) -> some View {
        Label(title, systemImage: icon)
            .font(.headline)
            .foregroundStyle(Palette.chord)
            .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
            .contentShape(.rect)
    }

    private func sectionHeader(_ text: String) -> some View {
        Text(text).font(.subheadline.bold()).foregroundStyle(Palette.section).textCase(nil)
    }

    // MARK: Morceaux

    @ViewBuilder
    private var songSections: some View {
        if tab == .mostPlayed {
            // Déjà triés du plus joué au moins joué : on coupe la liste par paliers.
            ForEach(Self.playTiers, id: \.title) { tier in
                let songs = scope.filter { tier.range.contains(library.playCounts[$0.url] ?? 0) }
                if !songs.isEmpty {
                    Section {
                        ForEach(songs) { row($0, detail: Text("\(library.playCounts[$0.url] ?? 0) ×")) }
                            .onDelete { offsets in deleteRows(offsets.map { songs[$0] }) }
                    } header: {
                        sectionHeader(tier.title)
                    }
                }
            }
        } else if tab == .history {
            historySections
        } else if showsAlphabet {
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
        } else {
            // Concert dans l'ordre de la soirée, playlist triée par écoutes, ou trop courte pour des lettres.
            Section {
                ForEach(scope) { row($0, detail: isSorted && plays($0) > 0 ? Text("\(plays($0)) ×") : nil) }
                    .onDelete { offsets in deleteRows(offsets.map { scope[$0] }) }
            }
        }
    }

    /// Une section par jour ; partagées par l'onglet Historique et la recherche encore vide.
    /// Rien à balayer ici : on croirait retirer une écoute, et le morceau quitterait la bibliothèque avec sa note et ses réglages.
    @ViewBuilder
    private var historySections: some View {
        ForEach(library.historyDays) { group in
            Section {
                ForEach(group.entries) { entry in
                    // L'heure seule : le jour est dans le titre de la section.
                    row(entry.song, detail: Text(entry.date, format: .dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits)))
                }
            } header: {
                sectionHeader(Self.dayTitle(group.day))
            }
        }
        // Les morceaux ouverts avant que l'app note les dates n'ont pas de place dans l'ordre : à part.
        let undated = library.songs(in: library.history).filter { library.playedAt[$0.url] == nil }
        if !undated.isEmpty {
            Section {
                ForEach(undated) { row($0) }
            } header: {
                sectionHeader("Sans date (ouverts avant le suivi)")
            }
        }
    }

    private typealias EmptyMessage = (title: String, icon: String, text: String)

    private static let emptyHistory: EmptyMessage =
        ("Aucun morceau joué", "clock", "Les morceaux ouverts s'ajoutent ici, du plus récent au plus ancien.")

    /// Seulement pour un onglet ou une liste vide, hors liste des playlists.
    private var emptyMessage: EmptyMessage? {
        guard scope.isEmpty, !showsIndex else { return nil }
        switch tab {
        case .library:
            return filterName == Self.readyName
                ? ("Aucun morceau chargé", "arrow.down.circle", "Ouvre un morceau, ou charge une playlist pour jouer sans réseau.")
                : nil
        case .history:
            return Self.emptyHistory
        case .mostPlayed:
            return ("Rien de compté pour l'instant", "chart.bar",
                    "Les écoutes sont comptées depuis cette version : un morceau compte quand il reste ouvert plus de 10 secondes.")
        case .favorites:
            return ("Aucun favori", Favorites.icon, "Touche l'étoile d'un morceau, ici ou dans le lecteur, pour le retrouver ici.")
        case .playlists:
            if openedKey == MyPlaylists.workKey {
                return ("Rien à travailler", WorkList.icon, "Dans le lecteur, touche le drapeau d'un morceau pour le retrouver ici.")
            }
            if savedConcert(forKey: openedKey) != nil {
                return ("Concert vide", "list.number", "Ajoute ses morceaux dans « Gérer les concerts ».")
            }
            return ("Playlist vide", "music.note.list", "Dans le lecteur, range un morceau dans cette playlist pour le retrouver ici.")
        case .discover:
            return nil
        }
    }

    /// Dans une liste (favoris, À travailler, playlist, concert), balayer retire le morceau de la liste, pas de la bibliothèque.
    private func deleteRows(_ removed: [Song]) {
        // Depuis la recherche, l'onglet caché dessous ne compte pas : la ligne balayée n'est pas la sienne.
        let key = !isSearchPresented && tab == .playlists ? openedKey : nil
        if !isSearchPresented, tab == .favorites {
            removed.forEach { favoriteSongs.remove($0.url) }
        } else if key == MyPlaylists.workKey {
            removed.forEach { workList.remove($0.url) }
        } else if let key, let list = userList(forKey: key) {
            for song in removed where myPlaylists.contains(song.url, in: list.id) {
                myPlaylists.toggle(song.url, in: list.id)
            }
        } else if let key, let concert = savedConcert(forKey: key) {
            let urls = Set(removed.map(\.url))
            // Les positions comptent dans concert.urls, qui peut garder des liens sans morceau.
            let offsets = concert.urls.indices.filter { index in
                library.song(matching: concert.urls[index]).map { urls.contains($0.url) } ?? false
            }
            concerts.remove(at: IndexSet(offsets), from: concert.id)
        } else {
            removed.forEach(library.remove)
        }
    }

    private func startConcert(_ concert: Concert) {
        pendingSong = library.songs(in: concerts.playlist(concert, in: library)).first
        tab = .playlists
        openedKey = MyPlaylists.concertKey(concert.id)
        isManagingConcerts = false
    }

    private func play(_ song: Song) { open(TabInfo(song)) }

    private static let letters = (65...90).map { String(UnicodeScalar($0)) } + ["#"]

    private static func dayTitle(_ day: Date) -> String {
        if Calendar.current.isDateInToday(day) { return "Aujourd'hui" }
        if Calendar.current.isDateInYesterday(day) { return "Hier" }
        // Seule la première lettre : « Mardi 22 décembre ».
        let text = day.formatted(.dateTime.weekday(.wide).day().month(.wide))
        return text.prefix(1).uppercased() + text.dropFirst()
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

    /// `another` : le titre est déjà écrit, pour trouver une autre version d'un morceau sans paroles en texte.
    private func openSearch(from song: Song? = nil, another: TabInfo? = nil) {
        cancelOpening()
        let fromPlayer = playing != nil
        playing = nil
        playerOpenedAt = nil
        searchOrigin = song
        query = another.map { LibraryIndex.withoutParentheses($0.title) } ?? ""
        searchTurn += 1
        editMode = .inactive
        isSearchPresented = true
        // Les résultats arrivent seuls ; le clavier les cacherait.
        guard another == nil else { return }
        Task {
            // Le clavier ne s'ouvre qu'une fois le lecteur refermé ; depuis la liste, dès que le champ est posé.
            try? await Task.sleep(for: .seconds(fromPlayer ? 0.6 : 0.1))
            // Un morceau de l'historique touché entre-temps : pas de clavier par-dessus.
            if playing == nil, loadingURL == nil { isSearchFocused = true }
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
        // Deux tiers de l'écran, centré : loin de la colonne de lettres à droite. Sur iPad, deux tiers des lignes.
        .containerRelativeFrame(.horizontal) { width, _ in min(width, isPad ? Self.readableWidth : width) * 2 / 3 }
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
                    // Champ vide : seul le clavier se ferme, l'historique reste affiché en entier.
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
        .frame(maxWidth: isPad ? Self.readableWidth : nil)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity)
        // Fond plein jusqu'en haut de l'écran : les lignes ne transparaissent ni sous le champ ni sous le titre.
        .background(Palette.background)
    }

    /// Annule un clic par erreur sur la recherche : le morceau rouvre au même endroit.
    private func returnToSong() {
        guard let song = searchOrigin.flatMap({ library.song(matching: $0.url) }) else { return }
        searchOrigin = nil
        closeSearch()
        dismissKeyboard()
        resumesPlayer = true
        playing = song
    }

    /// Ce qui demande d'aller voir la sauvegarde ; l'icône des réglages change tant qu'il y en a.
    private var backupNote: String? {
        if cloud?.state == .needsChoice { return "Synchro iCloud : les données de ton autre appareil attendent ton choix." }
        return backup.lastError ?? (backup.awaitsChoice ? "Automatique en pause : une sauvegarde attend ton choix." : nil)
    }

    /// Une ligne de morceau : l'ouvrir d'un côté, l'étoile des favoris de l'autre, sans ouvrir le morceau.
    /// `detail` : à droite, l'heure de l'écoute ou le nombre d'écoutes.
    private func row(_ song: Song, detail: Text? = nil) -> some View {
        let isFavorite = favoriteSongs.contains(song.url)
        return HStack(spacing: 0) {
            Button {
                play(song)
            } label: {
                HStack(spacing: 8) {
                    labels(title: song.title, artist: song.artist)
                        .accessibilityHint(song.tint.map { "Couleur \($0.rawValue)" } ?? "")
                    if song.note?.isEmpty == false {
                        Image(systemName: "note.text")
                            .foregroundStyle(Palette.section)
                            .accessibilityLabel("Note perso")
                    }
                    Spacer(minLength: 8)
                    if let detail {
                        detail.font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
                    }
                    if loadingURL == song.url || offline.currentURL == song.url {
                        ProgressView()
                    } else if !song.isReady {
                        Text("À charger").font(.subheadline).foregroundStyle(Palette.chord)
                    }
                }
                .frame(minHeight: 52)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            Button {
                favoriteSongs.toggle(song.url)
            } label: {
                Image(systemName: isFavorite ? "star.fill" : "star")
                    .font(.title3)
                    .foregroundStyle(isFavorite ? Palette.chord : Color.secondary)
                    .frame(width: 52, height: 52)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isFavorite ? "Retirer des favoris : \(song.title)" : "Ajouter aux favoris : \(song.title)")
        }
        .listRowBackground(song.tint.map { tint in
            // Bande pleine à gauche, fond teinté derrière : visible en faisant défiler vite, texte toujours lisible.
            tint.color.opacity(0.32).overlay(alignment: .leading) { tint.color.frame(width: 7) }
        })
    }

    /// En haut des favoris : de quoi les charger pour jouer sans réseau, puis où en est le chargement.
    /// Une playlist ouverte a son bouton dans openedBar ; jamais toute la bibliothèque d'un coup.
    @ViewBuilder
    private var offlineSection: some View {
        if offline.state != .idle {
            if opened == nil { Section { offlineBanner } }
        } else if tab == .favorites {
            let missing = scope.filter { !$0.isReady }
            if !missing.isEmpty {
                Section {
                    Button {
                        offline.start(missing, playlistName: Favorites.name, library: library, loader: loader)
                    } label: {
                        actionLabel("Charger pour jouer hors ligne (\(missing.count) \(missing.count == 1 ? "morceau" : "morceaux"))",
                                    icon: "arrow.down.circle")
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
            open(result)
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
        let text = searchText
        // Validée au clavier juste avant la recherche automatique : une seule demande à UG, une seule arrivée de résultats.
        guard !text.isEmpty, askedText != text else { return }
        askedText = text
        defer { if askedText == text { askedText = nil } }
        isSearching = true
        searchProblem = nil
        do {
            let found = try await loader.search(text)
            // Une frappe plus récente a relancé la recherche : c'est elle qui affichera ses résultats.
            guard !Task.isCancelled, searchText == text else { return }
            showResults(found.sorted { ($0.votes ?? 0) > ($1.votes ?? 0) }, for: text)
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled else { return }
            showResults([], for: text)
            searchProblem = .init(error)
        }
    }

    private func showResults(_ found: [SearchResult], for text: String) {
        results = found
        searchedText = text
        isSearching = false
        // Arrivés pendant qu'un morceau s'ouvre ou se joue : la liste garde sa place pour le retour.
        if playing == nil, loadingURL == nil { searchTurn += 1 }
    }

    /// Avant d'ouvrir un morceau : un champ encore actif ferait remonter le clavier au retour.
    private func releaseKeyboard() {
        isSearchFocused = false
        dismissKeyboard()
    }

    /// Ouvre un morceau déjà là, sinon le demande à UG. La liste reste utilisable ; un autre toucher remplace la demande.
    private func open(_ tab: TabInfo) {
        releaseKeyboard()
        // Retoucher la même ligne pendant l'attente ne recommence pas tout.
        guard loadingURL != tab.url else { return }
        cancelOpening()
        let known = library.song(matching: tab.url)
        if let known, known.isReady {
            playing = known
            return
        }
        asked = tab
        loadStatus = .loading
        openTask = Task {
            do {
                let loaded = try await loader.song(at: tab.url)
                // Annulé ou remplacé pendant l'arrivée : il ne s'ouvre pas tout seul.
                guard !Task.isCancelled else { return }
                if known == nil { addedFromResults.insert(tab.url) }
                library.store(url: tab.url,
                              title: tab.title.isEmpty ? loaded.title : tab.title,
                              artist: tab.artist.isEmpty ? loaded.artist : tab.artist,
                              text: loaded.text)
                asked = nil
                playing = library.song(matching: tab.url)
            } catch {
                guard !Task.isCancelled else { return }
                loadStatus = .init(error)
            }
        }
    }

    private func cancelOpening() {
        openTask?.cancel()
        openTask = nil
        asked = nil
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
