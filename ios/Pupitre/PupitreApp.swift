import SwiftUI

@main
struct PupitreApp: App {
    // Gardés ici, pas dans une vue racine : Library() relit (et parfois réécrit) ses fichiers à chaque création.
    @State private var library = Library()
    @State private var workList = WorkList()
    @State private var concerts = Concerts()
    @State private var offline = OfflineLoader()
    @State private var favorites = Favorites()
    @State private var myPlaylists = MyPlaylists()
    @State private var transitions = PlayTransitions()
    @State private var moods = Moods()
    /// Pas relu après une synchro ou une restauration : son fichier n'en fait pas partie.
    @State private var discover = Discover()
    @State private var backup = Backup()
    /// Créée au premier affichage : ses rappels doivent toucher les stores installés, pas une copie de l'app.
    @State private var cloud: CloudSync?
    /// Change après une restauration : toute la liste repart de zéro. Une synchro ne la recrée pas : elle perdrait sa position et la recherche.
    @State private var generation = 0
    @State private var backupSheet = BackupSheet()
    /// La feuille du premier rendez-vous ne s'ouvre d'elle-même qu'une fois par lancement ; ensuite le bandeau de la liste suffit.
    @State private var askedChoice = false
    @State private var moodTask: Task<Void, Never>?
    /// Morceaux déjà soumis au modèle depuis le lancement : un refus n'est pas retenté en boucle.
    @State private var moodsTried: Set<String> = []
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            LibraryView()
                .essaiFenetre()
                .id(generation)
                .environment(library)
                .environment(workList)
                .environment(concerts)
                .environment(offline)
                .environment(favorites)
                .environment(myPlaylists)
                .environment(transitions)
                .environment(moods)
                .environment(discover)
                .environment(backup)
                .environment(backupSheet)
                .environment(cloud)
                // À la racine, hors de la liste recréée : la feuille reste ouverte et montre le résultat de la restauration.
                .sheet(isPresented: $backupSheet.isShown) {
                    BackupView(onRestored: { reloadStores(); generation += 1 }).environment(backup).environment(cloud)
                }
                // Premier rendez-vous avec l'autre appareil : les réglages s'ouvrent sur le choix, pas par-dessus un morceau.
                .onChange(of: cloud?.state == .needsChoice && cloud?.isBusy == false) { _, asks in
                    guard asks, !askedChoice else { return }
                    askedChoice = true
                    backupSheet.isShown = true
                }
                .preferredColorScheme(.dark)
                .tint(Palette.chord)
                // Au piano, l'écran ne doit jamais s'éteindre tant que l'app est ouverte.
                .onAppear {
                    UIApplication.shared.isIdleTimerDisabled = true
                    myPlaylists.seedIfNeeded(from: library.playlists, library: library)
                    myPlaylists.importOldPins(concerts: concerts.all)
                    restartMoodAnalysis(active: scenePhase == .active)
                    if cloud == nil {
                        cloud = CloudSync(willReplaceLocalData: stopWriters, onLocalDataChanged: {
                            reloadStores()
                            // Seul le choix du premier rendez-vous passe avec un morceau ouvert (autre fenêtre de l'iPad) :
                            // on le referme, sinon sa copie réécrirait l'ancien état.
                            if cloud?.isBusy == true { generation += 1 }
                        })
                    }
                    // Pas encore au premier plan : le passage à .active lancera la synchro.
                    if scenePhase == .active { Task { await cloud?.syncNow() } }
                }
                .onChange(of: scenePhase) { _, phase in
                    UIApplication.shared.isIdleTimerDisabled = phase == .active
                    if phase == .background {
                        // Quitter l'app met la sauvegarde à jour ; rien ne part sans dossier choisi ni pendant une pause.
                        backup.saveIfConfigured()
                        pushBeforeSuspension()
                    }
                    if phase == .active { Task { await cloud?.syncNow() } }
                    restartMoodAnalysis(active: phase == .active)
                }
        }
    }

    /// Avant de remplacer les fichiers : un chargement ou une analyse en cours réécrirait l'ancien état par-dessus.
    private func stopWriters() {
        offline.stop()
        moodTask?.cancel()
        moodTask = nil
        // Un chargement lancé depuis la liste ou le navigateur garde l'ancienne : elle ne doit plus rien écrire.
        library.isRetired = true
    }

    /// Après une restauration ou une synchro : chaque store relit les fichiers remplacés.
    private func reloadStores() {
        stopWriters()
        library = Library()
        workList = WorkList()
        concerts = Concerts()
        favorites = Favorites()
        myPlaylists = MyPlaylists()
        // Une seule fois en tout : sans effet si les playlists ont déjà été copiées avant la sauvegarde.
        myPlaylists.seedIfNeeded(from: library.playlists, library: library)
        // Une ancienne sauvegarde ramène ses playlists favorites : elles sont épinglées comme au premier lancement.
        myPlaylists.importOldPins(concerts: concerts.all)
        transitions = PlayTransitions()
        moods = Moods()
        moodsTried = []
        // État lu en direct : la synchro appelle cette fonction depuis une copie de l'app où scenePhase est figé.
        restartMoodAnalysis(active: UIApplication.shared.applicationState == .active)
    }

    /// iOS suspend l'app peu après la mise en arrière-plan : on demande le temps de finir l'envoi.
    private func pushBeforeSuspension() {
        guard let cloud else { return }
        let task = BackgroundTask()
        // Temps écoulé : rendre la main plutôt que de faire tuer l'app (écritures atomiques, l'envoi repartira au retour).
        task.id = UIApplication.shared.beginBackgroundTask(withName: "Synchro iCloud") {
            MainActor.assumeIsolated { task.end() }
        }
        Task {
            await cloud.pushIfNeeded()
            task.end()
        }
    }

    /// Une seule analyse de fond, seulement au premier plan : arrêtée en quittant, relancée au retour.
    private func restartMoodAnalysis(active: Bool) {
        moodTask?.cancel()
        moodTask = nil
        guard active else { return }
        moodTask = Task { await analyzeMoods() }
    }

    /// Note un par un les morceaux prêts sans ambiance ; le modèle tourne hors du fil principal.
    private func analyzeMoods() async {
        while !Task.isCancelled {
            // Deux analyses à la fois se coupent (le dernier appel gagne) : celle du lecteur passe d'abord.
            if moods.isAnalyzing {
                try? await Task.sleep(for: .seconds(2))
                continue
            }
            guard let song = library.songs.first(where: {
                $0.isReady && moods.mood(for: $0.url) == nil && !moodsTried.contains($0.url)
            }) else { return }
            await moods.analyze([song])
            // Apple Intelligence coupée ou modèle pas encore prêt : on réessaiera au prochain retour.
            guard !Task.isCancelled, moods.isAvailable else { return }
            moodsTried.insert(song.url)
        }
    }
}

extension View {
    /// Essais sur simulateur, qui ne sait ni pivoter un iPad ni ouvrir une Split View : `-fenetre 1180x820` dessine l'app
    /// à cette taille, bordée de rouge et réduite pour tenir dans l'écran.
    @ViewBuilder func essaiFenetre() -> some View {
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if let index = arguments.firstIndex(of: "-fenetre"), index + 1 < arguments.count,
           case let size = arguments[index + 1].split(separator: "x").compactMap({ Double($0) }), size.count == 2 {
            GeometryReader { screen in
                self.frame(width: size[0], height: size[1])
                    .border(Color.red)
                    .scaleEffect(min(1, screen.size.width / size[0], screen.size.height / size[1]))
                    .frame(width: screen.size.width, height: screen.size.height)
            }
        } else {
            self
        }
        #else
        self
        #endif
    }
}

/// Une tâche d'arrière-plan rendue une seule fois : à la fin de l'envoi ou quand iOS reprend la main.
@MainActor final class BackgroundTask {
    var id = UIBackgroundTaskIdentifier.invalid

    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}

/// Ouverture de la feuille de sauvegarde, tenue à la racine de l'app, au-dessus de la liste.
@Observable final class BackupSheet {
    var isShown = false
}

enum Palette {
    static let background = Color(red: 0.067, green: 0.071, blue: 0.078)
    static let panel = Color(red: 0.106, green: 0.114, blue: 0.129)
    static let chord = Color(red: 1.0, green: 0.784, blue: 0.361)
    /// Aplats des boutons : moins lumineux que le jaune des accords, pour ne pas éblouir dans le noir.
    static let button = Color(red: 0.80, green: 0.60, blue: 0.24)
    static let section = Color(red: 0.498, green: 0.714, blue: 1.0)
}
