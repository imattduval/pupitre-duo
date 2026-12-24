import Foundation
import Observation

/// Une proposition et le morceau de la bibliothèque qui l'amène.
struct Pick: Identifiable {
    let tab: TabInfo
    /// Nil si le morceau d'origine a quitté la bibliothèque.
    let because: String?
    /// Ajouté pendant la visite : la ligne reste, avec la coche.
    let owned: Song?

    var id: String { tab.url }
}

/// Retrouve dans la bibliothèque un morceau vu sur UG : même numéro, ou même titre et même artiste (une autre version).
struct LibraryIndex {
    private var byNumber: [String: Song] = [:]
    private var byName: [String: Song] = [:]

    init(_ songs: [Song]) {
        for song in songs {
            byNumber[Self.number(song.url)] = song
            // Entre deux versions, celle qui se joue tout de suite.
            if let name = Self.name(song.title, song.artist), byName[name]?.isReady != true { byName[name] = song }
        }
    }

    func song(number: String) -> Song? { byNumber[number] }

    func song(for tab: TabInfo) -> Song? {
        byNumber[Self.number(tab.url)] ?? Self.name(tab.title, tab.artist).flatMap { byName[$0] }
    }

    /// Le numéro UG, commun à toutes les formes du lien ; à défaut, le lien.
    static func number(_ url: String) -> String {
        Song(url: url, title: "", artist: "").tabID.map(String.init) ?? url
    }

    /// Ce qui fait « le même morceau » dans une liste, quelle que soit la version.
    static func key(_ tab: TabInfo) -> String { name(tab.title, tab.artist) ?? number(tab.url) }

    /// Sans artiste, un titre seul confondrait des morceaux différents : pas de nom, donc seul le numéro compte.
    private static func name(_ title: String, _ artist: String) -> String? {
        let short = plain(withoutParentheses(title))
        let title = short.isEmpty ? plain(title) : short
        let artist = plain(artist)
        return title.isEmpty || artist.isEmpty ? nil : title + "|" + artist
    }

    /// Près de la moitié des titres du compte finissent par « (ver 2) ».
    static func withoutParentheses(_ text: String) -> String {
        var depth = 0
        return text.filter { character in
            if "([".contains(character) { depth += 1 }
            defer { if ")]".contains(character) { depth = max(0, depth - 1) } }
            return depth == 0
        }
        .trimmingCharacters(in: .whitespaces)
    }

    /// Accents, majuscules et ponctuation ne comptent pas : UG écrit « Je Vais Taimer » et « Cœur » ou « Coeur ».
    private static func plain(_ text: String) -> String {
        text.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: nil)
            .replacingOccurrences(of: "œ", with: "oe").replacingOccurrences(of: "æ", with: "ae")
            .filter { $0.isLetter || $0.isNumber }
    }
}

/// Ce que l'onglet « Découvrir » montre : les propositions reçues avec chaque tab ouverte et les classements demandés.
/// Rien ne part vers UG sans un geste : seuls `load` et `findMore` demandent des pages.
@MainActor @Observable final class Discover {
    struct SavedChart: Codable {
        let date: Date
        let tabs: [TabInfo]
    }

    enum ChartState: Equatable { case loading, ready, failed(LoadError) }

    private struct Saved: Codable {
        /// Par numéro UG du morceau d'origine ; vide = page déjà lue, sans proposition.
        var recommended: [String: [TabInfo]] = [:]
        var charts: [Chart: SavedChart] = [:]
    }

    /// Où en est « Trouver des morceaux » ; nil quand rien ne tourne.
    private(set) var progress: (done: Int, total: Int)?
    /// Pourquoi « Trouver des morceaux » s'est arrêté, et la page d'UG concernée.
    private(set) var searchFailure: (error: LoadError, page: URL?)?
    /// Une page d'UG est ouverte pour une vérification : la synchro ne doit pas recréer l'écran.
    var isPageOpen = false
    /// L'alerte « Enregistrer comme playlist » : ni morceau par-dessus, ni synchro pendant qu'elle est ouverte.
    var isConfirmingPlaylist = false

    private var saved = Saved()
    /// Seulement ce qui diffère du cache : en cours, ou raté.
    private var chartStates: [Chart: ChartState] = [:]

    /// Gardée ici et non dans la vue : « Annuler » marche encore après un changement d'onglet.
    @ObservationIgnored private var search: Task<Void, Never>?
    /// Pages sans paroles ou illisibles depuis le lancement : redemandées à chaque fois, elles bloqueraient les suivantes.
    @ObservationIgnored private var skipped: Set<String> = []
    /// Hors de Documents, comme la base de la synchro : ni sauvegardé dans le dossier, ni synchronisé, ni effacé par une restauration.
    @ObservationIgnored private let file = URL.applicationSupportDirectory.appending(path: "decouvrir.json")

    init() {
        // Illisible : on repart de vide, tout se retrouve en ouvrant des tabs et en redemandant un classement.
        if let data = try? Data(contentsOf: file), let saved = try? JSONDecoder().decode(Saved.self, from: data) {
            self.saved = saved
        }
    }

    // MARK: Pour toi

    /// À appeler à chaque tab chargée : ses propositions arrivent avec la page, sans aucune requête de plus.
    func remember(_ recommended: [TabInfo], from url: String) {
        let source = LibraryIndex.number(url)
        let known = saved.recommended[source]
        // Une page revenue sans proposition n'efface pas les précédentes.
        guard known != recommended, known == nil || !recommended.isEmpty else { return }
        saved.recommended[source] = recommended
        save()
    }

    func forYou(library: Library) -> [TabInfo] { picks(library: library).map(\.tab) }

    /// Du plus proche de ce qui est joué au moins proche. `kept` (clés de LibraryIndex) : morceaux ajoutés pendant la visite,
    /// gardés à leur place pour que la liste ne glisse pas sous le doigt.
    func picks(library: Library, keeping kept: Set<String> = []) -> [Pick] {
        struct Found { var tab: TabInfo; var score = 0; var best = 0; var because: String?; var owned: Song? }
        let index = LibraryIndex(library.songs)
        var found: [String: Found] = [:]
        // Origines triées : l'ordre d'un dictionnaire change à chaque lancement et ferait varier le motif affiché.
        for (source, tabs) in saved.recommended.sorted(by: { $0.key < $1.key }) {
            let origin = index.song(number: source)
            let weight = 1 + (origin.flatMap { library.playCounts[$0.url] } ?? 0)
            var counted = Set<String>()
            for tab in tabs where tab.type?.contains("Chords") ?? true {
                let key = LibraryIndex.key(tab)
                let owned = index.song(for: tab)
                guard owned == nil || kept.contains(key) else { continue }
                var item = found[key] ?? Found(tab: tab, owned: owned)
                if (tab.votes ?? 0) > (item.tab.votes ?? 0) { item.tab = tab }
                // Deux versions du même morceau sur une page ne font qu'une apparition.
                if counted.insert(key).inserted {
                    item.score += weight
                    if let origin, weight > item.best {
                        item.best = weight
                        item.because = LibraryIndex.withoutParentheses(origin.title)
                    }
                }
                found[key] = item
            }
        }
        return found.values.sorted {
            ($0.score, $0.tab.votes ?? 0, $1.tab.url) > ($1.score, $1.tab.votes ?? 0, $0.tab.url)
        }
        .map { Pick(tab: $0.tab, because: $0.because, owned: $0.owned) }
    }

    /// Faux quand tous les morceaux joués ont déjà servi : le bouton n'aurait rien à demander.
    func canFindMore(library: Library) -> Bool { !nextSources(in: library).isEmpty }

    /// Sur un geste seulement : lit les pages de cinq morceaux joués, une à la fois, et s'arrête à la moindre vérification.
    func findMore(library: Library, loader: UGLoader) async {
        let songs = nextSources(in: library)
        guard progress == nil, !songs.isEmpty else { return }
        searchFailure = nil
        progress = (0, songs.count)
        let task = Task { await ask(songs, loader: loader) }
        search = task
        await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
        progress = nil
    }

    func cancelSearch() { search?.cancel() }

    private func ask(_ songs: [Song], loader: UGLoader) async {
        var failuresInARow = 0
        for (index, song) in songs.enumerated() {
            do {
                if index > 0 { try await Task.sleep(for: .seconds(2)) }
                // En série : un morceau touché entre-temps passe devant.
                remember(try await loader.song(at: song.url, inBackground: true).recommended, from: song.url)
                failuresInARow = 0
            } catch LoadError.noText {
                skipped.insert(LibraryIndex.number(song.url))
                failuresInARow = 0
            } catch LoadError.needsBrowser {
                // Avant le test d'annulation : UGLoader.onBlocked vient d'annuler la recherche, il reste à dire pourquoi.
                searchFailure = (.needsBrowser, URL(string: song.url))
                return
            } catch {
                guard !Task.isCancelled else { return }
                // Page illisible ou disparue ; un réseau coupé (URLError) ou lent n'écarte pas le morceau.
                if case LoadError.failed = error { skipped.insert(LibraryIndex.number(song.url)) }
                failuresInARow += 1
                // Deux de suite : UG ou le réseau ne répond plus.
                if failuresInARow == min(2, songs.count) {
                    searchFailure = (error as? LoadError ?? .failed, URL(string: song.url))
                    return
                }
            }
            progress?.done = index + 1
        }
    }

    /// Les plus joués d'abord, puis l'historique et les morceaux chargés : au début, rien n'est encore compté.
    private func nextSources(in library: Library) -> [Song] {
        var known = skipped.union(saved.recommended.keys)
        let played = library.songs(in: library.mostPlayed) + library.songs(in: library.history) + library.ready
        return Array(played.filter { known.insert(LibraryIndex.number($0.url)).inserted }.prefix(5))
    }

    // MARK: Classements

    func savedChart(_ chart: Chart) -> SavedChart? { saved.charts[chart] }

    /// Nil : jamais demandé.
    func state(of chart: Chart) -> ChartState? { chartStates[chart] ?? (saved.charts[chart] == nil ? nil : .ready) }

    /// Le classement du jour n'est demandé qu'une fois ; `force` pour le bouton d'actualisation. L'ancien reste affiché en attendant.
    func load(_ chart: Chart, loader: UGLoader, force: Bool = false) async {
        guard state(of: chart) != .loading else { return }
        if !force, let date = saved.charts[chart]?.date, Calendar.current.isDateInToday(date) { return }
        chartStates[chart] = .loading
        do {
            let tabs = try await loader.chart(chart)
            guard !tabs.isEmpty else { throw LoadError.failed }
            saved.charts[chart] = SavedChart(date: .now, tabs: tabs)
            chartStates[chart] = nil
            save()
        } catch {
            chartStates[chart] = Task.isCancelled ? nil : .failed(error as? LoadError ?? .failed)
        }
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(saved) else { return }
        // iOS ne crée pas ce dossier tout seul.
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
    }
}
