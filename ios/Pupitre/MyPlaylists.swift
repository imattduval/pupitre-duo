import Foundation
import Observation
import SwiftUI

/// Une playlist à moi, gardée sur le téléphone : rien n'est renvoyé à Ultimate Guitar.
struct UserList: Codable, Identifiable, Hashable {
    var id: UUID
    var name: String
    var urls: [String]
}

/// Mes playlists et l'ordre de l'onglet Playlists (À travailler, mes listes, concerts), dans Documents/mes-playlists.json.
@MainActor @Observable final class MyPlaylists {
    static let workKey = "travail"
    static func listKey(_ id: UUID) -> String { "liste:\(id.uuidString)" }
    static func concertKey(_ id: UUID) -> String { "concert:\(id.uuidString)" }
    /// Ancienne version : les playlists favorites (tuiles du haut), par nom, une par ligne.
    static let oldPinsKey = "playlists.favorites"

    private(set) var lists: [UserList] = []
    /// Toujours rangé épinglées d'abord : togglePin insère à la frontière, move enregistre l'ordre résolu.
    private(set) var order: [String] = []
    private(set) var pinned: Set<String> = []

    private struct Saved: Codable {
        var lists: [UserList]
        var order: [String]
        var pinned: Set<String>
        /// Les playlists UG ne sont copiées qu'une fois, même si toutes les copies sont supprimées ensuite.
        var seeded: Bool
    }

    @ObservationIgnored private var seeded = false
    @ObservationIgnored private let file = URL.documentsDirectory.appending(path: "mes-playlists.json")
    /// Fichier présent mais illisible : jamais écrasé, mis de côté à la première écriture.
    @ObservationIgnored private var unreadable = false

    init() {
        guard FileManager.default.fileExists(atPath: file.path()) else { return }
        if let data = try? Data(contentsOf: file), let saved = try? JSONDecoder().decode(Saved.self, from: data) {
            lists = saved.lists
            order = saved.order
            pinned = saved.pinned
            seeded = saved.seeded
        } else {
            unreadable = true
        }
    }

    /// Une seule fois : les playlists du compte UG deviennent des listes à moi, À travailler épinglée en tête.
    func seedIfNeeded(from ugPlaylists: [Playlist], library: Library) {
        // Illisible peut-être pour un temps (téléphone verrouillé) : on ne le remplace pas par une copie neuve au lancement.
        guard !seeded, !unreadable else { return }
        let urlByID = Dictionary(library.songs.compactMap { song in song.tabID.map { ($0, song.url) } },
                                 uniquingKeysWith: { first, _ in first })
        // Un morceau supprimé de la bibliothèque n'a plus de lien : il n'est pas copié.
        lists += ugPlaylists.map { UserList(id: UUID(), name: $0.name, urls: $0.ids.compactMap { urlByID[$0] }) }
        order.removeAll { $0 == Self.workKey }
        order.insert(Self.workKey, at: 0)
        pinned.insert(Self.workKey)
        seeded = true
        save()
    }

    /// Une fois, après la copie UG : les playlists et concerts favoris de l'ancienne version restent épinglés, dans leur ordre.
    /// La clé effacée sert de marque : la reprise marche aussi si cette version a déjà été ouverte (copie déjà faite).
    func importOldPins(concerts: [Concert]) {
        guard !unreadable, let saved = UserDefaults.standard.string(forKey: Self.oldPinsKey) else { return }
        // Les autres anciennes favorites (décennies, langues, Historique…) n'ont pas de place dans l'onglet Playlists.
        let keys = saved.split(separator: "\n").compactMap { name in
            lists.first { $0.name == name }.map { Self.listKey($0.id) }
                ?? concerts.first { Concerts.prefix + $0.name == name }.map { Self.concertKey($0.id) }
        }
        for key in keys where !pinned.contains(key) { togglePin(key) }
        UserDefaults.standard.removeObject(forKey: Self.oldPinsKey)
    }

    @discardableResult
    func create(name: String, with url: String?) -> UserList {
        let list = UserList(id: UUID(), name: name, urls: url.map { [$0] } ?? [])
        lists.append(list)
        save()
        return list
    }

    func rename(_ id: UUID, to name: String) {
        edit(id) { $0.name = name }
    }

    func delete(_ id: UUID) {
        lists.removeAll { $0.id == id }
        order.removeAll { $0 == Self.listKey(id) }
        pinned.remove(Self.listKey(id))
        save()
    }

    func contains(_ url: String, in id: UUID) -> Bool {
        lists.first { $0.id == id }?.urls.contains(where: Self.same(url)) ?? false
    }

    func toggle(_ url: String, in id: UUID) {
        let same = Self.same(url)
        edit(id) { list in
            if list.urls.contains(where: same) { list.urls.removeAll(where: same) } else { list.urls.append(url) }
        }
    }

    func lists(containing url: String) -> [UserList] {
        let same = Self.same(url)
        return lists.filter { $0.urls.contains(where: same) }
    }

    /// Triée de A à Z comme les autres listes ; un morceau retiré de la bibliothèque n'y apparaît plus.
    func playlist(_ list: UserList, in library: Library) -> Playlist {
        // La vue peut tenir une copie d'avant le dernier changement : on relit la version enregistrée.
        let current = lists.first { $0.id == list.id } ?? list
        var wanted = Set(current.urls.compactMap { Song(url: $0, title: "", artist: "").tabID })
        return Playlist(name: current.name, ids: library.alphabetical.compactMap(\.tabID).filter { wanted.remove($0) != nil })
    }

    /// L'ordre de l'onglet : clés disparues retirées, nouvelles listes et concerts à la fin, épinglées d'abord.
    func orderedKeys(concerts: [Concert]) -> [String] {
        let known = [Self.workKey] + lists.map { Self.listKey($0.id) } + concerts.map { Self.concertKey($0.id) }
        let knownSet = Set(known)
        var seen = Set<String>()
        let keys = (order + known).filter { knownSet.contains($0) && seen.insert($0).inserted }
        return keys.filter(pinned.contains) + keys.filter { !pinned.contains($0) }
    }

    /// Les positions comptent dans orderedKeys(concerts:). Une liste glissée hors de sa zone (épinglées ou non)
    /// reste au bord de sa zone : seul togglePin change l'épingle.
    func move(fromOffsets source: IndexSet, toOffset destination: Int, concerts: [Concert]) {
        var keys = orderedKeys(concerts: concerts)
        keys.move(fromOffsets: source, toOffset: destination)
        // Les concerts supprimés ailleurs quittent aussi les épinglées.
        pinned.formIntersection(keys)
        order = keys.filter(pinned.contains) + keys.filter { !pinned.contains($0) }
        save()
    }

    /// Épinglée : dernière des épinglées. Désépinglée : première des autres.
    func togglePin(_ key: String) {
        order.removeAll { $0 == key }
        if pinned.remove(key) == nil { pinned.insert(key) }
        order.insert(key, at: order.lastIndex(where: pinned.contains).map { $0 + 1 } ?? 0)
        save()
    }

    /// Le même morceau peut avoir deux formes de lien : comme Favorites, on compare aussi le numéro UG.
    private static func same(_ url: String) -> (String) -> Bool {
        let id = Song(url: url, title: "", artist: "").tabID
        return { $0 == url || (id != nil && Song(url: $0, title: "", artist: "").tabID == id) }
    }

    private func edit(_ id: UUID, _ change: (inout UserList) -> Void) {
        guard let index = lists.firstIndex(where: { $0.id == id }) else { return }
        change(&lists[index])
        save()
    }

    private func save() {
        if unreadable {
            // Garde l'ancien fichier sous un nom daté ; s'il ne peut pas être déplacé, on n'écrit rien.
            let aside = file.appendingPathExtension("illisible-\(Int(Date().timeIntervalSince1970))")
            guard (try? FileManager.default.moveItem(at: file, to: aside)) != nil else { return }
            unreadable = false
        }
        guard let data = try? JSONEncoder().encode(Saved(lists: lists, order: order, pinned: pinned, seeded: seeded)) else { return }
        try? data.write(to: file, options: .atomic)
    }
}
