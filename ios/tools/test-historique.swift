// Test autonome de l'historique par jour (Library.historyDays et ecoutes.json), sur Mac, dans un dossier jetable :
// xcrun swiftc -enable-bare-slash-regex Pupitre/Chords.swift Pupitre/Library.swift tools/test-historique.swift -o test-historique && CFFIXED_USER_HOME="$(mktemp -d)" ./test-historique
import Foundation

// Library.addList le demande ; le vrai vit dans BrowserView.swift, qui tire WebKit.
struct ImportedLink: Decodable {
    let url: String
    let title: String
    let artist: String
}

// Plusieurs fichiers compilés ensemble : le code de premier niveau n'est permis que dans main.swift, d'où @main.
@main enum TestHistorique {
    struct HistoryFile: Codable {
        var playedAt: [String: Date]
        var counts: [String: Int]
        var legacy: [String]?
    }

    static func main() {
        // Library() écrit dans Documents : jamais celui du Mac.
        let resolve = { (path: String) in (path as NSString).resolvingSymlinksInPath }
        precondition(ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"].map(resolve) == resolve(NSHomeDirectory()),
                     "lancer avec CFFIXED_USER_HOME=\"$(mktemp -d)\"")
        let folder = URL.documentsDirectory
        try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // Volatile : évite que Library() écrive une préférence dans le vrai dossier du Mac.
        UserDefaults.standard.register(defaults: ["taille.140": true])

        func write<T: Encodable>(_ value: T, _ name: String) { try! JSONEncoder().encode(value).write(to: folder.appending(path: name)) }
        func text(_ name: String) -> String? { try? String(contentsOf: folder.appending(path: name), encoding: .utf8) }
        func journal() -> [String: [Date]] { try! JSONDecoder().decode([String: [Date]].self, from: Data(text("ecoutes.json")!.utf8)) }
        /// « Avril@0 » : le morceau et son jour, compté en jours avant aujourd'hui.
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: .now)
        func at(_ daysAgo: Int, _ hour: Int) -> Date {
            calendar.date(bySettingHour: hour, minute: 0, second: 0, of: calendar.date(byAdding: .day, value: -daysAgo, to: today)!)!
        }
        func rows(_ library: Library) -> [[String]] {
            library.historyDays.map { day in
                precondition(day.entries.allSatisfy { calendar.startOfDay(for: $0.date) == day.day }, "écoute rangée dans un autre jour")
                return ["\(calendar.dateComponents([.day], from: day.day, to: today).day!)"] + day.entries.map(\.song.title)
            }
        }

        let ug = "https://tabs.ultimate-guitar.com/tab/x/"
        let a = ug + "avril-chords-101", aOther = "https://www.ultimate-guitar.com/tab/101"
        let b = ug + "bleu-chords-102", c = ug + "ciel-chords-103"
        write([Song(url: a, title: "Avril", artist: ""), Song(url: b, title: "Bleu", artist: ""), Song(url: c, title: "Ciel", artist: "")],
              "bibliotheque.json")
        write(HistoryFile(playedAt: [a: at(2, 10), b: at(2, 11)], counts: [a: 4, b: 1], legacy: []), "historique.json")

        // Reprise : sans journal, les dates déjà connues y entrent, et elles y sont écrites.
        var library = Library()
        precondition(rows(library) == [["2", "Bleu", "Avril"]], "reprise de playedAt : \(rows(library))")
        precondition(journal() == [a: [at(2, 10)], b: [at(2, 11)]], "reprise écrite")
        let resumed = text("ecoutes.json")
        library = Library()
        precondition(text("ecoutes.json") == resumed, "rien à reprendre : fichier pas réécrit (la synchro croirait à un changement)")

        // Rejoué aujourd'hui, deux fois : une ligne aujourd'hui, à la dernière écoute, et toujours sa ligne d'avant.
        library.markPlayed(library.songs[0])
        library.markPlayed(library.songs[2])
        let ids = library.historyDays[0].entries.map(\.id)
        library.markPlayed(library.songs[0])
        precondition(rows(library) == [["0", "Avril", "Ciel"], ["2", "Bleu", "Avril"]], "rejoué : présent aux deux dates : \(rows(library))")
        precondition(library.historyDays[0].entries[0].date == library.playedAt[a], "heure de la dernière écoute du jour")
        precondition(library.historyDays[0].entries.map(\.id) == ids.reversed(), "même ligne quand il est rejoué")
        let all = library.historyDays.flatMap { $0.entries.map(\.id) }
        precondition(Set(all).count == all.count, "un id par jour et par morceau")
        precondition(library.playCounts[a] == 6 && journal()[a]?.count == 3, "compteur et journal")
        // Suivant et les suggestions : chaque morceau une seule fois.
        precondition(library.songs(in: library.history).map(\.title) == ["Avril", "Ciel", "Bleu"], "history inchangé")
        precondition(rows(Library()) == rows(library), "relu tel quel")

        // Écoutes venues de l'autre appareil : ancienne version (historique.json seul), et autre forme de lien.
        write(HistoryFile(playedAt: [a: library.playedAt[a]!, b: at(1, 9), c: library.playedAt[c]!, aOther: at(1, 8)],
                          counts: [a: 6, b: 2, c: 1, aOther: 1], legacy: []), "historique.json")
        library = Library()
        precondition(rows(library) == [["0", "Avril", "Ciel"], ["1", "Bleu", "Avril"], ["2", "Bleu", "Avril"]], "écoutes de l'autre appareil : \(rows(library))")

        // Supprimé : ses dates partent sous toutes ses formes de lien, et ne reviennent pas au chargement.
        library.remove(library.songs[0])
        precondition(rows(library) == [["0", "Ciel"], ["1", "Bleu"], ["2", "Bleu"]] && Set(journal().keys) == [b, c], "supprimé : \(rows(library))")
        library = Library()
        precondition(Set(journal().keys) == [b, c] && library.playedAt[aOther] == nil, "supprimé : rien ne revient au chargement")

        // Bibliothèque remplacée (restauration, synchro) : l'ancienne n'écrit plus rien.
        let kept = text("ecoutes.json")
        library.isRetired = true
        library.markPlayed(library.songs[0])
        precondition(text("ecoutes.json") == kept, "ancienne bibliothèque : rien d'écrit")

        // Fichier illisible : intact au démarrage, mis de côté à la première écoute.
        try! Data("{abîmé".utf8).write(to: folder.appending(path: "ecoutes.json"))
        library = Library()
        precondition(text("ecoutes.json") == "{abîmé" && rows(library) == [["0", "Ciel"], ["1", "Bleu"]], "illisible : pas écrasé au démarrage")
        library.markPlayed(library.songs[0])
        precondition(text("ecoutes.json.illisible") == "{abîmé" && journal()[b]?.count == 2, "illisible : mis de côté")

        // Voyage, app ouverte : 20:00 à Paris reste le même jour à New York (14:00), pas la veille.
        let system = NSTimeZone.default
        NSTimeZone.default = TimeZone(identifier: "Europe/Paris")!
        let evening = ISO8601DateFormatter().date(from: "2026-12-23T19:00:00Z")!
        write([b: [evening]], "ecoutes.json")
        write(HistoryFile(playedAt: [b: evening], counts: [b: 1], legacy: []), "historique.json")
        library = Library()
        NSTimeZone.default = TimeZone(identifier: "America/New_York")!
        NotificationCenter.default.post(name: .NSSystemTimeZoneDidChange, object: nil)
        let travelled = library.historyDays.map(\.day)
        precondition(travelled == [Calendar.current.startOfDay(for: evening)]
                        && Calendar.current.component(.day, from: travelled[0]) == 23, "fuseau changé : \(travelled)")
        NSTimeZone.default = system

        print("ok")
    }
}
