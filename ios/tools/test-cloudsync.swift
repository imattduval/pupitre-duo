// Test autonome des décisions de CloudSync (premier rendez-vous, appareil neuf, base commune, envois croisés), sur Mac en Catalyst :
// SDK=$(xcrun --sdk macosx --show-sdk-path); xcrun swiftc -sdk "$SDK" -target arm64-apple-ios18.0-macabi \
//   -Fsystem "$SDK/System/iOSSupport/System/Library/Frameworks" -I "$SDK/System/iOSSupport/usr/lib/swift" -L "$SDK/System/iOSSupport/usr/lib/swift" \
//   Pupitre/SyncMerge.swift Pupitre/Backup.swift Pupitre/CloudSync.swift tools/test-cloudsync.swift -o test-cloudsync && ./test-cloudsync
import Foundation

let url = URL(filePath: "/tmp/Dm9-synchro.json")
let old = Date(timeIntervalSinceReferenceDate: 1_000_000)
let recent = Date(timeIntervalSinceReferenceDate: 2_000_000)

func snap(_ device: String, _ files: [String: String], at date: Date) -> SyncSnapshot {
    SyncSnapshot(version: 1, date: date, deviceID: device, deviceName: device, files: files,
                 modified: files.mapValues { _ in date }, defaults: [:])
}
/// Un envoi tel que CloudSync le pousse : identifiant et histoire.
func pushed(_ s: SyncSnapshot, id: String, lineage: [String] = []) -> SyncSnapshot {
    var s = s
    s.id = id
    s.lineage = lineage
    return s
}
func remote(_ snapshots: SyncSnapshot...) -> CloudSync.Remote {
    CloudSync.Remote(current: snapshots.first, snapshots: snapshots, versions: [])
}
/// Ce que l'appareil a sur le disque après le tour, et la base qu'il retient.
func applied(_ plan: CloudSync.Plan) -> (local: SyncSnapshot, base: SyncSnapshot?) {
    var local = plan.local
    for (name, text) in plan.changed { local.files[name] = text }
    return (local, plan.upload ?? plan.agreed)
}
func check(_ ok: Bool, _ what: String) {
    print(ok ? "ok    \(what)" : "ÉCHEC \(what)")
    if !ok { exit(1) }
}

@main enum TestCloudSync {
    static func main() {
        let ug = "https://tabs.ultimate-guitar.com/tab/x/"
        let (s1, s2, s3, s4) = (ug + "un-1", ug + "deux-2", ug + "trois-3", ug + "quatre-4")
        let played = #"{"playedAt":{"\#(s1)":100},"counts":{"\#(s1)":3},"legacy":[]}"#
        let phoneLists = #"{"lists":[{"id":"P1","name":"Pop","urls":["\#(s1)"]},{"id":"P2","name":"Soirée","urls":[]}],"order":["travail"],"pinned":["travail"],"seeded":true}"#
        let phone = pushed(snap("iPhone", ["favoris.json": #"["\#(s1)"]"#, "historique.json": played, "mes-playlists.json": phoneLists,
                                           "bibliotheque.json": #"[{"url":"\#(s1)","title":"T","artist":"A","transpose":2,"text":"la"}]"#],
                                at: old), id: "X")

        // 1. iPad neuf, vrai premier lancement (morceaux du compte, copies des playlists UG, historique vide) : tout vient de l'iPhone, sans question.
        let freshPad = snap("iPad", ["bibliotheque.json": #"[{"url":"\#(s1)","title":"T","artist":"A","transpose":0},{"url":"\#(s2)","title":"Supprimé sur l'iPhone","artist":"B"}]"#,
                                     "historique.json": #"{"playedAt":{},"counts":{},"legacy":[]}"#,
                                     "mes-playlists.json": #"{"lists":[{"id":"N1","name":"Pop","urls":["\#(s1)"]}],"order":["travail"],"pinned":["travail"],"seeded":true}"#],
                            at: recent)
        var plan = CloudSync.decide(local: freshPad, base: nil, remote: remote(phone), remoteURL: url, choice: nil, seedLists: ["Pop"])
        check(plan.choice == nil, "appareil neuf : pas de question")
        check(plan.merged.files["favoris.json"] == phone.files["favoris.json"], "appareil neuf : favoris de l'iPhone récupérés")
        check(plan.merged.files["bibliotheque.json"] == phone.files["bibliotheque.json"], "appareil neuf : ton gardé, morceau supprimé là-bas pas réinjecté")
        check(plan.merged.files["mes-playlists.json"] == phoneLists, "appareil neuf : playlists de l'iPhone, sans double des copies UG")
        check(plan.upload == nil && plan.agreed == phone, "appareil neuf : iCloud a déjà tout, la base devient l'envoi de l'iPhone")
        check(plan.seen?.name == "iPhone", "appareil neuf : l'iPhone est vu")

        // 2. Deux appareils utilisés chacun de leur côté, favoris différents : choix demandé, rien ne part, rien d'ici n'est remplacé.
        let usedPad = snap("iPad", ["favoris.json": #"["\#(s3)"]"#, "historique.json": #"{"playedAt":{"\#(s2)":50},"counts":{"\#(s2)":1}}"#,
                                    "bibliotheque.json": #"[{"url":"\#(s1)","title":"T","artist":"A"}]"#], at: recent)
        plan = CloudSync.decide(local: usedPad, base: nil, remote: remote(phone), remoteURL: url, choice: nil, seedLists: ["Pop"])
        check(plan.choice?.remoteDevice == "iPhone" && plan.upload == nil, "deux appareils : choix demandé, rien d'envoyé")
        check(plan.merged.files["favoris.json"] == usedPad.files["favoris.json"], "deux appareils : favoris d'ici intacts en attendant")
        check(plan.merged.files["historique.json"]?.contains("un-1") == true, "deux appareils : historique réuni tout de suite")
        check(plan.merged.files["bibliotheque.json"]?.contains(#""transpose":2"#) == true, "deux appareils : réglage de l'iPhone pas remis à zéro")

        // 3. « Garder celles de l'iPhone » : ses favoris, ses dates (pas maintenant) ; « garder cet iPad » : nos favoris, datés de maintenant.
        plan = CloudSync.decide(local: usedPad, base: nil, remote: remote(phone), remoteURL: url, choice: .remote, seedLists: ["Pop"])
        check(plan.merged.files["favoris.json"] == phone.files["favoris.json"], "choix de l'autre : ses favoris")
        check(plan.merged.modified["favoris.json"] == old, "choix de l'autre : sa date garde ce qu'il a changé après son envoi")
        check(plan.upload?.lineage?.contains("X") == true, "choix de l'autre : l'envoi descend du sien")
        let padChoice = plan.upload!
        plan = CloudSync.decide(local: usedPad, base: nil, remote: remote(phone), remoteURL: url, choice: .local, seedLists: ["Pop"])
        check(plan.merged.files["favoris.json"] == usedPad.files["favoris.json"], "choix d'ici : nos favoris")
        check(plan.merged.modified["favoris.json"]! > recent, "choix d'ici : daté de maintenant")
        check(plan.merged.files["historique.json"]?.contains("un-1") == true, "choix d'ici : historique quand même réuni")

        // 4. Le Duo a poussé (base X) puis ajouté y à À travailler ; l'iPad choisit « Garder celles de l'iPhone » : y reste sur le Duo.
        var duo = phone
        duo.id = nil
        duo.lineage = nil
        duo.files["a-travailler.json"] = #"["\#(s2)"]"#
        duo.modified["a-travailler.json"] = recent
        plan = CloudSync.decide(local: duo, base: phone, remote: remote(padChoice), remoteURL: url, choice: nil)
        check(plan.choice == nil && plan.merged.files["a-travailler.json"] == duo.files["a-travailler.json"], "choix de l'autre : l'ajout d'après l'envoi reste")
        check(plan.merged.files["historique.json"]?.contains("deux-2") == true, "choix de l'autre : écoutes de l'iPad reçues")
        check(plan.upload?.files["a-travailler.json"] == duo.files["a-travailler.json"], "choix de l'autre : l'ajout repart vers l'iPad")

        // 5. Appareil seul : un morceau supprimé (et son historique) ne revient pas depuis notre propre envoi.
        let solo = pushed(snap("iPhone", ["bibliotheque.json": #"[{"url":"\#(s1)","title":"T","artist":"A"},{"url":"\#(s2)","title":"U","artist":"B"}]"#,
                                          "historique.json": #"{"playedAt":{"\#(s2)":20},"counts":{"\#(s2)":5}}"#], at: old), id: "S")
        var removed = solo
        removed.id = nil
        removed.files["bibliotheque.json"] = #"[{"url":"\#(s1)","title":"T","artist":"A"}]"#
        removed.files["historique.json"] = #"{"playedAt":{},"counts":{}}"#
        plan = CloudSync.decide(local: removed, base: solo, remote: remote(solo), remoteURL: url, choice: nil)
        check(plan.changed.isEmpty, "seul : rien à réécrire, le morceau supprimé ne revient pas")
        check(plan.upload?.files["bibliotheque.json"] == removed.files["bibliotheque.json"], "seul : la suppression part dans iCloud")

        // 6. Envois croisés sans fin : ordres différents, ajouts et retraits des deux côtés ; au troisième tour plus rien ne part.
        let start = pushed(snap("A", ["bibliotheque.json": #"[{"url":"\#(s1)"},{"url":"\#(s2)"},{"url":"\#(s3)"}]"#,
                                      "historique.json": #"{"playedAt":{},"counts":{},"legacy":["\#(s1)","\#(s2)"]}"#], at: old), id: "S0")
        var a = start, b = start
        b.deviceID = "B"
        b.deviceName = "B"
        a.id = nil; b.id = nil; a.lineage = nil; b.lineage = nil
        a.files["bibliotheque.json"] = #"[{"url":"\#(s1)"},{"url":"\#(s3)"}]"#
        a.files["historique.json"] = #"{"playedAt":{},"counts":{},"legacy":["\#(s2)","\#(s1)"]}"#
        b.files["bibliotheque.json"] = #"[{"url":"\#(s3)"},{"url":"\#(s1)"},{"url":"\#(s2)"},{"url":"\#(s4)"}]"#
        var (baseA, baseB): (SyncSnapshot?, SyncSnapshot?) = (start, start)
        var cloud = start
        var pushes: [Bool] = []
        for turn in 0..<6 {
            let onA = turn % 2 == 0
            let p = CloudSync.decide(local: onA ? a : b, base: onA ? baseA : baseB, remote: remote(cloud), remoteURL: url, choice: nil)
            let (local, base) = applied(p)
            if onA { a = local; baseA = base } else { b = local; baseB = base }
            if let upload = p.upload { cloud = upload }
            pushes.append(p.upload != nil)
        }
        check(pushes == [true, true, false, false, false, false], "envois croisés : ça s'arrête (\(pushes))")
        check(SyncMerge.same("bibliotheque.json", a.files["bibliotheque.json"], b.files["bibliotheque.json"])
              && a.files["bibliotheque.json"]?.contains("deux-2") == false && a.files["bibliotheque.json"]?.contains("quatre-4") == true,
              "envois croisés : même bibliothèque, retrait et ajout appliqués")

        // 7. iPhone avec base : l'envoi aveugle d'un iPad neuf (version en conflit) ne touche à rien ici.
        let blind = pushed(freshPad, id: "P0")
        let own = phone
        var local = phone
        local.id = nil
        local.lineage = nil
        plan = CloudSync.decide(local: local, base: own,
                                remote: CloudSync.Remote(current: own, snapshots: [own, blind], versions: [URL(filePath: "/tmp/v")]),
                                remoteURL: url, choice: nil, seedLists: ["Pop"])
        check(plan.changed.isEmpty && plan.choice == nil, "envoi aveugle : rien à réécrire ni à choisir")
        check(plan.upload?.lineage?.contains("P0") == true, "envoi aveugle : réuni, l'iPad suivra ce résultat")

        // 8. Un choix demandé alors qu'il n'y a plus rien à choisir (l'autre a déjà tranché) : ignoré.
        plan = CloudSync.decide(local: duo, base: phone, remote: remote(padChoice), remoteURL: url, choice: .local)
        check(plan.merged.files["favoris.json"] == duo.files["favoris.json"] && plan.choice == nil, "choix sans objet ignoré")

        // 9. Après une restauration (base oubliée), notre ancien envoi ne défait rien et l'envoi repart avec une histoire neuve.
        var restored = phone
        restored.id = nil
        restored.lineage = nil
        restored.files["favoris.json"] = "[]"
        plan = CloudSync.decide(local: restored, base: nil, remote: remote(phone), remoteURL: url, choice: nil)
        check(plan.merged.files["favoris.json"] == "[]" && plan.choice == nil, "restauration : le disque l'emporte sur notre ancien envoi")
        check(plan.upload?.lineage == [] && plan.agreed == nil, "restauration : histoire neuve, l'autre appareil se verra demander")

        // 10. Ancien envoi sans identifiant (première version de la synchro) : renvoyé une fois pour entrer dans l'histoire.
        var legacyPush = phone
        legacyPush.id = nil
        legacyPush.lineage = nil
        legacyPush.deviceID = "iPad"
        plan = CloudSync.decide(local: local, base: nil, remote: remote(legacyPush), remoteURL: url, choice: nil, seedLists: ["Pop"])
        check(plan.choice == nil && plan.upload != nil, "ancien envoi identique : pas de question, renvoyé avec un identifiant")

        print("Tout est bon.")
    }
}
