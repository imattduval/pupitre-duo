// Test autonome de MyPlaylists (ordre, épinglées, rangement, copie UG, fichier illisible), sur Mac, dans un dossier jetable :
// xcrun swiftc -enable-bare-slash-regex Pupitre/Chords.swift Pupitre/Library.swift Pupitre/WorkList.swift Pupitre/Concerts.swift Pupitre/MyPlaylists.swift tools/test-mesplaylists.swift -o test-mesplaylists && CFFIXED_USER_HOME="$(mktemp -d)" ./test-mesplaylists
import Foundation

// Library.addList le demande ; le vrai vit dans BrowserView.swift, qui tire WebKit.
struct ImportedLink: Decodable {
    let url: String
    let title: String
    let artist: String
}

// Plusieurs fichiers compilés ensemble : le code de premier niveau n'est permis que dans main.swift, d'où @main.
@main enum TestMesPlaylists {
    @MainActor static func main() {
        // Library() et MyPlaylists() écrivent dans Documents : jamais celui du Mac.
        let resolve = { (path: String) in (path as NSString).resolvingSymlinksInPath }
        precondition(ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"].map(resolve) == resolve(NSHomeDirectory()),
                     "lancer avec CFFIXED_USER_HOME=\"$(mktemp -d)\"")
        try! FileManager.default.createDirectory(at: URL.documentsDirectory, withIntermediateDirectories: true)
        // Volatile : évite que Library() écrive une préférence dans le vrai dossier du Mac.
        UserDefaults.standard.register(defaults: ["taille.140": true])

        let file = URL.documentsDirectory.appending(path: "mes-playlists.json")
        let work = MyPlaylists.workKey
        let c1 = Concert(id: UUID(), name: "Mariage", urls: [])

        // Copie UG : une fois, morceaux reliés par leur numéro, À travailler épinglée en tête.
        let library = Library()
        library.addList([ImportedLink(url: "https://tabs.ultimate-guitar.com/tab/x/zebre-chords-3", title: "Zèbre", artist: ""),
                         ImportedLink(url: "https://tabs.ultimate-guitar.com/tab/x/avril-chords-1", title: "Avril", artist: ""),
                         ImportedLink(url: "https://tabs.ultimate-guitar.com/tab/x/mai-chords-2", title: "Mai", artist: "")])
        let store = MyPlaylists()
        store.seedIfNeeded(from: [Playlist(name: "SET", ids: [3, 1, 99]), Playlist(name: "Vide", ids: [])], library: library)
        precondition(store.lists.map(\.name) == ["SET", "Vide"])
        precondition(store.lists[0].urls.count == 2, "le morceau 99 absent de la bibliothèque n'est pas copié")
        precondition(store.playlist(store.lists[0], in: library).ids == [1, 3], "triée de A à Z : Avril puis Zèbre")
        store.seedIfNeeded(from: [Playlist(name: "SET", ids: [3])], library: library)
        precondition(store.lists.count == 2, "seedIfNeeded ne copie qu'une fois")
        let set = MyPlaylists.listKey(store.lists[0].id), vide = MyPlaylists.listKey(store.lists[1].id)
        let concert = MyPlaylists.concertKey(c1.id)
        precondition(store.orderedKeys(concerts: [c1]) == [work, set, vide, concert])

        // Rangement : l'autre forme du lien compte comme le même morceau.
        let other = "https://www.ultimate-guitar.com/tab/zebre-3"
        precondition(store.contains(other, in: store.lists[0].id))
        precondition(store.lists(containing: other).map(\.name) == ["SET"])
        store.toggle(other, in: store.lists[0].id)
        precondition(!store.contains("https://tabs.ultimate-guitar.com/tab/x/zebre-chords-3", in: store.lists[0].id))
        store.toggle(other, in: store.lists[1].id)
        precondition(store.lists(containing: other).map(\.name) == ["Vide"])

        // Glisser : dans la zone des autres, puis hors de sa zone (revient au bord).
        store.move(fromOffsets: [3], toOffset: 1, concerts: [c1])
        precondition(store.orderedKeys(concerts: [c1]) == [work, concert, set, vide])
        store.move(fromOffsets: [3], toOffset: 0, concerts: [c1])
        precondition(store.orderedKeys(concerts: [c1]) == [work, vide, concert, set], "une non-épinglée reste sous les épinglées")

        // Épingler : dernière des épinglées ; désépingler : première des autres.
        store.togglePin(set)
        precondition(store.orderedKeys(concerts: [c1]) == [work, set, vide, concert])
        store.togglePin(work)
        precondition(store.orderedKeys(concerts: [c1]) == [set, work, vide, concert])
        store.move(fromOffsets: [0], toOffset: 4, concerts: [c1])
        precondition(store.orderedKeys(concerts: [c1]) == [set, work, vide, concert], "une épinglée reste dans les épinglées")

        // Nouvelle liste à la fin ; concert disparu retiré, son épingle aussi au prochain glisser.
        store.togglePin(concert)
        let neuve = MyPlaylists.listKey(store.create(name: "Neuve", with: other).id)
        precondition(store.orderedKeys(concerts: [c1]) == [set, concert, work, vide, neuve])
        precondition(store.orderedKeys(concerts: []) == [set, work, vide, neuve])
        store.move(fromOffsets: [3], toOffset: 2, concerts: [])
        precondition(!store.pinned.contains(concert) && store.orderedKeys(concerts: []) == [set, work, neuve, vide])
        store.delete(store.lists[1].id)
        precondition(store.orderedKeys(concerts: []) == [set, work, neuve] && !store.order.contains(vide))
        store.rename(store.lists[0].id, to: "Soirée")

        // Relu tel quel depuis le fichier, sans nouvelle copie UG.
        let reread = MyPlaylists()
        reread.seedIfNeeded(from: [Playlist(name: "SET", ids: [3])], library: library)
        precondition(reread.lists == store.lists && reread.order == store.order && reread.pinned == store.pinned)
        precondition(reread.lists.map(\.name) == ["Soirée", "Neuve"])

        // Fichier illisible : intact au lancement (pas de copie UG), mis de côté au premier changement.
        try! Data("pas du json".utf8).write(to: file)
        let broken = MyPlaylists()
        broken.seedIfNeeded(from: [Playlist(name: "SET", ids: [3])], library: library)
        precondition(broken.lists.isEmpty && (try! String(contentsOf: file, encoding: .utf8)) == "pas du json")
        broken.create(name: "Après", with: nil)
        let aside = try! FileManager.default.contentsOfDirectory(atPath: URL.documentsDirectory.path())
            .filter { $0.hasPrefix("mes-playlists.json.illisible-") }
        precondition(aside.count == 1, "l'ancien fichier est gardé à part")
        precondition(MyPlaylists().lists.map(\.name) == ["Après"])

        // Ancienne version : ses playlists et concerts favoris (par nom) sont épinglés après À travailler, une seule fois.
        try! FileManager.default.removeItem(at: file)
        let old = MyPlaylists()
        old.seedIfNeeded(from: [Playlist(name: "SET", ids: [3]), Playlist(name: "Vide", ids: [])], library: library)
        // Volatile comme plus haut : CFFIXED_USER_HOME ne détourne pas les préférences, un set() écrirait dans celles du Mac.
        UserDefaults.standard.register(defaults: [MyPlaylists.oldPinsKey: "Vide\nHistorique\nConcert : Mariage"])
        old.importOldPins(concerts: [c1])
        let oldSet = MyPlaylists.listKey(old.lists[0].id), oldVide = MyPlaylists.listKey(old.lists[1].id)
        precondition(old.orderedKeys(concerts: [c1]) == [work, oldVide, concert, oldSet])
        precondition(old.pinned == [work, oldVide, concert], "Historique n'a pas d'équivalent : ignoré")
        old.importOldPins(concerts: [c1])
        precondition(old.orderedKeys(concerts: [c1]) == [work, oldVide, concert, oldSet], "une reprise de plus ne change rien")
        precondition(MyPlaylists().pinned == old.pinned, "épingles enregistrées")
        print("ok")
    }
}
