import Foundation
import Observation
import UIKit

/// Même identifiant Apple sur l'iPhone et l'iPad : les fichiers JSON de Documents se retrouvent des deux côtés.
/// Un seul fichier dans le conteneur iCloud Drive de l'app : le compte développeur gratuit n'ouvre pas CloudKit.
/// Chaque appareil garde le dernier état commun (la base) : ce qui change des deux côtés entre deux synchros est réuni, pas écrasé.
@MainActor @Observable
final class CloudSync {
    enum State: Equatable { case unavailable, idle, syncing, needsChoice, failed(String) }

    /// Premier rendez-vous entre deux appareils qui ont chacun leurs données.
    struct Choice: Equatable {
        var localSummary: String
        var remoteSummary: String
        var remoteDevice: String
    }

    /// Dernier envoi lu d'un autre appareil : sans lui, les deux appareils ne se voient pas (autre identifiant Apple, iCloud Drive coupé).
    struct Seen: Codable, Equatable {
        var name: String
        var date: Date
    }

    private(set) var state: State = .idle
    private(set) var lastSync: Date?
    private(set) var pendingChoice: Choice?
    private(set) var seen: Seen?
    /// Des données reçues attendent que rien ne soit ouvert : un morceau ouvert garde sa copie et réécrirait l'ancien état.
    private(set) var isDeferred = false
    /// Le fichier de l'autre appareil se télécharge : rien n'est envoyé par-dessus avant de l'avoir lu.
    private(set) var isWaitingForDownload = false
    /// Fenêtres où un morceau, le navigateur, une feuille ou un chargement est ouvert (chaque fenêtre de l'iPad compte à part).
    private(set) var busyHolders: Set<UUID> = []
    var isBusy: Bool { !busyHolders.isEmpty }
    /// Change quand une fenêtre de l'iPad se ferme : chaque fenêtre restante redit si elle est occupée.
    private(set) var busyCheck = 0
    /// « iPhone », « iPad » : pour « Garder celles de cet iPad ».
    let deviceName: String

    nonisolated static let fileName = "Dm9-synchro.json"
    nonisolated private static let baseName = "Dm9-synchro-base.json"
    nonisolated private static let containerID = "iCloud.fr.matthieuduval.pupitre"
    private static let deviceKey = "synchro.appareil"
    private static let lastSyncKey = "synchro.derniere"
    private static let seenKey = "synchro.autre"
    /// Copies des playlists UG faites au premier lancement : elles ne comptent pas comme des données de l'utilisateur.
    nonisolated static let seedLists: Set<String> = {
        guard let url = Bundle.main.url(forResource: "compte", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let account = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let lists = account["playlists"] as? [[String: Any]] else { return [] }
        return Set(lists.compactMap { $0["name"] as? String })
    }()

    private enum Failure: LocalizedError {
        case unreadable, newerVersion, localChanged, notDownloaded

        var errorDescription: String? {
            switch self {
            case .unreadable: "le fichier de synchronisation iCloud est abîmé."
            case .newerVersion: "les données iCloud viennent d'une version plus récente de Dm9 : mets l'app à jour."
            case .localChanged: "un fichier a changé pendant la synchronisation."
            case .notDownloaded: "le fichier iCloud n'est pas encore téléchargé."
            }
        }
    }

    /// Ce que le fichier iCloud contient : l'écriture courante et celles qu'iCloud a mises à part (deux appareils sans se voir).
    struct Remote {
        var current: SyncSnapshot?
        var snapshots: [SyncSnapshot] = []
        var versions: [URL] = []
        var date: Date? = nil
    }

    /// Décidé hors du fil principal, appliqué ensuite.
    struct Plan {
        var remoteURL: URL
        var local: SyncSnapshot
        /// Dates des fichiers sur le disque, lisibles ou non : rien n'est écrit sur un fichier qui a bougé depuis.
        var diskDates: [String: Date]
        var merged: SyncSnapshot
        var versions: [URL]
        var changed: [String: String] = [:]
        var upload: SyncSnapshot?
        /// Ce qu'iCloud contient déjà et que ce tour a réuni ici : la base si rien ne part ou si l'envoi échoue.
        var agreed: SyncSnapshot?
        var choice: Choice?
        var seen: Seen?
        var remoteDate: Date?
    }

    @ObservationIgnored private let deviceID: String
    @ObservationIgnored private let willReplaceLocalData: () -> Void
    @ObservationIgnored private let onLocalDataChanged: () -> Void
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var rerun = false
    @ObservationIgnored private var requestedChoice: SyncMerge.Preference?
    @ObservationIgnored private var query: NSMetadataQuery?
    /// Date du fichier iCloud déjà lu ou écrit par nous : la requête ne relance pas un tour pour rien.
    @ObservationIgnored private var knownRemoteDate: Date?
    /// Change à chaque restauration : un tour commencé avant ne repose pas l'ancienne base.
    @ObservationIgnored private var baseEpoch = 0

    init(willReplaceLocalData: @escaping () -> Void = {}, onLocalDataChanged: @escaping () -> Void) {
        self.willReplaceLocalData = willReplaceLocalData
        self.onLocalDataChanged = onLocalDataChanged
        deviceName = UIDevice.current.model
        let defaults = UserDefaults.standard
        if let id = defaults.string(forKey: Self.deviceKey) {
            deviceID = id
        } else {
            deviceID = UUID().uuidString
            defaults.set(deviceID, forKey: Self.deviceKey)
        }
        lastSync = defaults.object(forKey: Self.lastSyncKey) as? Date
        seen = defaults.data(forKey: Self.seenKey).flatMap { try? JSONDecoder().decode(Seen.self, from: $0) }
        _ = NotificationCenter.default.addObserver(forName: UIScene.didDisconnectNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.windowClosed() }
        }
    }

    /// Tirer, fusionner, écrire ici si besoin, pousser. Une seule synchro à la fois : un appel pendant l'autre la fait repasser une fois.
    func syncNow() async {
        rerun = true
        let task = loop ?? Task {
            while rerun {
                rerun = false
                await round()
            }
            loop = nil
        }
        loop = task
        await task.value
    }

    /// Même travail que syncNow : pousser sans relire pourrait écraser ce que l'autre appareil vient d'envoyer.
    func pushIfNeeded() async { await syncNow() }

    /// Réponse au premier rendez-vous : .local garde cet appareil, .remote l'autre.
    func resolve(keep: SyncMerge.Preference) async {
        // Un seul choix : les boutons disparaissent tout de suite, un second appui ne défait pas le premier.
        guard pendingChoice != nil, requestedChoice == nil else { return }
        pendingChoice = nil
        requestedChoice = keep
        await syncNow()
    }

    /// Tenu par chaque fenêtre : ce qui y est ouvert réécrirait l'ancien état par-dessus les fichiers remplacés.
    func setBusy(_ busy: Bool, for holder: UUID) {
        guard busy != busyHolders.contains(holder) else { return }
        if busy { busyHolders.insert(holder) } else { busyHolders.remove(holder) }
        // Les données reçues pendant ce temps sont posées dès que tout est refermé.
        if !isBusy, isDeferred { Task { await syncNow() } }
    }

    /// Une fenêtre fermée avec un morceau ouvert ne rend pas toujours sa place : on repart de zéro, les autres la redemandent.
    private func windowClosed() {
        busyHolders.removeAll()
        busyCheck += 1
        Task {
            try? await Task.sleep(for: .seconds(1))
            if !isBusy, isDeferred { await syncNow() }
        }
    }

    /// Après une restauration du dossier : l'ancien état commun ne vaut plus ; l'autre appareil se verra demander quoi garder.
    func forgetBase() {
        baseEpoch += 1
        try? FileManager.default.removeItem(at: Self.baseURL)
    }

    private func round() async {
        let choice = requestedChoice
        requestedChoice = nil
        // Un choix en attente reste affiché pendant les relectures : la feuille ne se rouvre pas à chaque fois.
        if choice != nil || state != .needsChoice { state = .syncing }
        let epoch = baseEpoch
        let (id, name) = (deviceID, deviceName)
        do {
            guard let folder = await Task.detached(operation: { Self.folder() }).value else {
                state = .unavailable
                return
            }
            // Seulement après avoir ouvert le conteneur une fois : c'est ce qui le rend visible à la recherche.
            if query == nil { watchRemote() }
            let plan = try await Task.detached {
                try Self.plan(folder: folder, deviceID: id, deviceName: name, choice: choice)
            }.value
            isWaitingForDownload = false
            knownRemoteDate = plan.remoteDate
            if let seen = plan.seen { remember(seen) }

            if !plan.changed.isEmpty, choice == nil, isBusy {
                // Rien ne part et la base ne bouge pas tant que les fichiers d'ici n'ont pas reçu la fusion.
                isDeferred = true
                pendingChoice = plan.choice
                state = plan.choice == nil ? .idle : .needsChoice
                return
            }
            isDeferred = false
            if !plan.changed.isEmpty {
                // Sur le fil principal, d'un bloc : aucun store ne peut écrire entre la vérification, l'écriture et le rechargement.
                try Self.checkUnchanged(plan)
                willReplaceLocalData()
                let written = Result { try Self.writeLocal(plan) }
                onLocalDataChanged()
                try written.get()
            }
            guard plan.choice == nil else {
                pendingChoice = requestedChoice == nil ? plan.choice : nil
                state = .needsChoice
                return
            }
            pendingChoice = nil
            // Base posée avant l'envoi : interrompu ensuite, le tour suivant unit sans rien compter deux fois.
            if epoch == baseEpoch, let base = plan.upload ?? plan.agreed { Self.saveBase(base) }
            if let upload = plan.upload {
                do {
                    knownRemoteDate = try await Task.detached {
                        try Self.push(upload, to: plan.remoteURL, resolving: plan.versions)
                    }.value
                } catch {
                    // Pas parti : le dernier état commun reste ce qu'iCloud contient et que ce tour a réuni ici.
                    if epoch == baseEpoch, let agreed = plan.agreed { Self.saveBase(agreed) }
                    throw error
                }
            }
            lastSync = .now
            UserDefaults.standard.set(lastSync, forKey: Self.lastSyncKey)
            state = .idle
        } catch Failure.localChanged {
            // Un store a écrit pendant la synchro : on refait le tour avec sa version plutôt que de l'écraser.
            requestedChoice = choice ?? requestedChoice
            rerun = true
        } catch Failure.notDownloaded {
            // La requête relance le tour quand le fichier est arrivé ; un choix déjà fait attend avec lui.
            requestedChoice = choice ?? requestedChoice
            isWaitingForDownload = true
            if state == .syncing { state = .idle }
        } catch {
            state = .failed(Self.message(for: error))
        }
    }

    private func remember(_ seen: Seen) {
        guard seen != self.seen else { return }
        self.seen = seen
        UserDefaults.standard.set(try? JSONEncoder().encode(seen), forKey: Self.seenKey)
    }

    // MARK: - Décision

    nonisolated private static func folder() -> URL? {
        guard let container = FileManager.default.url(forUbiquityContainerIdentifier: containerID) else { return nil }
        let folder = container.appending(path: "Documents", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    nonisolated private static func plan(folder: URL, deviceID: String, deviceName: String,
                                         choice: SyncMerge.Preference?) throws -> Plan {
        let url = folder.appending(path: fileName)
        let remote = try readRemote(url)
        let (local, diskDates) = try localSnapshot(deviceID: deviceID, deviceName: deviceName)
        return decide(local: local, diskDates: diskDates, base: loadBase(), remote: remote, remoteURL: url,
                      choice: choice, seedLists: seedLists)
    }

    /// Le cœur de la synchro, sans fichier ni iCloud : testé sur Mac par tools/test-cloudsync.swift.
    nonisolated static func decide(local: SyncSnapshot, diskDates: [String: Date] = [:], base: SyncSnapshot?, remote: Remote,
                                   remoteURL: URL, choice: SyncMerge.Preference?, seedLists: Set<String> = []) -> Plan {
        var plan = Plan(remoteURL: remoteURL, local: local, diskDates: diskDates, merged: local, versions: remote.versions,
                        remoteDate: remote.date)
        let others = remote.snapshots.filter { $0.deviceID != local.deviceID }
        plan.seen = others.max { $0.date < $1.date }.map { Seen(name: $0.deviceName, date: $0.date) }
        // Nos anciens envois sont dépassés par le disque : on ne fusionne qu'avec l'autre appareil quand il est là.
        let candidates = others.isEmpty ? remote.snapshots : others
        // Un envoi déjà réuni dans un autre de la liste n'apporte rien : le fusionner deux fois compterait ses écoutes deux fois.
        let pool = candidates.filter { snapshot in
            snapshot.id.map { id in !candidates.contains { $0.lineage?.contains(id) == true } } ?? true
        }
        let known = Set(ids(base))
        func isStranger(_ snapshot: SyncSnapshot) -> Bool { known.isDisjoint(with: ids(snapshot)) }

        var merged = local
        var lineage: [String] = []
        var strangers: [SyncSnapshot] = []
        for snapshot in pool {
            if let baseID = base?.id, ids(snapshot).contains(baseID) {
                // Il descend de notre dernier état commun : ajouts et retraits faits des deux côtés depuis sont gardés.
                if snapshot.id != baseID { merged = SyncMerge.merge3(base: base, local: merged, remote: snapshot) }
            } else if !isStranger(snapshot) {
                // Même histoire, mais il ne connaît pas notre dernier état (envois croisés) : union, rien de retiré.
                merged = SyncMerge.merge3(base: nil, local: merged, remote: snapshot)
            } else if snapshot.deviceID == local.deviceID {
                // Notre envoi d'avant une restauration : le disque l'emporte, et l'autre appareil verra une histoire neuve.
                merged = SyncMerge.adopt(merged, keeping: snapshot)
                continue
            } else {
                strangers.append(snapshot)
                continue
            }
            lineage += ids(snapshot)
        }

        if let first = strangers.first {
            // Premier rendez-vous : aucune histoire commune avec cet appareil.
            let theirs = strangers.dropFirst().reduce(first) { SyncMerge.merge(local: $0, remote: $1, preference: .newest) }
            if !SyncMerge.hasUserData(merged, seedLists: seedLists) {
                // Appareil neuf : il prend tout de l'autre, sans question ni double des playlists UG ni morceau supprimé là-bas.
                merged = SyncMerge.adopt(theirs, keeping: merged)
            } else if !SyncMerge.hasUserData(theirs, seedLists: seedLists) {
                merged = SyncMerge.adopt(merged, keeping: theirs)
            } else if let choice {
                merged = SyncMerge.merge(local: merged, remote: theirs, preference: choice)
                if choice == .local {
                    // « Garder cet appareil » l'emporte aussi sur ce que l'autre change en même temps ; « l'autre » garde ses dates.
                    let now = Date.now
                    for name in merged.files.keys { merged.modified[name] = now }
                }
            } else if SyncMerge.conflicts(local: merged, remote: theirs).isEmpty {
                merged = SyncMerge.merge(local: merged, remote: theirs, preference: .newest)
            } else {
                // Seul le fusionnable est réuni tout de suite, sans rien perdre ici ; le reste attend le choix, rien ne part.
                let united = SyncMerge.merge(local: merged, remote: theirs, preference: .local)
                for name in SyncMerge.mergeable {
                    guard let text = united.files[name] else { continue }
                    merged.files[name] = text
                    merged.modified[name] = united.modified[name]
                }
                plan.choice = Choice(localSummary: SyncMerge.summary(merged), remoteSummary: SyncMerge.summary(theirs),
                                     remoteDevice: strangers.max { $0.date < $1.date }?.deviceName ?? "autre appareil")
            }
            if plan.choice == nil { lineage += strangers.flatMap(ids) }
        }

        merged.deviceID = local.deviceID
        merged.deviceName = local.deviceName
        plan.merged = merged
        plan.changed = merged.files.filter { !SyncMerge.same($0.key, local.files[$0.key], $0.value) }
        // Pendant un choix, rien ne part : l'autre appareil garde ses données intactes dans iCloud.
        guard plan.choice == nil else { return plan }
        if let current = remote.current, !(current.deviceID == local.deviceID && isStranger(current)) {
            plan.agreed = current
        }
        // iCloud a déjà tout (même contenu, ordre compris) : rien à renvoyer, sinon les deux appareils se répondraient sans fin.
        if let current = remote.current, current.id != nil, remote.versions.isEmpty, merged.defaults == current.defaults,
           Set(merged.files.keys) == Set(current.files.keys),
           merged.files.allSatisfy({ SyncMerge.same($0.key, $0.value, current.files[$0.key]) }) {
            return plan
        }
        var upload = merged
        upload.date = .now
        upload.id = UUID().uuidString
        var kept = Set<String>()
        upload.lineage = Array((lineage + ids(base)).filter { kept.insert($0).inserted }.prefix(64))
        plan.upload = upload
        return plan
    }

    nonisolated private static func ids(_ snapshot: SyncSnapshot?) -> [String] {
        guard let snapshot else { return [] }
        return [snapshot.id].compactMap { $0 } + (snapshot.lineage ?? [])
    }

    // MARK: - Fichiers

    nonisolated private static var documents: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    /// Hors de Documents : ni sauvegardé dans le dossier, ni synchronisé, ni effacé par une restauration.
    nonisolated private static var baseURL: URL {
        URL.applicationSupportDirectory.appending(path: baseName)
    }

    nonisolated private static func loadBase() -> SyncSnapshot? {
        guard let data = try? Data(contentsOf: baseURL) else { return nil }
        return try? JSONDecoder().decode(SyncSnapshot.self, from: data)
    }

    private static func saveBase(_ base: SyncSnapshot) {
        try? FileManager.default.createDirectory(at: baseURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(base) else { return }
        try? data.write(to: baseURL, options: .atomic)
    }

    /// Mêmes fichiers que la sauvegarde. Aucun réglage UserDefaults : ceux de Backup sont propres à l'appareil
    /// (« playlist.ouverte ») ou une reprise unique effacée au lancement (« playlists.favorites »), qui reviendrait sans fin.
    nonisolated private static func localSnapshot(deviceID: String, deviceName: String) throws -> (SyncSnapshot, [String: Date]) {
        var snapshot = SyncSnapshot(version: 1, date: .now, deviceID: deviceID, deviceName: deviceName,
                                    files: [:], modified: [:], defaults: [:])
        var diskDates: [String: Date] = [:]
        for url in try FileManager.default.contentsOfDirectory(at: documents, includingPropertiesForKeys: [.contentModificationDateKey])
        where Backup.isSafeName(url.lastPathComponent) {
            let name = url.lastPathComponent
            diskDates[name] = modificationDate(url)
            guard let text = try? String(contentsOf: url, encoding: .utf8), !text.isEmpty else { continue }
            snapshot.files[name] = text
            snapshot.modified[name] = diskDates[name]
        }
        return (snapshot, diskDates)
    }

    nonisolated private static func modificationDate(_ url: URL) -> Date? {
        try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    }

    nonisolated private static func checkUnchanged(_ plan: Plan) throws {
        for name in plan.changed.keys where modificationDate(documents.appending(path: name)) != plan.diskDates[name] {
            throw Failure.localChanged
        }
    }

    nonisolated private static func writeLocal(_ plan: Plan) throws {
        for (name, text) in plan.changed {
            let url = documents.appending(path: name)
            try Data(text.utf8).write(to: url, options: .atomic)
            // La date suit le contenu : un fichier reçu garde la date de son dernier vrai changement, pas celle de sa copie ici.
            if let date = plan.merged.modified[name], date > .distantPast {
                try? FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
            }
        }
    }

    nonisolated private static func readRemote(_ url: URL) throws -> Remote {
        var remote = Remote()
        let values = try? url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey, .contentModificationDateKey])
        if let status = values?.ubiquitousItemDownloadingStatus, status != .current {
            // Pas encore ici : la lecture coordonnée attendrait le téléchargement sans limite (hors réseau, salle de concert).
            try? FileManager.default.startDownloadingUbiquitousItem(at: url)
            throw Failure.notDownloaded
        }
        remote.date = values?.contentModificationDate
        do {
            remote.current = try decode(coordinatedRead(url) { try Data(contentsOf: $0) })
        } catch let error as CocoaError where [.fileReadNoSuchFile, .fileNoSuchFile].contains(error.code) {
            // Rien dans iCloud, ou pas encore arrivé ici : notre envoi deviendra au pire une version en conflit, relue plus bas.
        }
        remote.snapshots = remote.current.map { [$0] } ?? []
        // Deux appareils ont écrit sans se voir : iCloud garde l'autre écriture à part ; elle est fusionnée aussi.
        for version in NSFileVersion.unresolvedConflictVersionsOfItem(at: url) ?? [] {
            guard let data = try? Data(contentsOf: version.url), let snapshot = try? decode(data) else { continue }
            remote.snapshots.append(snapshot)
            remote.versions.append(version.url)
        }
        return remote
    }

    nonisolated private static func decode(_ data: Data) throws -> SyncSnapshot {
        struct Header: Decodable { var version: Int }
        guard let header = try? JSONDecoder().decode(Header.self, from: data) else { throw Failure.unreadable }
        guard header.version <= 1 else { throw Failure.newerVersion }
        guard var snapshot = try? JSONDecoder().decode(SyncSnapshot.self, from: data) else { throw Failure.unreadable }
        // Le fichier vient d'iCloud : aucun nom n'écrit hors de Documents, aucun contenu abîmé ne remplace un fichier d'ici.
        snapshot.files = snapshot.files.filter { name, text in
            Backup.isSafeName(name)
                && (try? JSONSerialization.jsonObject(with: Data(text.utf8), options: .fragmentsAllowed)) != nil
        }
        return snapshot
    }

    /// Rend la date du fichier écrit : la requête reconnaît notre propre envoi quand il revient.
    nonisolated private static func push(_ upload: SyncSnapshot, to url: URL, resolving versions: [URL]) throws -> Date? {
        let data = try JSONEncoder().encode(upload)
        try coordinatedWrite(url) { url in
            try data.write(to: url, options: .atomic)
            // Seulement les versions lues et fusionnées : une arrivée entre-temps reste à relire au prochain tour.
            for version in NSFileVersion.unresolvedConflictVersionsOfItem(at: url) ?? [] where versions.contains(version.url) {
                version.isResolved = true
                // Réunie dans cet envoi : elle ne s'accumule pas dans iCloud.
                try? version.remove()
            }
        }
        return modificationDate(url)
    }

    /// iCloud peut synchroniser le fichier au même moment : la coordination évite de lire ou d'écrire à moitié.
    nonisolated private static func coordinatedRead<T>(_ url: URL, _ body: (URL) throws -> T) throws -> T {
        var coordinationError: NSError?
        var result: Result<T, Error>?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordinationError) { url in
            result = Result { try body(url) }
        }
        if let coordinationError { throw coordinationError }
        guard let result else { throw CocoaError(.fileReadUnknown) }
        return try result.get()
    }

    nonisolated private static func coordinatedWrite(_ url: URL, _ body: (URL) throws -> Void) throws {
        var coordinationError: NSError?
        var result: Result<Void, Error>?
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forReplacing, error: &coordinationError) { url in
            result = Result { try body(url) }
        }
        if let coordinationError { throw coordinationError }
        guard let result else { throw CocoaError(.fileWriteUnknown) }
        try result.get()
    }

    private static func message(for error: Error) -> String {
        if let error = error as? CocoaError, error.code == .fileWriteOutOfSpace { return "plus de place dans iCloud." }
        return error.localizedDescription
    }

    // MARK: - Fichier distant surveillé

    /// L'iPad reste ouvert des heures au pupitre : il reçoit les changements de l'iPhone sans repasser par l'arrière-plan.
    private func watchRemote() {
        let query = NSMetadataQuery()
        query.searchScopes = [NSMetadataQueryUbiquitousDocumentsScope]
        query.predicate = NSPredicate(format: "%K == %@", NSMetadataItemFSNameKey, Self.fileName)
        for name in [Notification.Name.NSMetadataQueryDidFinishGathering, .NSMetadataQueryDidUpdate] {
            _ = NotificationCenter.default.addObserver(forName: name, object: query, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.remoteMayHaveChanged() }
            }
        }
        query.start()
        self.query = query
    }

    /// Un tour seulement quand le fichier est là et qu'il a changé : ni pendant son téléchargement, ni pour notre propre envoi.
    private func remoteMayHaveChanged() {
        guard let query else { return }
        query.disableUpdates()
        defer { query.enableUpdates() }
        guard let item = query.results.first as? NSMetadataItem else { return }
        let status = item.value(forAttribute: NSMetadataUbiquitousItemDownloadingStatusKey) as? String
        guard status == NSMetadataUbiquitousItemDownloadingStatusCurrent else {
            // Arrivé dans iCloud mais pas encore ici : on le demande, la requête revient quand il est téléchargé.
            if let url = item.value(forAttribute: NSMetadataItemURLKey) as? URL {
                try? FileManager.default.startDownloadingUbiquitousItem(at: url)
            }
            return
        }
        let date = item.value(forAttribute: NSMetadataItemFSContentChangeDateKey) as? Date
        let conflicts = item.value(forAttribute: NSMetadataUbiquitousItemHasUnresolvedConflictsKey) as? Bool ?? false
        guard conflicts || date != knownRemoteDate else { return }
        knownRemoteDate = date
        Task { await syncNow() }
    }
}
