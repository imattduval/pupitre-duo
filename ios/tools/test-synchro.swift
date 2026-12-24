// Test autonome de SyncMerge (fusion iPhone ↔ iPad), sur Mac :
// xcrun swiftc Pupitre/SyncMerge.swift tools/test-synchro.swift -o test-synchro && ./test-synchro
import Foundation

// Copies des formats de l'app, encodées par JSONEncoder par défaut comme les stores (dates = secondes depuis 2001).
struct Song: Codable, Equatable {
    var url: String
    var title: String
    var artist: String
    var type: String?
    var language: String?
    var text: String?
    var transpose = 0
    var speed: Double = 30
    var lyricsSpeed: Double?
    var chordsSpeed: Double?
    var scale: Double = 1.4
    var originalVoice: String?
    var note: String?
    var color: String?
    var settingsAt: Date?
}

struct HistoryFile: Codable, Equatable {
    var playedAt: [String: Date]
    var counts: [String: Int]
    var legacy: [String]?
}

struct Mood: Codable, Equatable {
    var energy: Int
    var tags: [String]
}

struct Transitions: Codable, Equatable {
    var counts: [String: [String: Int]] = [:]
    var last: String?
    var lastAt: Date?
}

struct UserList: Codable { var id: UUID; var name: String; var urls: [String] }
struct SavedLists: Codable { var lists: [UserList]; var order: [String]; var pinned: Set<String>; var seeded: Bool }
struct Concert: Codable { var id: UUID; var name: String; var urls: [String] }

func json<T: Encodable>(_ value: T) -> String { String(decoding: try! JSONEncoder().encode(value), as: UTF8.self) }
func decode<T: Decodable>(_ type: T.Type, _ text: String?) -> T { try! JSONDecoder().decode(type, from: Data(text!.utf8)) }
func t(_ seconds: Double) -> Date { Date(timeIntervalSinceReferenceDate: seconds) }

func snap(_ device: String, _ files: [String: String], modified: [String: Double] = [:],
          defaults: [String: String] = [:], date: Double = 0) -> SyncSnapshot {
    SyncSnapshot(version: 1, date: t(date), deviceID: device, deviceName: device, files: files,
                 modified: modified.mapValues(t), defaults: defaults)
}

@main enum TestSynchro {
    static func main() {
        let ug = "https://tabs.ultimate-guitar.com/tab/x/"
        let a = ug + "avril-chords-101", aOther = "https://www.ultimate-guitar.com/tab/101"
        let b = ug + "bleu-chords-102", c = ug + "ciel-chords-103", d = ug + "dune-chords-104"
        let e = ug + "ete-chords-105", f = ug + "fleuve-chords-106"

        // Le format réel des dates : un nombre de secondes depuis 2001, pas une chaîne.
        precondition(json(HistoryFile(playedAt: [a: t(100)], counts: [:])).contains("\"\(a.replacingOccurrences(of: "/", with: "\\/"))\":100"))

        // Côté iPhone (local) et côté iPad (distant, fichier bibliothèque plus récent : il vient d'être écrit au lancement).
        let localSongs = [
            Song(url: a, title: "Avril", artist: "X", language: "Français", text: "paroles A", transpose: 2, note: "capo 2"),
            Song(url: b, title: "Bleu", artist: "Y"),
            Song(url: d, title: "Dune", artist: "Z", transpose: 3, speed: 40, note: "doucement"),
            Song(url: e, title: "Été", artist: "Z"),
            Song(url: f, title: "Fleuve", artist: "Z", transpose: 5, speed: 45, lyricsSpeed: 20),
        ]
        let remoteSongs = [
            Song(url: aOther, title: "Avril", artist: "X"),
            Song(url: c, title: "Ciel", artist: "W", language: "Anglais", text: "paroles C"),
            Song(url: d, title: "Dune", artist: "Z", transpose: -1, speed: 50),
            Song(url: e, title: "Été", artist: "Z", transpose: 4),
            Song(url: f, title: "Fleuve", artist: "Z"),
        ]
        var remoteSongDict = try! JSONSerialization.jsonObject(with: Data(json(remoteSongs).utf8)) as! [[String: Any]]
        remoteSongDict[1]["futur"] = ["champ": "inconnu"]
        let remoteLibrary = String(decoding: try! JSONSerialization.data(withJSONObject: remoteSongDict), as: UTF8.self)

        let localHistory = HistoryFile(playedAt: [a: t(100), d: t(300), f: t(500)], counts: [a: 3, d: 1, f: 7], legacy: [b])
        var remoteHistoryDict = try! JSONSerialization.jsonObject(with: Data(json(
            HistoryFile(playedAt: [aOther: t(200), d: t(400), c: t(50)], counts: [aOther: 1, d: 5, c: 2], legacy: [c])).utf8)) as! [String: Any]
        remoteHistoryDict["extra"] = 42

        let localMoods = [a: Mood(energy: 2, tags: ["calme"]), d: Mood(energy: 4, tags: ["intense"])]
        let remoteMoods = [c: Mood(energy: 5, tags: ["festif"]), d: Mood(energy: 1, tags: ["rêveur"])]

        let localTransitions = Transitions(counts: [a: [b: 2, c: 1]], last: b, lastAt: t(900))
        let remoteTransitions = Transitions(counts: [a: [b: 1, d: 4], c: [a: 1]], last: d, lastAt: t(950))

        let lists = SavedLists(lists: [UserList(id: UUID(), name: "Soirée", urls: [a, b])],
                               order: ["travail", "liste:1"], pinned: ["travail", "liste:1"], seeded: true)
        let listsText = json(lists)
        let listsReordered = String(decoding: try! JSONSerialization.data(
            withJSONObject: try! JSONSerialization.jsonObject(with: Data(listsText.utf8)), options: [.sortedKeys, .prettyPrinted]), as: UTF8.self)

        let local = snap("iPhone", [
            "bibliotheque.json": json(localSongs),
            "historique.json": json(localHistory),
            "ambiances.json": json(localMoods),
            "enchainements.json": json(localTransitions),
            "favoris.json": json([a, b]),
            "a-travailler.json": json([d]),
            "mes-playlists.json": listsText,
            "seulement-ici.json": "{\"x\":1}",
        ], modified: ["bibliotheque.json": 1000, "historique.json": 1000, "ambiances.json": 1000,
                      "enchainements.json": 1000, "favoris.json": 1000, "a-travailler.json": 1000, "mes-playlists.json": 1000],
           defaults: ["playlist.ouverte": "Historique", "commun": "iphone"], date: 2000)

        let remote = snap("iPad", [
            "bibliotheque.json": remoteLibrary,
            "historique.json": String(decoding: try! JSONSerialization.data(withJSONObject: remoteHistoryDict), as: UTF8.self),
            "ambiances.json": json(remoteMoods),
            "enchainements.json": json(remoteTransitions),
            "favoris.json": json([c]),
            "a-travailler.json": json([d]),
            "mes-playlists.json": listsReordered,
            "concerts.json": json([Concert(id: UUID(), name: "Mariage", urls: [a]), Concert(id: UUID(), name: "Bar", urls: [])]),
            "../evasion.json": "[]",
            "nouveau.json": "{\"plus tard\":true}",
        ], modified: ["bibliotheque.json": 3000, "historique.json": 3000, "ambiances.json": 3000,
                      "enchainements.json": 500, "favoris.json": 3000, "a-travailler.json": 500, "mes-playlists.json": 3000,
                      "concerts.json": 3000],
           defaults: ["commun": "ipad", "autre": "1"], date: 1500)

        let merged = SyncMerge.merge(local: local, remote: remote, preference: .newest)

        // Union des morceaux, paroles d'un seul côté gardées, lien local conservé ; ordre : celui de l'autre appareil, puis nos ajouts
        // (les deux appareils retombent sur le même ordre, sinon ils se renverraient la bibliothèque sans fin).
        let songs = decode([Song].self, merged.files["bibliotheque.json"])
        precondition(songs.map(\.url) == [a, c, d, e, f, b], "union des morceaux : \(songs.map(\.url))")
        let songA = songs[0], songC = songs[1], songD = songs[2], songE = songs[3], songF = songs[4]
        // A : l'iPad n'a ni paroles ni note : celles de l'iPhone restent ; son ton par défaut ne remplace pas le vrai réglage.
        precondition(songA.text == "paroles A" && songA.language == "Français" && songA.note == "capo 2", "paroles d'un côté")
        precondition(songA.transpose == 2, "réglage gardé face à une valeur par défaut, même ouvert plus tard ailleurs")
        precondition(songC.text == "paroles C" && songC.language == "Anglais", "morceau d'un seul côté")
        // D : réglé des deux côtés sans date → le fichier le plus récent (iPad) ; sa note absente → celle de l'iPhone.
        precondition(songD.transpose == -1 && songD.speed == 50 && songD.note == "doucement", "réglages du plus récent")
        // E : réglé sur l'iPad seulement.
        precondition(songE.transpose == 4, "réglage d'un seul côté")
        // F : réglé sur l'iPhone seulement → l'iPad neuf (défauts, fichier plus récent) ne remet rien à zéro.
        precondition(songF.transpose == 5 && songF.speed == 45 && songF.lyricsSpeed == 20, "appareil neuf sans effet")
        let rawSongs = try! JSONSerialization.jsonObject(with: Data(merged.files["bibliotheque.json"]!.utf8)) as! [[String: Any]]
        precondition((rawSongs[1]["futur"] as? [String: String]) == ["champ": "inconnu"], "champ inconnu d'un morceau gardé")

        // Historique : dates et compteurs au maximum, anciens morceaux unis, champ inconnu gardé.
        let history = decode(HistoryFile.self, merged.files["historique.json"])
        precondition(history.playedAt == [a: t(100), aOther: t(200), d: t(400), f: t(500), c: t(50)], "historique max")
        precondition(history.counts == [a: 3, aOther: 1, d: 5, f: 7, c: 2], "compteurs max")
        precondition(Set(history.legacy ?? []) == [b, c], "legacy uni")
        let rawHistory = try! JSONSerialization.jsonObject(with: Data(merged.files["historique.json"]!.utf8)) as! [String: Any]
        precondition(rawHistory["extra"] as? Int == 42, "champ inconnu de l'historique gardé")
        precondition(!merged.files["historique.json"]!.contains("3.0"), "compteurs restés entiers")

        // Ambiances : union, le fichier le plus récent (iPad) l'emporte sur D.
        precondition(decode([String: Mood].self, merged.files["ambiances.json"])
                     == [a: Mood(energy: 2, tags: ["calme"]), c: Mood(energy: 5, tags: ["festif"]), d: Mood(energy: 1, tags: ["rêveur"])],
                     "ambiances")

        // Enchaînements : max par paire, dernier morceau du côté le plus tardif (950).
        precondition(decode(Transitions.self, merged.files["enchainements.json"])
                     == Transitions(counts: [a: [b: 2, c: 1, d: 4], c: [a: 1]], last: d, lastAt: t(950)), "enchaînements")

        // Fichiers d'un seul côté gardés, nom dangereux écarté.
        precondition(merged.files["seulement-ici.json"] == "{\"x\":1}" && merged.files["nouveau.json"] == "{\"plus tard\":true}"
                     && merged.files["concerts.json"] == remote.files["concerts.json"], "fichier d'un seul côté")
        precondition(merged.files["../evasion.json"] == nil, "nom de fichier hors de Documents")

        // Non fusionnables : le plus récent l'emporte ; réglages : l'instantané le plus récent (iPhone, 2000 > 1500), union des clés.
        precondition(merged.files["favoris.json"] == json([c]), "favoris : le plus récent")
        precondition(merged.defaults == ["playlist.ouverte": "Historique", "commun": "iphone", "autre": "1"], "réglages")
        precondition(merged.deviceID == "iPhone" && merged.date == t(2000), "identité et date")

        // conflicts() : favoris diffèrent ; a-travailler identique ; mes-playlists même contenu mis en forme autrement ; fusionnables exclus.
        precondition(SyncMerge.conflicts(local: local, remote: remote) == ["favoris.json"],
                     "conflits : \(SyncMerge.conflicts(local: local, remote: remote))")

        // Choix de l'utilisateur.
        let keepLocal = SyncMerge.merge(local: local, remote: remote, preference: .local)
        let keepRemote = SyncMerge.merge(local: local, remote: remote, preference: .remote)
        precondition(keepLocal.files["favoris.json"] == json([a, b]) && keepLocal.defaults["commun"] == "iphone", ".local")
        precondition(keepRemote.files["favoris.json"] == json([c]) && keepRemote.defaults["commun"] == "ipad", ".remote")
        precondition(keepLocal.files["concerts.json"] != nil && keepRemote.files["seulement-ici.json"] != nil, "choix sans effacer l'autre côté")
        // Les fusionnables restent fusionnés sans perte quel que soit le choix.
        precondition(decode([Song].self, keepRemote.files["bibliotheque.json"]).count == 6
                     && decode([Song].self, keepLocal.files["bibliotheque.json"]).count == 6, "fusionnables toujours unis")

        // Un fichier abîmé ne remplace jamais un fichier lisible, même plus récent.
        var broken = remote
        broken.files["favoris.json"] = "{pas du json"
        precondition(SyncMerge.merge(local: local, remote: broken, preference: .newest).files["favoris.json"] == json([a, b]), "fichier abîmé")
        precondition(SyncMerge.merge(local: local, remote: broken, preference: .remote).files["favoris.json"] == json([a, b]), "fichier abîmé choisi")

        // Idempotence : refusionner le résultat avec le même distant, ou avec lui-même, ne change rien.
        precondition(SyncMerge.merge(local: merged, remote: remote, preference: .newest) == merged, "idempotence (distant)")
        precondition(SyncMerge.merge(local: merged, remote: merged, preference: .newest) == merged, "idempotence (soi-même)")
        precondition(SyncMerge.merge(local: local, remote: remote, preference: .newest) == merged, "fonction pure")
        // Le distant renvoie le résultat poussé : l'iPad retrouve exactement la même chose.
        let back = SyncMerge.merge(local: remote, remote: merged, preference: .newest)
        precondition(decode([Song].self, back.files["bibliotheque.json"]).map(\.url) == [aOther, c, d, e, f, b], "aller-retour")
        precondition(decode(HistoryFile.self, back.files["historique.json"]).counts == history.counts, "aller-retour historique")

        // Même contenu mis en forme autrement : le texte local est rendu tel quel (l'app ne recharge rien).
        var reformatted = local
        reformatted.files["bibliotheque.json"] = String(decoding: try! JSONSerialization.data(
            withJSONObject: try! JSONSerialization.jsonObject(with: Data(local.files["bibliotheque.json"]!.utf8)),
            options: [.prettyPrinted, .sortedKeys]), as: UTF8.self)
        reformatted.modified["bibliotheque.json"] = t(9999)
        precondition(SyncMerge.merge(local: local, remote: reformatted, preference: .newest).files["bibliotheque.json"]
                     == local.files["bibliotheque.json"], "pas de changement fantôme")

        // Un côté vide : on retrouve l'autre.
        let empty = snap("neuf", [:], date: 0)
        let fromEmpty = SyncMerge.merge(local: empty, remote: remote, preference: .newest)
        precondition(fromEmpty.files == remote.files.filter { $0.key != "../evasion.json" } && fromEmpty.defaults == remote.defaults,
                     "local vide")
        let toEmpty = SyncMerge.merge(local: local, remote: empty, preference: .newest)
        precondition(toEmpty.files == local.files && toEmpty.defaults == local.defaults && toEmpty.modified == local.modified, "distant vide")
        precondition(SyncMerge.conflicts(local: empty, remote: remote).isEmpty, "rien en conflit avec un appareil vide")

        // Résumé du premier rendez-vous.
        precondition(SyncMerge.summary(local) == "2 favoris · 11 écoutes · 1 parole chargée · 1 playlist · 0 concert",
                     "résumé : \(SyncMerge.summary(local))")
        precondition(SyncMerge.summary(remote) == "1 favori · 8 écoutes · 1 parole chargée · 1 playlist · 2 concerts",
                     "résumé : \(SyncMerge.summary(remote))")

        // MARK: Réglages datés (premier rendez-vous)
        // Le Duo a réglé u il y a deux jours (sans date : version d'avant) ; l'iPad l'a rouvert hier au ton d'origine.
        let duoSong = snap("iPhone", ["bibliotheque.json": json([Song(url: a, title: "Avril", artist: "X", transpose: 3, speed: 45, scale: 2.0)]),
                                      "historique.json": json(HistoryFile(playedAt: [a: t(100)], counts: [a: 1]))],
                           modified: ["bibliotheque.json": 100, "historique.json": 100])
        let padSong = snap("iPad", ["bibliotheque.json": json([Song(url: a, title: "Avril", artist: "X")]),
                                    "historique.json": json(HistoryFile(playedAt: [a: t(900)], counts: [a: 1]))],
                           modified: ["bibliotheque.json": 900, "historique.json": 900])
        for preference in [SyncMerge.Preference.newest, .local, .remote] {
            let onPad = decode([Song].self, SyncMerge.merge(local: padSong, remote: duoSong, preference: preference).files["bibliotheque.json"])[0]
            precondition(onPad.transpose == 3 && onPad.speed == 45 && onPad.scale == 2.0, "ouvert plus tard au ton d'origine : réglages gardés (\(preference))")
        }
        // Remis exprès au ton d'origine (daté) : ce choix l'emporte ; un côté sans date ne remplace jamais un réglage daté.
        var padReset = padSong
        padReset.files["bibliotheque.json"] = json([Song(url: a, title: "Avril", artist: "X", settingsAt: t(950))])
        precondition(decode([Song].self, SyncMerge.merge(local: duoSong, remote: padReset, preference: .local).files["bibliotheque.json"])[0].transpose == 0,
                     "réglage daté l'emporte")
        var duoDated = duoSong
        duoDated.files["bibliotheque.json"] = json([Song(url: a, title: "Avril", artist: "X", transpose: 3, settingsAt: t(50))])
        precondition(decode([Song].self, SyncMerge.merge(local: duoDated, remote: padSong, preference: .remote).files["bibliotheque.json"])[0].transpose == 3,
                     "sans date, jamais par-dessus un réglage daté")

        // MARK: Couleur d'un morceau, avec un appareil resté à une version qui ne la connaît pas
        func colored(_ color: String?, _ at: Double) -> SyncSnapshot {
            snap("iPhone", ["bibliotheque.json": json([Song(url: a, title: "Avril", artist: "X", color: color, settingsAt: t(at))])], modified: ["bibliotheque.json": at])
        }
        func color(_ base: SyncSnapshot?, _ l: SyncSnapshot, _ r: SyncSnapshot) -> String? {
            decode([Song].self, SyncMerge.merge3(base: base, local: l, remote: r).files["bibliotheque.json"])[0].color
        }
        precondition(color(colored("bleu", 100), colored("bleu", 100), colored(nil, 100)) == "bleu", "l'ancienne version ne connaît pas la couleur : gardée")
        precondition(color(colored("bleu", 100), colored(nil, 100), colored("bleu", 100)) == "bleu", "idem dans l'autre sens")
        precondition(color(colored("bleu", 100), colored("rouge", 300), colored(nil, 200)) == "rouge", "idem quand les deux côtés ont changé")
        precondition(color(colored("bleu", 100), colored("", 200), colored("bleu", 100)) == "", "enlevée exprès")
        precondition(color(colored("bleu", 100), colored("", 200), colored(nil, 100)) == "", "enlevée exprès, face à l'ancienne version")
        precondition(color(colored("bleu", 100), colored("rouge", 200), colored("vert", 300)) == "vert", "la plus récente l'emporte")
        // Un morceau coloré supprimé sur un appareil reste supprimé.
        let emptied = snap("iPhone", ["bibliotheque.json": json([Song]())], modified: ["bibliotheque.json": 200])
        precondition(decode([Song].self, SyncMerge.merge3(base: colored("bleu", 100), local: emptied, remote: colored("bleu", 100)).files["bibliotheque.json"]).isEmpty, "supprimé, pas ramené par sa couleur")

        // MARK: Fusion à trois (base = dernier état commun)
        let concertID = UUID()
        let base = snap("iPhone", [
            "favoris.json": json([a, b]),
            "a-travailler.json": json([d]),
            "historique.json": json(HistoryFile(playedAt: [a: t(100)], counts: [a: 10], legacy: [b, c])),
            "bibliotheque.json": json([Song(url: a, title: "Avril", artist: "X", note: "capo 2"), Song(url: b, title: "Bleu", artist: "Y"),
                                       Song(url: d, title: "Dune", artist: "Z", transpose: 3, settingsAt: t(100))]),
            "concerts.json": json([Concert(id: concertID, name: "Mariage", urls: [a, b])]),
            "enchainements.json": json(Transitions(counts: [a: [b: 2]], last: b, lastAt: t(900))),
        ], modified: ["favoris.json": 100, "a-travailler.json": 100, "historique.json": 100, "bibliotheque.json": 100,
                      "concerts.json": 100, "enchainements.json": 100])
        // Le Duo, depuis : favori e ajouté et b retiré, 2 écoutes, note de A effacée, D supprimé, concert réordonné, anciens morceaux réécrits dans un autre ordre.
        var duo = base
        duo.files["favoris.json"] = json([a, e])
        duo.files["a-travailler.json"] = json([d, e])
        duo.files["historique.json"] = json(HistoryFile(playedAt: [a: t(1000)], counts: [a: 12], legacy: [c, b]))
        duo.files["bibliotheque.json"] = json([Song(url: a, title: "Avril", artist: "X"), Song(url: b, title: "Bleu", artist: "Y")])
        duo.files["concerts.json"] = json([Concert(id: concertID, name: "Mariage", urls: [b, a])])
        duo.files["enchainements.json"] = json(Transitions(counts: [a: [b: 4]], last: b, lastAt: t(1000)))
        duo.modified = duo.modified.mapValues { _ in t(1000) }
        // L'iPad, pendant ce temps : favori f, 3 écoutes, paroles de B chargées, concert renommé, un enchaînement, D retransposé.
        var pad = snap("iPad", base.files, modified: base.modified.mapValues { $0.timeIntervalSinceReferenceDate })
        pad.files["favoris.json"] = json([a, b, f])
        pad.files["a-travailler.json"] = json([d, f])
        pad.files["historique.json"] = json(HistoryFile(playedAt: [a: t(1100)], counts: [a: 13], legacy: [b, c]))
        pad.files["bibliotheque.json"] = json([Song(url: a, title: "Avril", artist: "X", note: "capo 2"),
                                               Song(url: b, title: "Bleu", artist: "Y", text: "paroles B"),
                                               Song(url: d, title: "Dune", artist: "Z", transpose: 3, settingsAt: t(100))])
        pad.files["concerts.json"] = json([Concert(id: concertID, name: "Mariage Léa", urls: [a, b])])
        pad.files["enchainements.json"] = json(Transitions(counts: [a: [b: 3]], last: a, lastAt: t(1100)))
        pad.modified = pad.modified.mapValues { _ in t(1100) }

        let both = SyncMerge.merge3(base: base, local: duo, remote: pad)
        precondition(decode([String].self, both.files["favoris.json"]) == [a, f, e], "favoris : ajouts des deux côtés, retrait appliqué")
        precondition(decode([String].self, both.files["a-travailler.json"]) == [d, f, e], "À travailler : ajouts des deux côtés")
        let history3 = decode(HistoryFile.self, both.files["historique.json"])
        precondition(history3.counts[a] == 15 && history3.playedAt[a] == t(1100), "écoutes additionnées : \(history3.counts)")
        precondition(Set(history3.legacy ?? []) == [b, c], "anciens morceaux : même ensemble")
        let songs3 = decode([Song].self, both.files["bibliotheque.json"])
        precondition(songs3.map(\.url) == [a, b], "morceau supprimé ici, inchangé là-bas : il ne revient pas")
        precondition(songs3[0].note == nil && songs3[1].text == "paroles B", "note effacée ici, paroles chargées là-bas")
        let concert3 = decode([Concert].self, both.files["concerts.json"])
        precondition(concert3.count == 1 && concert3[0].name == "Mariage Léa" && concert3[0].urls == [b, a], "concert : nom de là-bas, ordre d'ici")
        precondition(decode(Transitions.self, both.files["enchainements.json"]) == Transitions(counts: [a: [b: 5]], last: a, lastAt: t(1100)),
                     "enchaînements additionnés")
        // Retiré ici mais changé là-bas (paroles chargées) : le changement l'emporte, rien ne se perd.
        var padLoadsD = pad
        padLoadsD.files["bibliotheque.json"] = json([Song(url: a, title: "Avril", artist: "X", note: "capo 2"),
                                                     Song(url: d, title: "Dune", artist: "Z", text: "paroles D", transpose: 3, settingsAt: t(100))])
        precondition(decode([Song].self, SyncMerge.merge3(base: base, local: duo, remote: padLoadsD).files["bibliotheque.json"]).contains { $0.url == d && $0.text == "paroles D" },
                     "supprimé d'un côté, chargé de l'autre : gardé")
        // Réglé des deux côtés depuis la base : le réglage le plus récent.
        var duoD = duo, padD = pad
        duoD.files["bibliotheque.json"] = json([Song(url: d, title: "Dune", artist: "Z", transpose: 5, settingsAt: t(700))])
        padD.files["bibliotheque.json"] = json([Song(url: d, title: "Dune", artist: "Z", transpose: 1, settingsAt: t(650))])
        precondition(decode([Song].self, SyncMerge.merge3(base: base, local: duoD, remote: padD).files["bibliotheque.json"])[0].transpose == 5,
                     "réglé des deux côtés : le plus récent")
        // Seul l'autre a changé : on prend tout de lui, et un tour de plus ne change plus rien (pas d'envois sans fin).
        precondition(SyncMerge.merge3(base: base, local: base, remote: pad).files.allSatisfy { SyncMerge.same($0.key, $0.value, pad.files[$0.key]) },
                     "seul l'autre a changé")
        precondition(SyncMerge.merge3(base: pad, local: base, remote: pad).files == base.files, "seul ici a changé")
        // L'iPad (base = son envoi) reçoit le résultat du Duo après un favori de plus : rien de compté deux fois, son ajout gardé.
        var padLater = pad
        padLater.files["favoris.json"] = json([a, b, f, c])
        let padAfter = SyncMerge.merge3(base: pad, local: padLater, remote: both)
        precondition(decode([String].self, padAfter.files["favoris.json"]) == [a, f, e, c], "ajout d'après l'envoi gardé")
        precondition(decode(HistoryFile.self, padAfter.files["historique.json"]).counts[a] == 15, "rien de compté deux fois")
        precondition(padAfter.files.filter { $0.key != "favoris.json" }.allSatisfy { SyncMerge.same($0.key, $0.value, both.files[$0.key]) },
                     "le reste : le résultat du Duo tel quel")
        // Le Duo relit cet envoi : seul l'iPad a changé, il le prend tel quel et n'a plus rien à renvoyer.
        precondition(SyncMerge.merge3(base: both, local: both, remote: padAfter).files.allSatisfy { SyncMerge.same($0.key, $0.value, padAfter.files[$0.key]) },
                     "les deux appareils retombent sur le même contenu")
        // Sans base (envois croisés sans se connaître) : union, rien de retiré, écoutes au plus grand.
        let crossed = SyncMerge.merge3(base: nil, local: duo, remote: pad)
        precondition(Set(decode([String].self, crossed.files["favoris.json"])) == [a, b, e, f], "sans base : union des favoris")
        precondition(decode(HistoryFile.self, crossed.files["historique.json"]).counts[a] == 13, "sans base : écoutes sans doubler")
        precondition(SyncMerge.same("mes-playlists.json", #"{"pinned":["x","y"]}"#, #"{"pinned":["y","x"]}"#), "épingles : l'ordre ne compte pas")

        // MARK: Journal des écoutes (ecoutes.json)
        func plays(_ s: SyncSnapshot) -> [String: [Date]] { decode([String: [Date]].self, s.files["ecoutes.json"]) }
        func journal(_ device: String, _ dates: [String: [Double]], modified: Double) -> SyncSnapshot {
            snap(device, ["ecoutes.json": json(dates.mapValues { $0.map(t) })], modified: ["ecoutes.json": modified])
        }
        let noJournal = snap("iPad", ["historique.json": json(HistoryFile(playedAt: [a: t(900)], counts: [a: 9]))], modified: ["historique.json": 900])
        let phonePlays = journal("iPhone", [a: [100, 200.25], b: [150]], modified: 1000)
        // Au premier rendez-vous, dates en commun comptées une fois ; les deux formes de lien restent côte à côte, comme dans l'historique.
        let padPlays = journal("iPad", [a: [200.25, 300], aOther: [250], c: [50]], modified: 2000)
        let union = [a: [t(100), t(200.25), t(300)], aOther: [t(250)], b: [t(150)], c: [t(50)]]
        for preference in [SyncMerge.Preference.newest, .local, .remote] {
            precondition(plays(SyncMerge.merge(local: phonePlays, remote: padPlays, preference: preference)) == union, "écoutes unies (\(preference))")
        }
        precondition(SyncMerge.conflicts(local: phonePlays, remote: padPlays).isEmpty, "écoutes : jamais une question")
        // Idempotence, et les deux appareils retombent sur le même journal.
        let united = SyncMerge.merge3(base: nil, local: phonePlays, remote: padPlays)
        precondition(plays(united) == union, "sans base : union")
        for again in [phonePlays, padPlays, united] {
            precondition(SyncMerge.merge3(base: nil, local: united, remote: again).files == united.files, "écoutes : refusionner ne change rien")
        }
        precondition(plays(SyncMerge.merge3(base: nil, local: padPlays, remote: phonePlays)) == union, "écoutes : même résultat dans l'autre sens")
        // Fichier absent d'un côté (ancienne version) : jamais une suppression, même si l'état commun l'avait.
        for base in [nil, phonePlays] {
            precondition(SyncMerge.merge3(base: base, local: phonePlays, remote: noJournal).files["ecoutes.json"] == phonePlays.files["ecoutes.json"]
                         && SyncMerge.merge3(base: base, local: noJournal, remote: phonePlays).files["ecoutes.json"] == phonePlays.files["ecoutes.json"],
                         "journal absent d'un côté : gardé")
        }
        // Morceau supprimé ici, inchangé là-bas : ses dates partent, dans les deux sens ; les écoutes des autres morceaux restent.
        let phoneRemoved = journal("iPhone", [a: [100, 200.25, 400]], modified: 1100)
        let padSince = journal("iPad", [a: [100, 200.25, 500], b: [150]], modified: 1200)
        for (mine, theirs) in [(phoneRemoved, padSince), (padSince, phoneRemoved)] {
            precondition(plays(SyncMerge.merge3(base: phonePlays, local: mine, remote: theirs)) == [a: [t(100), t(200.25), t(400), t(500)]],
                         "morceau supprimé : dates retirées, écoutes des deux côtés réunies")
        }
        // Supprimé ici mais rejoué là-bas : le changement l'emporte, comme pour l'historique.
        let padReplays = journal("iPad", [a: [100, 200.25], b: [150, 600]], modified: 1200)
        precondition(plays(SyncMerge.merge3(base: phonePlays, local: phoneRemoved, remote: padReplays))[b] == [t(150), t(600)], "supprimé et rejoué : gardé")
        // Journal reparti de zéro ici (fichier illisible mis de côté) : l'état commun ne fait pas passer ses dates manquantes pour des retraits.
        let restarted = journal("iPhone", [a: [200.25], b: [150]], modified: 3000)
        precondition(plays(SyncMerge.merge3(base: phonePlays, local: restarted, remote: phonePlays)) == [a: [t(100), t(200.25)], b: [t(150)]],
                     "journal reparti de zéro : dates retrouvées")

        // Appareil neuf : rien de l'utilisateur (copies des playlists UG seulement).
        let fresh = snap("iPad", ["bibliotheque.json": json([Song(url: a, title: "Avril", artist: "X")]),
                                  "historique.json": json(HistoryFile(playedAt: [:], counts: [:], legacy: [])),
                                  "mes-playlists.json": json(SavedLists(lists: [UserList(id: UUID(), name: "Pop", urls: [a])],
                                                                        order: ["travail"], pinned: ["travail"], seeded: true))])
        precondition(!SyncMerge.hasUserData(fresh, seedLists: ["Pop"]), "appareil neuf : rien de l'utilisateur")
        precondition(SyncMerge.hasUserData(fresh, seedLists: []), "playlist à lui : des données")
        precondition(SyncMerge.hasUserData(local, seedLists: ["Soirée"]), "iPhone utilisé : des données")

        print("ok")
    }
}
