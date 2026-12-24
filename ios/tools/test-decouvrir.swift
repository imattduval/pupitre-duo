// Test autonome de Discover (« Pour toi », bibliothèque exclue, doublons, recherche, classements), sur Mac, dans un dossier jetable :
// xcrun swiftc -enable-bare-slash-regex Pupitre/Chords.swift Pupitre/Library.swift Pupitre/Discover.swift tools/test-decouvrir.swift -o test-decouvrir && CFFIXED_USER_HOME="$(mktemp -d)" ./test-decouvrir
import Foundation

// Les vrais vivent dans BrowserView.swift et UGLoader.swift, qui tirent WebKit et UIKit.
struct ImportedLink: Decodable {
    let url: String
    let title: String
    let artist: String
}

struct TabInfo: Codable, Hashable, Identifiable {
    let url: String
    let title: String
    let artist: String
    let type: String?
    let version: Int?
    let rating: Double?
    let votes: Int?
    var id: String { url }
}

struct LoadedSong { var recommended: [TabInfo] }
enum LoadError: Error { case needsBrowser, failed, timedOut, noText }
enum Chart: Hashable, Codable { case topFrance, topWorld, decade(Int), genre(Int, name: String) }

/// Répond ce que le test a prévu et note chaque page demandée.
@MainActor final class UGLoader {
    var pages: [String: Result<[TabInfo], Error>] = [:]
    var top: Result<[TabInfo], Error> = .failure(LoadError.failed)
    var asked: [String] = []
    var askedAt: [Date] = []

    func song(at url: String, inBackground: Bool = false) async throws -> LoadedSong {
        precondition(inBackground, "la recherche en série ne doit pas passer devant un morceau touché")
        asked.append(url)
        askedAt.append(.now)
        return LoadedSong(recommended: try (pages[url] ?? .success([])).get())
    }

    func chart(_ chart: Chart) async throws -> [TabInfo] {
        asked.append("classement")
        return try top.get()
    }
}

func link(_ id: Int) -> String { "https://tabs.ultimate-guitar.com/tab/x/y-chords-\(id)" }
func tab(_ id: Int, _ title: String, _ artist: String, votes: Int = 10, type: String? = "Chords") -> TabInfo {
    TabInfo(url: link(id), title: title, artist: artist, type: type, version: 1, rating: 4.8, votes: votes)
}

@main enum TestDecouvrir {
    @MainActor static func main() async {
        // Library() et Discover() écrivent dans le dossier de l'utilisateur : jamais celui du Mac.
        let resolve = { (path: String) in (path as NSString).resolvingSymlinksInPath }
        precondition(ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"].map(resolve) == resolve(NSHomeDirectory()),
                     "lancer avec CFFIXED_USER_HOME=\"$(mktemp -d)\"")
        try! FileManager.default.createDirectory(at: URL.documentsDirectory, withIntermediateDirectories: true)
        // Volatile : évite que Library() écrive une préférence dans le vrai dossier du Mac.
        UserDefaults.standard.register(defaults: ["taille.140": true])

        let library = Library()
        library.addList([
            ImportedLink(url: link(1), title: "Hallelujah (ver 2)", artist: "Jeff Buckley"),
            ImportedLink(url: link(2), title: "Wonderwall", artist: "Oasis"),
            ImportedLink(url: link(3), title: "Cœur De Loup (ver 2)", artist: "Philippe Lafontaine"),
            ImportedLink(url: link(4), title: "Lien Sans Artiste", artist: ""),
        ])
        for _ in 0..<5 { library.markPlayed(library.song(matching: link(1))!) }
        library.markPlayed(library.song(matching: link(2))!)

        // Classement : apparitions pondérées par les écoutes du morceau d'origine (Hallelujah 1 + 5, Wonderwall 1 + 1).
        let discover = Discover()
        precondition(discover.forYou(library: library).isEmpty)
        discover.remember([tab(10, "Creep", "Radiohead"), tab(11, "Zombie", "The Cranberries")], from: link(2))
        discover.remember([tab(12, "Riptide", "Vance Joy"), tab(11, "Zombie", "The Cranberries")], from: link(1))
        var picks = discover.picks(library: library)
        precondition(picks.map(\.tab.title) == ["Zombie", "Riptide", "Creep"], "\(picks)")
        precondition(picks.map(\.because) == ["Hallelujah", "Hallelujah", "Wonderwall"], "motif : le plus joué, sans « (ver 2) » : \(picks)")

        // À égalité, le plus voté ; un morceau d'origine sorti de la bibliothèque compte encore une fois, sans motif.
        discover.remember([tab(13, "Peu Connu", "A", votes: 3), tab(14, "Connu", "B", votes: 900)], from: link(99))
        picks = discover.picks(library: library)
        precondition(picks.suffix(2).map(\.tab.title) == ["Connu", "Peu Connu"] && picks.last?.because == nil, "\(picks)")

        // Bibliothèque exclue : même numéro sous une autre forme de lien, autre version, accents, œ, ponctuation. Tabs non jouables aussi.
        let before = discover.forYou(library: library)
        discover.remember([
            TabInfo(url: "https://www.ultimate-guitar.com/tab/2", title: "Autre Titre", artist: "X", type: nil, version: nil, rating: nil, votes: nil),
            tab(20, "Hallelujah", "Jeff Buckley", votes: 58538), tab(21, "HALLELUJAH (Live)", "Jeff  Buckley"),
            tab(22, "Coeur de Loup", "Philippe Lafontaine"), tab(23, "Wonder-wall!", "oasis"),
            tab(24, "Solo", "Z", type: "Tabs"), tab(25, "Partition", "Z", type: "Official"),
        ], from: link(3))
        precondition(discover.forYou(library: library) == before, "\(discover.forYou(library: library))")
        // Même titre, autre artiste : ce n'est pas le même morceau. Sans artiste connu, le titre seul n'exclut rien.
        discover.remember([tab(30, "Hallelujah", "Leonard Cohen"), tab(31, "Lien Sans Artiste", "Quelqu'un")], from: link(98))
        precondition(Set(discover.forYou(library: library).map(\.title)).isSuperset(of: ["Hallelujah", "Lien Sans Artiste"]))

        // Doublons : deux versions sur une page = une ligne (la plus votée) et une seule apparition.
        discover.remember([tab(40, "Perfect", "Ed Sheeran", votes: 5), tab(41, "Perfect (ver 3)", "Ed Sheeran", votes: 50)], from: link(97))
        let perfect = discover.forYou(library: library).filter { $0.title.hasPrefix("Perfect") }
        precondition(perfect.map(\.url) == [link(41)], "\(perfect)")
        precondition(discover.forYou(library: library).first?.title == "Zombie")

        // Ajouté pendant la visite : même place avec la coche, puis parti à la visite suivante.
        library.addList([ImportedLink(url: link(11), title: "Zombie", artist: "The Cranberries")])
        let kept = discover.picks(library: library, keeping: [LibraryIndex.key(tab(11, "Zombie", "The Cranberries"))])
        precondition(kept.first?.tab.title == "Zombie" && kept.first?.owned?.url == link(11))
        precondition(!discover.forYou(library: library).contains { $0.title == "Zombie" })

        // Une page revenue vide n'efface rien ; tout se relit au lancement suivant, hors du dossier synchronisé et sauvegardé.
        let all = discover.forYou(library: library)
        discover.remember([], from: link(2))
        precondition(discover.forYou(library: library) == all)
        precondition(Discover().forYou(library: library) == all, "relu à l'identique")
        precondition(!FileManager.default.fileExists(atPath: URL.documentsDirectory.appending(path: "decouvrir.json").path()))

        // « Trouver des morceaux » : cinq au plus, les plus joués d'abord, 2 s d'écart, jamais une page déjà lue.
        let loader = UGLoader()
        for id in 50...56 {
            library.store(url: link(id), title: "Titre \(id)", artist: "Artiste \(id)", text: "la")
            for _ in 0..<(id - 40) { library.markPlayed(library.song(matching: link(id))!) }
        }
        loader.pages[link(56)] = .success([tab(60, "Nouveau", "N")])
        loader.pages[link(55)] = .failure(LoadError.noText)
        loader.pages[link(54)] = .failure(LoadError.failed)
        await discover.findMore(library: library, loader: loader)
        precondition(loader.asked == (52...56).reversed().map(link), "\(loader.asked)")
        precondition(zip(loader.askedAt, loader.askedAt.dropFirst()).allSatisfy { $1.timeIntervalSince($0) >= 1.9 })
        precondition(discover.progress == nil && discover.searchFailure == nil, "un échec isolé n'arrête rien")
        precondition(discover.forYou(library: library).first?.title == "Nouveau")

        // Vérification demandée : arrêt net, page à ouvrir, et ce morceau sera redemandé.
        loader.asked = []
        loader.pages[link(51)] = .failure(LoadError.needsBrowser)
        await discover.findMore(library: library, loader: loader)
        precondition(loader.asked == [link(51)], "\(loader.asked)")
        precondition(discover.searchFailure?.error == .needsBrowser && discover.searchFailure?.page?.absoluteString == link(51))
        precondition(discover.canFindMore(library: library))

        // Réseau coupé : arrêt au deuxième échec, sans écarter les morceaux.
        loader.asked = []
        for id in [50, 51] { loader.pages[link(id)] = .failure(URLError(.notConnectedToInternet)) }
        await discover.findMore(library: library, loader: loader)
        precondition(loader.asked == [link(51), link(50)] && discover.searchFailure?.error == .failed, "\(loader.asked)")
        // Annuler : rien de plus n'est demandé, pas d'erreur affichée.
        loader.asked = []
        loader.pages = [:]
        async let search: Void = discover.findMore(library: library, loader: loader)
        try? await Task.sleep(for: .seconds(0.5))
        precondition(discover.progress?.total == 2 && discover.progress?.done == 1, "\(String(describing: discover.progress))")
        discover.cancelSearch()
        await search
        precondition(loader.asked == [link(51)] && discover.progress == nil && discover.searchFailure == nil)

        // Classement : gardé pour la journée, actualisé sur demande, l'ancien conservé si UG ne répond plus.
        loader.asked = []
        precondition(discover.state(of: .topFrance) == nil)
        await discover.load(.topFrance, loader: loader)
        precondition(discover.state(of: .topFrance) == .failed(.failed))
        loader.top = .success([tab(70, "Un", "U"), tab(71, "Deux", "D")])
        await discover.load(.topFrance, loader: loader)
        await discover.load(.topFrance, loader: loader)
        precondition(loader.asked.count == 2 && discover.state(of: .topFrance) == .ready, "\(loader.asked)")
        loader.top = .failure(LoadError.timedOut)
        await discover.load(.topFrance, loader: loader, force: true)
        precondition(discover.state(of: .topFrance) == .failed(.timedOut) && discover.savedChart(.topFrance)?.tabs.count == 2)
        precondition(Discover().savedChart(.topFrance)?.tabs.map(\.title) == ["Un", "Deux"])
        precondition(Discover().state(of: .genre(14, name: "Pop")) == nil)

        print("Découvrir : tout est bon")
    }
}
