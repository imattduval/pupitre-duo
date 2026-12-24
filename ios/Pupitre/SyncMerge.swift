import Foundation

/// Ce qu'un appareil dépose dans iCloud Drive : ses fichiers JSON de Documents et quelques réglages, tels quels.
struct SyncSnapshot: Codable, Equatable {
    var version: Int
    var date: Date
    var deviceID: String
    var deviceName: String
    var files: [String: String]
    var modified: [String: Date]
    var defaults: [String: String]
    /// Identifiant de cet envoi ; absent des envois de la première version de la synchro.
    var id: String? = nil
    /// Les envois réunis dans celui-ci, du plus récent au plus ancien : dit si notre dernier état commun y est passé.
    var lineage: [String]? = nil
}

/// Fusion de deux appareils, en Foundation seule pour se tester sur Mac (tools/test-synchro.swift).
/// Tout passe par JSONSerialization : un champ ou un fichier que cette version ne connaît pas traverse sans perte.
enum SyncMerge {
    /// Fichiers fusionnés élément par élément (jamais de perte) ; les autres suivent « le plus récent l'emporte » ou le choix de l'utilisateur.
    static let mergeable: Set<String> = ["bibliotheque.json", "historique.json", "ecoutes.json", "ambiances.json", "enchainements.json"]

    enum Preference: Equatable { case newest, local, remote }

    /// Fichiers non fusionnables dont le contenu diffère entre les deux côtés.
    static func conflicts(local: SyncSnapshot, remote: SyncSnapshot) -> [String] {
        local.files.compactMap { name, text in
            guard !mergeable.contains(name), isSafeName(name), let theirs = remote.files[name],
                  !same(name, text, theirs) else { return nil }
            return name
        }.sorted()
    }

    /// Premier rendez-vous, sans état commun : le fusionnable est uni, le reste vient du côté préféré.
    static func merge(local: SyncSnapshot, remote: SyncSnapshot, preference: Preference) -> SyncSnapshot {
        combine(base: nil, local: local, remote: remote, preference: preference)
    }

    /// Fusion à trois : ce qui a changé de chaque côté depuis `base` (dernier état commun) est gardé, ajouts comme retraits.
    /// Sans base (envois croisés sans se connaître), tout est uni et rien n'est retiré.
    static func merge3(base: SyncSnapshot?, local: SyncSnapshot, remote: SyncSnapshot) -> SyncSnapshot {
        combine(base: base, local: local, remote: remote, preference: nil)
    }

    /// Tout d'un côté, plus les fichiers que lui seul n'a pas : un appareil neuf prend l'autre tel quel.
    static func adopt(_ winner: SyncSnapshot, keeping other: SyncSnapshot) -> SyncSnapshot {
        var result = winner
        for (name, text) in other.files where result.files[name] == nil && isSafeName(name) {
            result.files[name] = text
            result.modified[name] = other.modified[name]
        }
        return result
    }

    /// Ce que l'utilisateur a fait sur l'appareil : sans rien de tout ça, ses fichiers ne sont que ceux du premier lancement.
    /// shortcut: une copie de playlist UG modifiée sur un appareil qui n'a encore rien joué ni chargé ne compte pas ; à revoir si ça arrive.
    static func hasUserData(_ s: SyncSnapshot, seedLists: Set<String>) -> Bool {
        func json(_ name: String) -> Any? { s.files[name].flatMap(parse) }
        let history = json("historique.json") as? [String: Any]
        let played = ["counts", "playedAt", "legacy"].contains { key in
            (history?[key] as? [String: Any]).map { !$0.isEmpty } ?? (history?[key] as? [Any]).map { !$0.isEmpty } ?? false
        }
        let songs = json("bibliotheque.json") as? [[String: Any]] ?? []
        let used = songs.contains { $0["text"] is String || $0["note"] is String || $0["settingsAt"] != nil }
        let lists = (json("mes-playlists.json") as? [String: Any])?["lists"] as? [[String: Any]] ?? []
        let ownList = lists.contains { !seedLists.contains($0["name"] as? String ?? "") }
        let filled = ["favoris.json", "a-travailler.json", "concerts.json"].contains { (json($0) as? [Any])?.isEmpty == false }
        return played || used || ownList || filled
    }

    /// Résumé lisible pour choisir au premier rendez-vous : « 12 favoris · 214 écoutes · 87 paroles chargées · 5 playlists · 2 concerts ».
    static func summary(_ s: SyncSnapshot) -> String {
        func json(_ name: String) -> Any? { s.files[name].flatMap(parse) }
        let favorites = (json("favoris.json") as? [Any])?.count ?? 0
        let counts = (json("historique.json") as? [String: Any])?["counts"] as? [String: Any] ?? [:]
        let plays = counts.values.reduce(0) { $0 + (($1 as? NSNumber)?.intValue ?? 0) }
        let lyrics = (json("bibliotheque.json") as? [[String: Any]])?.filter { $0["text"] is String }.count ?? 0
        let lists = ((json("mes-playlists.json") as? [String: Any])?["lists"] as? [Any])?.count ?? 0
        let concerts = (json("concerts.json") as? [Any])?.count ?? 0
        func count(_ n: Int, _ one: String, _ many: String) -> String { "\(n) \(n > 1 ? many : one)" }
        return [count(favorites, "favori", "favoris"), count(plays, "écoute", "écoutes"),
                count(lyrics, "parole chargée", "paroles chargées"), count(lists, "playlist", "playlists"),
                count(concerts, "concert", "concerts")].joined(separator: " · ")
    }

    /// Même contenu, quelles que soient la mise en forme et l'ordre des ensembles (épingles, anciens morceaux).
    static func same(_ name: String, _ a: String?, _ b: String?) -> Bool {
        if a == b { return true }
        guard let a, let b, let x = parse(a), let y = parse(b) else { return false }
        return equal(normalized(name, x), normalized(name, y))
    }

    // MARK: - Fusion par fichier

    private static func combine(base: SyncSnapshot?, local: SyncSnapshot, remote: SyncSnapshot,
                                preference: Preference?) -> SyncSnapshot {
        var result = SyncSnapshot(version: 1, date: max(local.date, remote.date), deviceID: local.deviceID,
                                  deviceName: local.deviceName, files: [:], modified: [:], defaults: [:])
        // Le distant vient d'un dossier partagé : il ne doit rien faire écrire hors de Documents.
        let remoteFiles = remote.files.filter { isSafeName($0.key) }

        for name in Set(local.files.keys).union(remoteFiles.keys) {
            let localDate = local.modified[name], remoteDate = remote.modified[name]
            guard let mine = local.files[name], let theirs = remoteFiles[name] else {
                // D'un seul côté : gardé, jamais effacé.
                result.files[name] = local.files[name] ?? remoteFiles[name]
                result.modified[name] = local.files[name] != nil ? localDate : remoteDate
                continue
            }
            let remoteNewer = (remoteDate ?? .distantPast) > (localDate ?? .distantPast)
            let remoteWins = switch preference {
            case .local?: false
            case .remote?: true
            case .newest?, nil: remoteNewer
            }
            var text = remoteWins ? theirs : mine
            let a = parse(mine).map { normalized(name, $0) }, b = parse(theirs).map { normalized(name, $0) }
            // Un fichier abîmé ne remplace jamais un fichier lisible, même plus récent.
            if a == nil, b != nil {
                text = theirs
            } else if b == nil, a != nil {
                text = mine
            } else if let a, let b, preference == nil || mergeable.contains(name) {
                let ancestor = preference == nil ? base?.files[name].flatMap(parse).map { normalized(name, $0) } : nil
                let merger = Merger(name: name, hasBase: ancestor != nil, remoteWins: remoteWins)
                let merged = normalized(name, merger.value(ancestor, a, b, []) ?? a)
                // Texte d'origine quand rien ne change : l'appli voit « pas de changement » et ne recharge rien.
                text = equal(merged, a) ? mine : equal(merged, b) ? theirs : serialize(merged) ?? mine
            }
            result.files[name] = text
            result.modified[name] = mine == theirs ? [localDate, remoteDate].compactMap { $0 }.max()
                : text == mine ? localDate : text == theirs ? remoteDate : [localDate, remoteDate].compactMap { $0 }.max()
        }

        let remoteLater = switch preference {
        case .local?: false
        case .remote?: true
        case .newest?, nil: remote.date > local.date
        }
        result.defaults = local.defaults.merging(remote.defaults) { mine, theirs in remoteLater ? theirs : mine }
        return result
    }

    /// Fusion d'une valeur JSON à trois : base (nil = inconnue), ici, l'autre appareil.
    private struct Merger {
        let name: String
        /// Le fichier existait au dernier état commun : une clé absente de la base y valait zéro.
        let hasBase: Bool
        let remoteWins: Bool

        /// Réglages d'un morceau : départagés par leur date (settingsAt), jamais par la dernière ouverture.
        static let settings: Set<String> = ["transpose", "speed", "lyricsSpeed", "chordsSpeed", "scale", "note", "originalVoice", "color"]
        static let defaults: [String: Double] = ["transpose": 0, "speed": 30, "scale": 1.4]

        func value(_ b: Any?, _ l: Any?, _ r: Any?, _ path: [String]) -> Any? {
            if equal(l, r) { return l }
            // Journal des écoutes : un morceau présent des deux côtés garde toutes ses dates, même si un côté est reparti d'un fichier neuf ;
            // seul un morceau absent en entier suit la règle des suppressions.
            if name == "ecoutes.json" {
                if path.isEmpty, let l = l as? [String: Any], let r = r as? [String: Any] { return object(b as? [String: Any], l, r, path) }
                if let l = l as? [NSNumber], let r = r as? [NSNumber] { return Set(l + r).sorted { $0.doubleValue < $1.doubleValue } }
            }
            if equal(l, b) { return keepingColors(r, of: l, path) }
            if equal(r, b) { return keepingColors(l, of: r, path) }
            // Changé d'un côté, retiré de l'autre : le changement l'emporte, rien ne se perd.
            guard let l, let r else { return l ?? r }
            if isCounter(path) { return count(b, l, r) }
            if isLatest(path) { return number(r) > number(l) ? r : l }
            if name == "ambiances.json", path.count == 1 { return remoteWins ? r : l }
            if let l = l as? [String: Any], let r = r as? [String: Any] { return object(b as? [String: Any], l, r, path) }
            if let l = l as? [Any], let r = r as? [Any] { return list(b as? [Any], l, r, path) }
            return remoteWins ? r : l
        }

        /// Une app plus ancienne réécrit ses morceaux sans leur couleur : absente ne veut pas dire enlevée. Enlevée exprès, elle vaut "".
        private func keepingColors(_ winner: Any?, of other: Any?, _ path: [String]) -> Any? {
            guard name == "bibliotheque.json" else { return winner }
            if path.isEmpty, let songs = winner as? [Any], let keys = keyed(songs), let others = (other as? [Any]).flatMap(keyed) {
                let known = Dictionary(others, uniquingKeysWith: { first, _ in first })
                return keys.map { keepingColors($0.1, of: known[$0.0], [$0.0]) ?? $0.1 }
            }
            guard path.count == 1, var song = winner as? [String: Any], song["color"] == nil,
                  let color = (other as? [String: Any])?["color"] else { return winner }
            song["color"] = color
            return song
        }

        private func object(_ b: [String: Any]?, _ l: [String: Any], _ r: [String: Any], _ path: [String]) -> [String: Any] {
            let song = name == "bibliotheque.json" && path.count == 1
            var result: [String: Any] = [:]
            for key in Set(l.keys).union(r.keys) {
                if song, key == "url" {
                    // Le lien local reste : historique, favoris et ambiances y sont rattachés.
                    result[key] = l[key] ?? r[key]
                } else if song, Self.settings.contains(key) {
                    result[key] = setting(key, b, l, r)
                } else {
                    result[key] = value(b?[key], l[key], r[key], path + [key])
                }
            }
            if name == "enchainements.json", path.isEmpty {
                // Le dernier morceau compté va avec sa date.
                let side = number(r["lastAt"]) > number(l["lastAt"]) ? r : l
                result["last"] = side["last"]
                result["lastAt"] = side["lastAt"]
            }
            return result
        }

        /// Le côté qui a réglé le morceau en dernier l'emporte ; un côté sans date ne remplace jamais un réglage daté.
        private func setting(_ key: String, _ b: [String: Any]?, _ l: [String: Any], _ r: [String: Any]) -> Any? {
            let (lv, rv, bv) = (l[key], r[key], b?[key])
            if equal(lv, rv) { return lv }
            // Même règle que keepingColors, quand les deux côtés ont changé.
            if key == "color", (lv == nil) != (rv == nil) { return lv ?? rv }
            if equal(lv, bv) { return rv }
            if equal(rv, bv) { return lv }
            if l["settingsAt"] != nil || r["settingsAt"] != nil {
                return number(r["settingsAt"]) > number(l["settingsAt"]) ? rv : lv
            }
            // Aucun côté daté (morceaux d'avant les dates) : un vrai réglage bat la valeur par défaut d'un appareil neuf.
            let lSet = lv.map { !isDefault(key, $0) } ?? false, rSet = rv.map { !isDefault(key, $0) } ?? false
            if lSet != rSet { return lSet ? lv : rv }
            return remoteWins ? rv : lv
        }

        private func isDefault(_ key: String, _ value: Any) -> Bool {
            guard let fallback = Self.defaults[key], let n = value as? NSNumber else { return false }
            return abs(n.doubleValue - fallback) < 0.0001
        }

        /// Éléments repérés par leur clé (lien, numéro UG, id) ; l'ordre suit l'autre appareil, sauf si seul cet appareil a réordonné :
        /// les deux côtés retombent ainsi sur le même ordre et ne se renvoient pas la liste sans fin.
        private func list(_ b: [Any]?, _ l: [Any], _ r: [Any], _ path: [String]) -> Any {
            guard let lk = keyed(l), let rk = keyed(r) else { return remoteWins ? r : l }
            let bk = b.flatMap(keyed) ?? []
            func map(_ pairs: [(String, Any)]) -> [String: Any] { Dictionary(pairs, uniquingKeysWith: { first, _ in first }) }
            let (bMap, lMap, rMap) = (map(bk), map(lk), map(rk))
            let shared = Set(bMap.keys).intersection(lMap.keys).intersection(rMap.keys)
            func reordered(_ pairs: [(String, Any)]) -> Bool { pairs.map(\.0).filter(shared.contains) != bk.map(\.0).filter(shared.contains) }
            let order = b != nil && reordered(lk) && !reordered(rk) ? lk.map(\.0) + rk.map(\.0) : rk.map(\.0) + lk.map(\.0)
            var seen = Set<String>(), result: [Any] = []
            for key in order where seen.insert(key).inserted {
                if let merged = value(bMap[key], lMap[key], rMap[key], path + [key]) { result.append(merged) }
            }
            return result
        }

        private func count(_ b: Any?, _ l: Any, _ r: Any) -> Any {
            guard let x = l as? NSNumber, let y = r as? NSNumber else { return remoteWins ? r : l }
            // Sans état commun, les deux compteurs ont peut-être la même origine : le plus grand, sans doubler.
            guard hasBase else { return y.doubleValue > x.doubleValue ? r : l }
            // Écoutes des deux côtés depuis le dernier état commun : elles s'additionnent.
            return x.intValue + y.intValue - ((b as? NSNumber)?.intValue ?? 0)
        }

        private func isCounter(_ path: [String]) -> Bool {
            (name == "historique.json" && path.count == 2 && path[0] == "counts")
                || (name == "enchainements.json" && path.count == 3 && path[0] == "counts")
        }

        private func isLatest(_ path: [String]) -> Bool {
            (name == "historique.json" && path.count == 2 && path[0] == "playedAt")
                || (name == "bibliotheque.json" && path.count == 2 && path[1] == "settingsAt")
        }
    }

    // MARK: - Outils

    /// Clé d'un élément de liste ; nil si la liste n'est pas faite d'éléments repérables.
    private static func keyed(_ array: [Any]) -> [(String, Any)]? {
        var pairs: [(String, Any)] = []
        for element in array {
            if let text = element as? String {
                pairs.append((link(text), text))
            } else if let object = element as? [String: Any], let id = object["id"] as? String {
                pairs.append(("id:" + id, element))
            } else if let object = element as? [String: Any], let url = object["url"] as? String {
                pairs.append((link(url), element))
            } else {
                return nil
            }
        }
        return pairs
    }

    /// Le même morceau peut avoir deux formes de lien : comme Song.tabID, le numéro UG en fin de lien.
    private static func link(_ text: String) -> String {
        guard text.hasPrefix("http"), let id = tabID(text) else { return text }
        return "#\(id)"
    }

    /// Les ensembles (Set encodés en tableau) changent d'ordre à chaque écriture : triés, ils se comparent.
    private static func normalized(_ name: String, _ object: Any) -> Any {
        let key = name == "historique.json" ? "legacy" : name == "mes-playlists.json" ? "pinned" : nil
        guard let key, var dictionary = object as? [String: Any], let set = dictionary[key] as? [String] else { return object }
        dictionary[key] = Array(Set(set)).sorted()
        return dictionary
    }

    private static func number(_ value: Any?) -> Double { (value as? NSNumber)?.doubleValue ?? -.infinity }

    /// Numéro UG en fin de lien, comme Song.tabID.
    private static func tabID(_ url: String) -> Int? {
        let digits = url.utf8.reversed().prefix { $0 >= 48 && $0 <= 57 }
        return digits.isEmpty ? nil : Int(String(decoding: digits.reversed(), as: UTF8.self))
    }

    private static func parse(_ text: String) -> Any? {
        try? JSONSerialization.jsonObject(with: Data(text.utf8), options: .fragmentsAllowed)
    }

    private static func serialize(_ object: Any) -> String? {
        (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes, .fragmentsAllowed]))
            .map { String(decoding: $0, as: UTF8.self) }
    }

    private static func equal(_ a: Any?, _ b: Any?) -> Bool {
        switch (a, b) {
        case (nil, nil): true
        case let (a?, b?): (a as AnyObject).isEqual(b as AnyObject)
        default: false
        }
    }

    /// Comme Backup.isSafeName, recopié pour garder ce fichier sans dépendance à l'app.
    private static func isSafeName(_ name: String) -> Bool {
        name.hasSuffix(".json") && !name.hasPrefix(".")
            && !name.contains("/") && !name.contains("\\") && !name.contains("\0")
    }
}
