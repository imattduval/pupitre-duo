import SwiftUI
import UIKit

@MainActor
func dismissKeyboard() {
    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
}

/// iPad : ni caméra ni bande de l'heure à contourner, et une fenêtre étroite n'y est pas l'écran fermé du Duo.
@MainActor let isPad = UIDevice.current.userInterfaceIdiom == .pad

struct PlayerView: View {
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State var song: Song
    /// Figée à l'ouverture : « Les plus joués » et « À travailler » changent pendant qu'on joue.
    @State var playlist: Playlist?
    /// Vrai pour le seul morceau rouvert après une fausse manœuvre ; un autre morceau repart du début.
    @State var resume = false
    let onSearch: (Song) -> Void
    @Environment(UGLoader.self) private var loader
    @Environment(WorkList.self) private var workList
    @Environment(Favorites.self) private var favorites
    @Environment(PlayTransitions.self) private var transitions
    @Environment(Moods.self) private var moods
    @Environment(MyPlaylists.self) private var myPlaylists
    @Environment(Concerts.self) private var concerts
    @State private var tappedChord: TappedChord?
    @State private var showsFiling = false
    @State private var editsNote = false
    @State private var isLoading = false
    @State private var message: String?
    @State private var isPlaying = false
    @State private var mode = SheetMode.full
    /// Suggestions du morceau dont l'adresse est notée : celles du précédent ne s'affichent jamais sous le suivant.
    @State private var upNext: (url: String, rows: [UpNextRow]) = ("", [])
    /// Dernier morceau de la playlist quitté pour une suggestion : Suivant et Précédent y reprennent, en plein concert aussi.
    @State private var anchor: Song?
    @State private var hidesStatusBar = false
    @State private var isClosedScreen = false
    @State private var controlsHidden = false
    @State private var controlsActivity = 0
    /// Accords et tonalité du morceau, relus seulement quand son texte change.
    @State private var keys = KeyFinder.Analysis(text: "")
    @State private var showsKeys = false

    var body: some View {
        GeometryReader { proxy in
            // Duo ouvert en paysage : le texte à gauche, les commandes en colonne à droite.
            let isWide = proxy.size.width > proxy.size.height
            let insets = proxy.safeAreaInsets
            // Écran fermé : 466 points sur son petit côté, contre plus de 620 une fois ouvert.
            let isClosed = !isPad && min(proxy.size.width + insets.leading + insets.trailing,
                                         proxy.size.height + insets.top + insets.bottom) < 560
            let isClosedPortrait = isClosed && !isWide
            // iPad en Split View ou Slide Over : commandes réduites comme sur l'écran fermé, sans ses détours pour la caméra.
            let isCompact = isClosed || (isPad && proxy.size.width < 560)
            // iPad : la barre d'état couvre tout le haut ; le lecteur passe dessous au lieu de partager sa bande comme sur le Duo.
            let ignored: Edge.Set = isWide ? [.top, .bottom, .leading, .trailing] : isClosedPortrait ? [.top, .bottom, .trailing] : [.top, .bottom]
            let layout = isWide ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
            layout {
              VStack(spacing: 0) {
                if isWide {
                    Text("\(song.title) · \(song.artist)")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        // Décalé pour rester hors de l'arrondi de l'écran.
                        .padding(.leading, isClosed ? 14 : 34).padding(.trailing, 8).padding(.top, 14).padding(.bottom, 4)
                        .clearOfWindowControls()
                } else {
                    header(topInset: isPad ? 0 : insets.top, isClosed: isClosed, isCompact: isCompact, trailing: insets.trailing)
                    Divider().padding(.trailing, isClosedPortrait ? insets.trailing : 0)
                }
                SheetView(song: song, mode: mode, speed: shownSpeed, isPlaying: $isPlaying,
                          startOffset: resume ? SheetView.lastOffset : nil,
                          topInset: 0,
                          sideInset: isClosed && isWide ? 8 : 16,
                          upNext: upNext.url == song.url ? upNext.rows : [],
                          note: song.note ?? "",
                          // Pendant un chargement, le morceau peut changer sous la feuille : la note irait au suivant.
                          onNote: { if !isLoading { editsNote = true } },
                          onScale: { value in change { $0.scale = value } },
                          onBack: { dismiss() },
                          onTap: textTapped,
                          onChord: { chord in
                              // En plein défilement, toucher le texte garde son rôle : pause ou rappel des commandes.
                              if isPlaying || controlsHidden { textTapped() } else { tappedChord = TappedChord(name: chord) }
                          },
                          onUpNext: openSuggested)
                    .id(song.url)
                    .overlay {
                        if isLoading {
                            ProgressView().controlSize(.large)
                                .padding(24)
                                .background(.black.opacity(0.8), in: .rect(cornerRadius: 16))
                        } else if let message {
                            Text(message)
                                .multilineTextAlignment(.center)
                                .padding(16)
                                .background(.black.opacity(0.9), in: .rect(cornerRadius: 22))
                                .padding(.horizontal, 24)
                        }
                    }
              }
              // Les commandes se replient et le texte gagne leur hauteur.
              if !controlsHidden {
              Divider()
              Group {
                  if isWide {
                      // La bande de l'heure existe seulement si iOS la réserve à droite.
                      // 208 points : trois tuiles par rangée, ou un moins, la tonalité et un plus, chacun d'au moins 56 de large.
                      let strip = insets.trailing
                      sideControls(width: max(208, strip + 34), top: isClosed ? 10 : strip > 40 ? 130 : 8, isClosed: isClosed)
                  } else { controls(isCompact: isCompact, isNarrow: isPad && proxy.size.width < 400) }
              }
              // Toute la zone de la barre d'accueil reste libre : un toucher là ouvre Siri ou quitte l'app.
              .padding(.bottom, insets.bottom + 12)
              .background(isWide ? Palette.background : Palette.panel)
              }
            }
            .overlay(alignment: .bottomTrailing) {
                if controlsHidden {
                    Button(action: showControls) {
                        Image(systemName: "slider.horizontal.3")
                            .font(.title3.bold())
                            .frame(width: 56, height: 56)
                            .background(Palette.panel, in: .circle)
                            .overlay(Circle().stroke(.white.opacity(0.35), lineWidth: 1))
                            .contentShape(.circle)
                    }
                    .accessibilityLabel("Afficher les commandes")
                    .foregroundStyle(.primary)
                    .padding(.trailing, 16)
                    .padding(.bottom, insets.bottom + 12)
                    .transition(.opacity)
                }
            }
            .ignoresSafeArea(edges: isPad ? ignored.subtracting(.top) : ignored)
        }
        .background(Palette.background)
        .sheet(item: $tappedChord) { chord in
            PianoChordView(chord: chord.name)
                .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $showsKeys) {
            KeyChooserView(song: song, analysis: keys, onChange: change)
        }
        .sheet(isPresented: $showsFiling) {
            AddToPlaylistView(song: song)
        }
        .sheet(isPresented: $editsNote) {
            NoteEditorView(title: song.title, note: song.note) { value in change { $0.note = value } }
        }
        .onChange(of: song.text, initial: true) { keys = KeyFinder.Analysis(text: song.text ?? "") }
        // Écran fermé en vertical : l'heure et le réseau laissent la place au morceau. Ouvert, on les garde.
        .onGeometryChange(for: Bool.self) { $0.size.height > $0.size.width && $0.size.width < 560 } action: { hidesStatusBar = $0 && !isPad }
        .statusBarHidden(hidesStatusBar)
        // Écran fermé en vertical seulement ; en paysage, les commandes restent : élargir le texte le ferait sauter.
        .onGeometryChange(for: Bool.self) { $0.size.height > $0.size.width && $0.size.width < 560 } action: { isClosedScreen = $0 && !isPad }
        // Pendant le défilement, les commandes s'effacent après 10 secondes sans y toucher.
        .task(id: "\(isPlaying)-\(isClosedScreen)-\(controlsActivity)") {
            guard isPlaying, isClosedScreen else {
                withAnimation(.easeOut(duration: 0.25)) { controlsHidden = false }
                return
            }
            try? await Task.sleep(for: .seconds(10))
            if !Task.isCancelled {
                withAnimation(.easeOut(duration: 0.6)) { controlsHidden = true }
            }
        }
        // Un morceau affiché 10 secondes, y compris par Suivant et Précédent, entre dans l'historique ;
        // moins, c'est un toucher par erreur. Changer de morceau, en charger un autre ou fermer annule l'attente.
        .task(id: isLoading ? "" : song.url) {
            guard !isLoading else { return }
            try? await Task.sleep(for: .seconds(10))
            if !Task.isCancelled {
                library.markPlayed(song)
                transitions.record(song.url)
            }
        }
        // Jamais dans body : le moteur parcourt toute la bibliothèque, et les ambiances prennent des secondes.
        .task(id: song.url) { await suggestNext() }
        .task {
            // iOS peut rendre le clavier à la recherche pendant la transition vers le lecteur.
            dismissKeyboard()
            try? await Task.sleep(for: .seconds(0.4))
            dismissKeyboard()
        }
    }

    /// Hauteur des cibles : assez grandes pour viser sans regarder, la rangée du bas loin de la barre d'accueil.
    private static let rowHeight: CGFloat = 60
    /// Paysage : un peu moins haut, pour que la colonne tienne entière sous l'heure.
    private static let sideHeight: CGFloat = 56

    /// Duo ouvert : l'heure occupe le haut à droite, le titre se place dans la même bande, à sa gauche.
    private func header(topInset: CGFloat, isClosed: Bool, isCompact: Bool, trailing: CGFloat) -> some View {
        HStack(spacing: 10) {
            // Écran fermé : la caméra est en haut à gauche, le retour passe à droite après l'étoile et le drapeau.
            if !isClosed { iconButton("chevron.left", label: "Retour à la liste") { dismiss() } }
            VStack(alignment: .leading, spacing: 0) {
                Text(song.title).font(.headline).lineLimit(2).minimumScaleFactor(0.8)
                Text(song.artist).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            // Cibles de 44 points jointives : avec « Ranger » en plus, le titre garde presque toute sa largeur.
            HStack(spacing: 0) {
                markButtons(side: false)
                fileButton(side: false)
                if isClosed {
                    iconButton("chevron.left", label: "Retour à la liste") { dismiss() }
                } else if !isCompact {
                    // Fenêtre étroite d'iPad : comme sur l'écran fermé, le titre garde la place de précédent et suivant.
                    iconButton("backward.end.fill", label: "Morceau précédent") { go(-1) }
                    iconButton("forward.end.fill", label: "Morceau suivant") { go(1) }
                }
            }
        }
        .padding(.leading, 16)
        .padding(.trailing, isClosed ? trailing + 6 : topInset > 30 ? 180 : 16)
        .padding(.top, 6)
        .frame(minHeight: max(56, topInset))
        .clearOfWindowControls()
    }

    // Portrait, ouvert ou fermé : deux rangées plutôt que des boutons rétrécis. « Défiler » et l'affichage
    // sont en diagonale et de couleurs différentes pour ne pas les confondre. Fermé (ou fenêtre étroite d'iPad), pincer règle
    // la taille : la recherche prend sa place.
    private func controls(isCompact: Bool, isNarrow: Bool) -> some View {
        let height = Self.rowHeight
        return VStack(spacing: 10) {
            if isNarrow {
                // Fenêtre d'iPad de moins de 400 points : trois rangées, sinon les moins et les plus passent sous 44 points.
                HStack(spacing: 10) {
                    playButton(height: height)
                    noteButton(height: height).frame(width: 64)
                    searchButton(height: height).frame(width: 64)
                }
                speedStepper(height: height)
                HStack(spacing: 10) {
                    keyStepper(height: height)
                    modeButton(height: height).frame(width: 96)
                }
            } else {
                HStack(spacing: 10) {
                    playButton(height: height)
                    speedStepper(height: height)
                    noteButton(height: height).frame(width: 64)
                    if !isCompact { searchButton(height: height).frame(width: 64) }
                }
                HStack(spacing: 10) {
                    keyStepper(height: height)
                    if isCompact { searchButton(height: height).frame(width: 64) } else { sizeStepper(height: height) }
                    modeButton(height: height).frame(width: 96)
                }
            }
        }
        .padding(.horizontal, 16).padding(.top, 10)
        // Grand iPad : centrées plutôt qu'étirées ; le Duo ouvert (626 points) reste sous la limite.
        .frame(maxWidth: 660)
        .frame(maxWidth: .infinity)
    }

    // Paysage : tout tient dans la bande de droite, sous l'heure ; le texte garde le reste de l'écran.
    private func sideControls(width: CGFloat, top: CGFloat, isClosed: Bool) -> some View {
        ViewThatFits(in: .vertical) {
            sideColumn(isClosed: isClosed, playHeight: 64)
            // Sous la bande de l'heure, la colonne ne tient entière qu'avec « Défiler » à la hauteur des autres boutons.
            sideColumn(isClosed: isClosed, playHeight: Self.sideHeight)
            ScrollView(showsIndicators: false) { sideColumn(isClosed: isClosed, playHeight: Self.sideHeight) }
        }
        .padding(.leading, 4).padding(.trailing, 16).padding(.top, top)
        .frame(width: width)
        .frame(maxHeight: .infinity)
    }

    /// Ouvert, calée en bas : le vide reste sous l'heure, où iOS peut afficher ses propres éléments.
    /// Fermé, calée en haut : selon le sens du paysage, la caméra arrive en bas à droite.
    /// Retour en haut, étoile et drapeau en bas sur les deux écrans ; trois boutons par rangée au plus pour garder 56 points de large.
    /// Note et « Ranger » partagent des rangées existantes : une rangée de plus ferait défiler la colonne sous l'heure.
    private func sideColumn(isClosed: Bool, playHeight: CGFloat) -> some View {
        let height = Self.sideHeight
        return VStack(spacing: 10) {
            if !isClosed { Spacer(minLength: 0) }
            HStack(spacing: 10) {
                tile("chevron.left", label: "Retour à la liste", height: height) { dismiss() }
                if isClosed {
                    searchButton(height: height)
                } else {
                    tile("backward.end.fill", label: "Morceau précédent", height: height) { go(-1) }
                    tile("forward.end.fill", label: "Morceau suivant", height: height) { go(1) }
                }
            }
            HStack(spacing: 10) {
                playButton(height: playHeight)
                noteButton(height: playHeight).frame(width: 56)
            }
            speedStepper(height: height)
            keyStepper(height: height)
            if !isClosed { sizeStepper(height: height) }
            HStack(spacing: 10) {
                modeButton(height: height)
                fileButton(side: true).frame(width: 56)
            }
            HStack(spacing: 10) {
                if !isClosed { searchButton(height: height) }
                markButtons(side: true)
            }
            if isClosed { Spacer(minLength: 0) }
        }
    }

    private func speedStepper(height: CGFloat) -> some View {
        stepper(label: "Vitesse", height: height, minus: { changeSpeed(by: -5) }, plus: { changeSpeed(by: 5) }) {
            valueLabel(icon: "speedometer", "\(Int(shownSpeed))")
        }
    }

    private func keyStepper(height: CGFloat) -> some View {
        stepper(label: "Ton", height: height,
                // Ramené dans −6…+5 comme dans la feuille Tonalité : +7 et −5, c'est la même tonalité.
                minus: { change { $0.transpose = KeyFinder.Analysis.normalized($0.transpose - 1) } },
                plus: { change { $0.transpose = KeyFinder.Analysis.normalized($0.transpose + 1) } }) {
            keyValue(height: height)
        }
    }

    private func sizeStepper(height: CGFloat) -> some View {
        stepper(label: "Texte", height: height,
                minus: { change { $0.scale = max(0.6, $0.scale - 0.1) } },
                plus: { change { $0.scale = min(2, $0.scale + 0.1) } }) {
            valueLabel(icon: "textformat.size", "\(Int((song.scale * 100).rounded()))%")
        }
    }

    /// Moins et plus séparés par la valeur : jamais l'un pour l'autre.
    private func stepper<Center: View>(label: String, height: CGFloat, minus: @escaping () -> Void, plus: @escaping () -> Void,
                                       @ViewBuilder center: () -> Center) -> some View {
        HStack(spacing: 10) {
            tile("minus", label: "\(label) moins", height: height, action: minus)
            center().frame(minWidth: 44)
            tile("plus", label: "\(label) plus", height: height, action: plus)
        }
    }

    private func valueLabel(icon: String, _ value: String) -> some View {
        VStack(spacing: 2) {
            Image(systemName: icon).font(.footnote).foregroundStyle(.secondary)
            Text(value).font(.headline).monospacedDigit().lineLimit(1).fixedSize()
        }
    }

    /// Normalisé aussi à l'affichage : un ancien réglage à +7 se lit −5, comme dans la feuille.
    private var transposeText: String {
        let steps = KeyFinder.Analysis.normalized(song.transpose)
        return steps > 0 ? "+\(steps)" : "\(steps)"
    }

    /// La tonalité jouée, d'après les accords du morceau ; la toucher ouvre le choix. Sans accords, le décalage seul.
    @ViewBuilder
    private func keyValue(height: CGFloat) -> some View {
        if let key = keys.origin?.transposed(by: song.transpose) {
            Button { showsKeys = true } label: {
                VStack(spacing: 0) {
                    Text(key.shortName).font(.headline).lineLimit(1).minimumScaleFactor(0.7)
                    Text(transposeText).font(.caption2.bold()).monospacedDigit().foregroundStyle(.secondary)
                }
                .padding(.horizontal, 4)
                .frame(minWidth: 52, minHeight: height)
                .tileBackground()
                .foregroundStyle(Palette.chord)
                .contentShape(.rect)
            }
            .accessibilityLabel("Tonalité : \(key.name), \(transposeText == "0" ? "d'origine" : transposeText). Toucher pour choisir")
        } else {
            valueLabel(icon: "music.note", transposeText)
        }
    }

    /// Cible entourée, sur la barre comme dans la colonne de paysage : on voit où toucher sans regarder longtemps.
    private func tile(_ icon: String, label: String, height: CGFloat, tint: Color = .primary, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.title3.bold())
                .frame(maxWidth: .infinity, minHeight: height)
                .tileBackground()
                .contentShape(.rect)
        }
        .accessibilityLabel(label)
        .foregroundStyle(tint)
    }

    private func searchButton(height: CGFloat) -> some View {
        tile("magnifyingglass", label: "Rechercher un morceau", height: height) { onSearch(song) }
    }

    /// Étoile « Mes favoris » puis drapeau « À travailler », toujours côte à côte, remplis et jaunes quand le morceau y est.
    @ViewBuilder
    private func markButtons(side: Bool) -> some View {
        let isFavorite = favorites.contains(song.url)
        markButton(isFavorite ? "star.fill" : Favorites.icon, isOn: isFavorite,
                   label: isFavorite ? "Retirer de Mes favoris" : "Ajouter à Mes favoris", side: side, action: toggleFavorite)
        let isWork = workList.contains(song.url)
        markButton(isWork ? "flag.fill" : WorkList.icon, isOn: isWork,
                   label: isWork ? "Retirer de À travailler" : "Ajouter à À travailler", side: side, action: toggleWork)
    }

    /// « Ranger » : coché et jaune dès que le morceau est dans une de mes playlists ou un concert.
    @ViewBuilder
    private func fileButton(side: Bool) -> some View {
        let isFiled = !myPlaylists.lists(containing: song.url).isEmpty || concerts.all.contains { !$0.positions(of: song.url).isEmpty }
        markButton(isFiled ? "text.badge.checkmark" : "text.badge.plus", isOn: isFiled,
                   label: isFiled ? "Ranger dans une playlist, déjà rangé" : "Ranger dans une playlist", side: side) {
            controlsActivity += 1
            showsFiling = true
        }
        // Comme la note : rien à ranger tant que le morceau suivant se charge.
        .disabled(isLoading)
    }

    private func noteButton(height: CGFloat) -> some View {
        let hasNote = !(song.note ?? "").isEmpty
        return tile("square.and.pencil", label: hasNote ? "Modifier la note" : "Ajouter une note", height: height,
                    tint: hasNote ? Palette.chord : .primary) {
            controlsActivity += 1
            editsNote = true
        }
        // La feuille suivrait le morceau chargé entre-temps et y écrirait la note tapée pour celui-ci.
        .disabled(isLoading)
    }

    @ViewBuilder
    private func markButton(_ icon: String, isOn: Bool, label: String, side: Bool, action: @escaping () -> Void) -> some View {
        let tint = isOn ? Palette.chord : Color.primary
        if side {
            tile(icon, label: label, height: Self.sideHeight, tint: tint, action: action)
        } else {
            iconButton(icon, label: label, tint: tint, action: action)
        }
    }

    private func playButton(height: CGFloat) -> some View {
        Button { isPlaying.toggle() } label: {
            Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                .font(.title.bold())
                .frame(maxWidth: .infinity, minHeight: height)
                .background(Palette.button, in: .rect(cornerRadius: 22))
                .foregroundStyle(.black)
                .contentShape(.rect)
        }
        .accessibilityLabel(isPlaying ? "Pause" : "Lecture")
    }

    /// Chaque affichage a sa vitesse ; tant qu'elle n'est pas réglée, 70 % du complet en paroles seules, la même en accords seuls.
    private var shownSpeed: Double {
        switch mode {
        case .full: song.speed
        case .lyrics: song.lyricsSpeed ?? max(5, (song.speed * 0.7 / 5).rounded() * 5)
        case .chords: song.chordsSpeed ?? song.speed
        }
    }

    private func changeSpeed(by step: Double) {
        let value = min(150, max(5, shownSpeed + step))
        change {
            switch mode {
            case .full: $0.speed = value
            case .lyrics: $0.lyricsSpeed = value
            case .chords: $0.chordsSpeed = value
            }
        }
    }

    /// Le bouton montre l'affichage en cours ; « Complet » est le plus long des trois libellés.
    private func modeButton(height: CGFloat) -> some View {
        Button(action: cycleMode) {
            Text(mode.label)
                .font(.headline.bold())
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity, minHeight: height)
                .background(Palette.section, in: .rect(cornerRadius: 20))
                .foregroundStyle(.black)
                .contentShape(.rect)
        }
        .accessibilityLabel(modeDescription)
    }

    private var modeDescription: String { "Affichage : \(mode.label). Toucher pour passer à \(mode.next.label)" }

    private func cycleMode() {
        mode = mode.next
        controlsActivity += 1
    }

    /// En-tête : 56 points de haut, comme les autres commandes, sans prendre la largeur du titre.
    private func iconButton(_ icon: String, label: String, tint: Color = .primary, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).frame(width: 44, height: 56).contentShape(.rect)
        }
        .accessibilityLabel(label)
        .foregroundStyle(tint)
    }

    private func toggleWork() {
        workList.toggle(song.url)
        controlsActivity += 1
        flash(workList.contains(song.url) ? "Ajouté à À travailler" : "Retiré de À travailler")
    }

    private func toggleFavorite() {
        favorites.toggle(song.url)
        controlsActivity += 1
        guard favorites.contains(song.url) else {
            flash("Retiré des favoris")
            return
        }
        // Déjà rangé dans une de mes playlists : le dire évite d'aller l'y ajouter une seconde fois.
        let lists = myPlaylists.lists(containing: song.url)
        switch lists.count {
        case 0: flash("Ajouté aux favoris")
        case 1: flash("Ajouté aux favoris · déjà dans « \(lists[0].name) »", seconds: 2.5)
        default: flash("Ajouté aux favoris · déjà dans \(lists.count) playlists", seconds: 2.5)
        }
    }

    private func flash(_ text: String, seconds: Double = 1.5) {
        message = text
        Task {
            try? await Task.sleep(for: .seconds(seconds))
            if message == text { message = nil }
        }
    }

    private func showControls() {
        withAnimation(.easeOut(duration: 0.25)) { controlsHidden = false }
        controlsActivity += 1
    }

    /// Commandes cachées : le premier toucher les rappelle, le suivant met en pause ou relance.
    private func textTapped() {
        if controlsHidden { showControls() } else { isPlaying.toggle() }
    }

    private func change(_ edit: (inout Song) -> Void) {
        edit(&song)
        controlsActivity += 1
        library.update(song)
    }

    /// Passe au morceau voisin de la playlist et le charge s'il ne l'est pas encore.
    /// Un morceau illisible (tab interactive, réseau) est sauté pour ne jamais rester bloqué.
    private func go(_ step: Int) {
        guard !isLoading else { return }
        leaveSong()
        Task {
            isLoading = true
            defer { isLoading = false }
            var current = song
            // Sur une suggestion hors de la playlist : Suivant part du morceau quitté, Précédent revient sur lui.
            if let anchor, !isInPlaylist(song) {
                current = step > 0 ? anchor : library.neighbour(of: anchor, step: 1, in: playlist) ?? anchor
            }
            for _ in 0..<4 {
                guard let next = library.neighbour(of: current, step: step, in: playlist) else { return }
                if let ready = await loaded(next) {
                    song = ready
                    return
                }
                current = next
            }
            // Pas d'attente ici : tant que le chargement tourne, le message resterait caché derrière.
            flash("Morceaux indisponibles. Essaie en Wi-Fi.", seconds: 2.5)
        }
    }

    /// Ouvre une suggestion ; la playlist ne change pas. Le morceau en cours n'est quitté qu'une fois la suggestion chargée.
    private func openSuggested(_ url: String) {
        guard !isLoading, let next = library.songs.first(where: { $0.url == url }) else { return }
        Task {
            isLoading = true
            defer { isLoading = false }
            guard let ready = await loaded(next) else {
                flash("Morceau indisponible. Essaie en Wi-Fi.", seconds: 2.5)
                return
            }
            if isInPlaylist(song) { anchor = song }
            leaveSong()
            song = ready
        }
    }

    private func isInPlaylist(_ song: Song) -> Bool {
        library.songs(in: playlist).contains { $0.url == song.url }
    }

    /// Changer de morceau repart du début, en affichage complet.
    private func leaveSong() {
        isPlaying = false
        mode = .full
        resume = false
    }

    /// Le morceau avec ses paroles, demandées à UG seulement s'il ne les a pas encore ; nil si elles ne viennent pas.
    private func loaded(_ next: Song) async -> Song? {
        if next.isReady { return next }
        guard let page = try? await loader.song(at: next.url) else { return nil }
        library.store(url: next.url, title: next.title, artist: next.artist, text: page.text)
        return library.songs.first { $0.url == next.url }
    }

    /// D'abord avec les ambiances connues ; puis, si Apple Intelligence est là, dès que ce morceau a la sienne.
    /// Les plus proches sans ambiance sont notés ensuite pour les morceaux suivants, sans refaire la liste affichée.
    private func suggestNext() async {
        let current = song
        let playedAfter = transitions.next(after: current.url)
        let songs = Dictionary(library.songs.map { ($0.url, $0) }, uniquingKeysWith: { first, _ in first })
        func candidate(_ song: Song) -> SuggestionCandidate {
            SuggestionCandidate(url: song.url, title: song.title, artist: song.artist,
                                language: library.language(of: song), decade: library.decade(of: song),
                                isReady: song.isReady, mood: moods.mood(for: song.url))
        }
        func refresh() -> [SuggestionCandidate] {
            let all = library.songs.map(candidate)
            let found = SuggestionEngine.suggestions(for: candidate(current), among: all, playedAfter: playedAfter)
            upNext = (current.url, found.compactMap { suggestion in
                songs[suggestion.url].map { UpNextRow(url: $0.url, title: $0.title, artist: $0.artist,
                                                      reason: suggestion.reason, isReady: $0.isReady) }
            })
            return all
        }
        _ = refresh()
        guard moods.isAvailable else { return }
        // Quelques secondes pour ce morceau seul : sa propre ambiance compte tout de suite.
        if moods.mood(for: current.url) == nil {
            await moods.analyze([current])
            guard !Task.isCancelled else { return }
        }
        let all = refresh()
        // Douze au plus, les plus proches d'abord : le modèle d'Apple prend plusieurs secondes par morceau.
        let close = SuggestionEngine.suggestions(for: candidate(current), among: all.filter { $0.isReady && $0.mood == nil },
                                                 playedAfter: playedAfter, limit: 12)
        await moods.analyze(close.compactMap { songs[$0.url] })
    }
}

private extension View {
    /// Fond des cibles entourées, sur la barre du bas comme dans la colonne de paysage.
    func tileBackground() -> some View {
        background(Palette.background, in: .rect(cornerRadius: 17))
            .overlay(RoundedRectangle(cornerRadius: 17).stroke(.white.opacity(0.35), lineWidth: 1))
    }

    /// iPad en fenêtre (iPadOS 26) : fermer, réduire et disposer prennent le coin haut gauche, que la zone sûre ne contourne pas.
    @MainActor @ViewBuilder func clearOfWindowControls() -> some View {
        if #available(iOS 26, *), isPad {
            containerCornerOffset(.leading, sizeToFit: true)
        } else {
            self
        }
    }
}

private struct TappedChord: Identifiable {
    let name: String
    var id: String { name }
}

/// Ce que montre le lecteur ; un seul bouton fait tourner complet → paroles → accords.
enum SheetMode {
    case full, lyrics, chords

    var label: String {
        switch self {
        case .full: "Complet"
        case .lyrics: "Paroles"
        case .chords: "Accords"
        }
    }

    var next: SheetMode {
        switch self {
        case .full: .lyrics
        case .lyrics: .chords
        case .chords: .full
        }
    }
}

struct UpNextRow: Equatable, Identifiable {
    let url: String
    let title: String
    let artist: String
    let reason: String
    /// Comme dans la liste : sans paroles chargées, la ligne le dit avant qu'on la touche hors réseau.
    let isReady: Bool
    var id: String { url }
}

/// « À jouer ensuite », hébergé sous le texte dans le même défilement : on le voit en arrivant à la fin.
private struct UpNextView: View {
    let rows: [UpNextRow]
    /// Taille du texte du morceau : à 140 % (réglage par défaut) les tailles de base, jusqu'à un tiers de plus.
    let scale: Double
    let onOpen: (String) -> Void

    var body: some View {
        let factor = min(1.35, max(1, scale / 1.4))
        VStack(alignment: .leading, spacing: 10) {
            Text("À jouer ensuite")
                .font(.system(size: 22 * factor, weight: .bold))
                .foregroundStyle(Palette.section)
                .accessibilityAddTraits(.isHeader)
            ForEach(rows) { row in
                Button { onOpen(row.url) } label: {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(row.title).font(.system(size: 19 * factor, weight: .semibold)).foregroundStyle(.white).lineLimit(2)
                            Text(row.artist).font(.system(size: 16 * factor)).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer(minLength: 8)
                        VStack(alignment: .trailing, spacing: 3) {
                            Text(row.reason).font(.system(size: 14 * factor)).foregroundStyle(.secondary).lineLimit(1)
                            if !row.isReady { Text("À charger").font(.system(size: 14 * factor)).foregroundStyle(Palette.chord) }
                        }
                    }
                    .padding(.horizontal, 16).padding(.vertical, 8)
                    .frame(maxWidth: .infinity, minHeight: 64 * factor, alignment: .leading)
                    .background(Palette.panel, in: .rect(cornerRadius: 14))
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(row.title), \(row.artist). \(row.reason)\(row.isReady ? "" : ". À charger")")
                .accessibilityHint("Ouvre ce morceau")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // Racine à part, hors de l'arbre de l'app : elle n'hérite ni du mode sombre ni de la teinte.
        .environment(\.colorScheme, .dark)
    }
}

/// Note perso, en tête du texte dans le même défilement : lue en ouvrant le morceau, elle part avec le texte.
private struct NoteBannerView: View {
    let text: String
    let onEdit: () -> Void

    var body: some View {
        Button(action: onEdit) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: "square.and.pencil").foregroundStyle(Palette.chord)
                Text(text).font(.system(size: 17)).foregroundStyle(.white).multilineTextAlignment(.leading)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
            .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
            .background(Palette.panel, in: .rect(cornerRadius: 14))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Note : \(text)")
        .accessibilityHint("Modifier la note")
        // Racine à part, comme « À jouer ensuite ».
        .environment(\.colorScheme, .dark)
    }
}

/// Texte à chasse fixe qui ne revient jamais à la ligne, pour garder les accords alignés.
struct SheetView: UIViewRepresentable {
    /// Où en était le dernier morceau refermé, pour y revenir après un clic par erreur.
    static var lastOffset: CGFloat = 0

    let song: Song
    let mode: SheetMode
    let speed: Double
    @Binding var isPlaying: Bool
    let startOffset: CGFloat?
    let topInset: CGFloat
    let sideInset: CGFloat
    let upNext: [UpNextRow]
    /// Vide : pas d'encart.
    let note: String
    let onNote: () -> Void
    let onScale: (Double) -> Void
    let onBack: () -> Void
    let onTap: () -> Void
    let onChord: (String) -> Void
    let onUpNext: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(isPlaying: $isPlaying) }

    func makeUIView(context: Context) -> UIScrollView {
        let scroll = SheetScrollView()
        scroll.onWidthChange = { [weak coordinator = context.coordinator] in coordinator?.layout() }
        scroll.backgroundColor = .clear
        scroll.alwaysBounceVertical = true
        scroll.isAccessibilityElement = false
        scroll.accessibilityIdentifier = "sheet"
        let label = context.coordinator.label
        label.numberOfLines = 0
        label.accessibilityIdentifier = "sheet.text"
        scroll.addSubview(label)
        scroll.addSubview(context.coordinator.footer.view)
        scroll.addSubview(context.coordinator.noteHost.view)
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tapped(_:)))
        tap.delegate = context.coordinator
        scroll.addGestureRecognizer(tap)
        scroll.addGestureRecognizer(UIPinchGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.pinched)))
        let back = UIPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.swipedRight))
        back.delegate = context.coordinator
        scroll.addGestureRecognizer(back)
        scroll.panGestureRecognizer.require(toFail: back)
        context.coordinator.scroll = scroll
        context.coordinator.pendingOffset = startOffset
        return scroll
    }

    func updateUIView(_ scroll: UIScrollView, context: Context) {
        let coordinator = context.coordinator
        coordinator.isPlayingBinding = $isPlaying
        coordinator.speed = speed
        if coordinator.topInset != topInset || coordinator.sideInset != sideInset {
            coordinator.topInset = topInset
            coordinator.sideInset = sideInset
            coordinator.layout()
        }
        coordinator.onScale = onScale
        coordinator.onBack = onBack
        coordinator.onTap = onTap
        coordinator.onChord = onChord
        coordinator.onUpNext = onUpNext
        coordinator.onNote = onNote
        // Avant le texte : sa mise en page tient compte de l'encart d'un coup.
        coordinator.setNote(note)
        coordinator.render(song: song, mode: mode)
        coordinator.setUpNext(upNext)
        coordinator.setPlaying(isPlaying)
    }

    static func dismantleUIView(_ uiView: UIScrollView, coordinator: Coordinator) {
        lastOffset = uiView.contentOffset.y
        coordinator.setPlaying(false)
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        let label = UILabel()
        weak var scroll: UIScrollView?
        var isPlayingBinding: Binding<Bool>
        var speed: Double = 30
        private var link: CADisplayLink?
        private var accumulated: CGFloat = 0
        private var signature = ""
        private var lines: [Chords.Line] = []
        /// Les lignes telles qu'affichées (après passage à la ligne), pour retrouver l'accord touché.
        private var visible: [Chords.Line] = []
        private var columnWidth: CGFloat = 10
        private var scale: Double = 1

        init(isPlaying: Binding<Bool>) { isPlayingBinding = isPlaying }

        var onScale: (Double) -> Void = { _ in }
        var onBack: () -> Void = {}
        var onTap: () -> Void = {}
        var onChord: (String) -> Void = { _ in }
        var onUpNext: (String) -> Void = { _ in }
        var onNote: () -> Void = {}
        private var upNext: [UpNextRow] = []
        /// Taille avec laquelle les suggestions ont été faites : elles suivent celle du texte.
        private var footerScale: Double = 0
        private var note = ""
        /// Les suggestions sous le texte. Le bouton passe par onUpNext, la vue n'est refaite que si les lignes ou la taille changent.
        fileprivate lazy var footer: UIHostingController<UpNextView> = Self.host(UpNextView(rows: [], scale: 1, onOpen: { _ in }))
        /// La note au-dessus du texte ; le toucher passe par onNote.
        fileprivate lazy var noteHost: UIHostingController<NoteBannerView> = Self.host(NoteBannerView(text: "", onEdit: {}))

        private static func host<Content: View>(_ view: Content) -> UIHostingController<Content> {
            let host = UIHostingController(rootView: view)
            host.view.backgroundColor = .clear
            host.view.isHidden = true
            // Dans le défilement, les marges de sécurité décaleraient les lignes selon la position.
            host.safeAreaRegions = []
            return host
        }
        private var pinchStart: Double = 1
        private var pointsPerSecond: Double = 20
        var pendingOffset: CGFloat?
        var topInset: CGFloat = 0
        var sideInset: CGFloat = 16

        @objc func tapped(_ gesture: UITapGestureRecognizer) {
            if let chord = chord(at: gesture.location(in: label)) { onChord(chord) } else { onTap() }
        }

        /// La ligne vient de TextKit, avec le texte et la largeur du label ; la colonne, de la chasse fixe.
        private func chord(at point: CGPoint) -> String? {
            guard let text = label.attributedText, text.length > 0,
                  point.y >= 0, point.y < label.bounds.height else { return nil }
            let storage = NSTextStorage(attributedString: text)
            let manager = NSLayoutManager()
            let container = NSTextContainer(size: CGSize(width: label.bounds.width, height: .greatestFiniteMagnitude))
            container.lineFragmentPadding = 0
            manager.addTextContainer(container)
            storage.addLayoutManager(manager)
            // usedRect ne calcule pas la mise en page lui-même : sans ça il vaut 0.
            manager.ensureLayout(for: container)
            // Si UILabel et TextKit diffèrent d'un rien par ligne, l'écart s'accumulerait en bas des longs morceaux.
            let used = manager.usedRect(for: container).height
            let y = point.y * used / label.bounds.height
            let index = manager.characterIndex(for: CGPoint(x: point.x, y: y), in: container,
                                               fractionOfDistanceBetweenInsertionPoints: nil)
            let row = (text.string as NSString).substring(to: min(index, text.length)).reduce(0) { $1 == "\n" ? $0 + 1 : $0 }
            guard row < visible.count, visible[row].kind == .chord else { return nil }
            return Self.chord(in: visible[row].text, at: Int((point.x / columnWidth).rounded(.down)))
        }

        /// L'accord le plus proche de la colonne, à un caractère près de chaque côté ; jamais un « | » ou un « x2 ».
        static func chord(in line: String, at column: Int) -> String? {
            let characters = Array(line)
            var best: (distance: Int, chord: String)?
            var start = 0
            while start < characters.count {
                guard !characters[start].isWhitespace else { start += 1; continue }
                var end = start
                while end < characters.count, !characters[end].isWhitespace { end += 1 }
                let word = String(characters[start..<end])
                let distance = column < start ? start - column : column >= end ? column - end + 1 : 0
                if distance <= 1, distance < (best?.distance ?? 2), Chords.isChordLine(word) { best = (distance, word) }
                start = end
            }
            return best?.chord
        }

        @objc func pinched(_ gesture: UIPinchGestureRecognizer) {
            switch gesture.state {
            case .began:
                pinchStart = scale
            case .changed:
                let value = min(2, max(0.6, (pinchStart * gesture.scale * 20).rounded() / 20))
                if value != scale { onScale(value) }
            default:
                break
            }
        }

        // Le texte ne défile jamais à l'horizontale : glisser vers la droite, partout, ramène à la liste.
        @objc func swipedRight(_ gesture: UIPanGestureRecognizer) {
            guard gesture.state == .changed else { return }
            if gesture.translation(in: gesture.view).x > 70 {
                gesture.isEnabled = false
                onBack()
            }
        }

        func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
            guard let pan = gesture as? UIPanGestureRecognizer else { return true }
            let velocity = pan.velocity(in: pan.view)
            return velocity.x > 0 && velocity.x > abs(velocity.y) * 2
        }

        // Un toucher sur une suggestion ou sur la note reste à son bouton : ni pause, ni clavier d'accord, ni touche annulée.
        func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard gesture is UITapGestureRecognizer, let view = touch.view else { return true }
            return !view.isDescendant(of: footer.view) && !view.isDescendant(of: noteHost.view)
        }

        func setUpNext(_ rows: [UpNextRow]) {
            guard rows != upNext || scale != footerScale else { return }
            // Lignes à l'écran : les remplacer ferait toucher un autre morceau que celui visé ; elles changeront hors de la vue.
            if rows != upNext, let scroll, !upNext.isEmpty, scroll.bounds.intersects(footer.view.frame) { return }
            upNext = rows
            footerScale = scale
            footer.rootView = UpNextView(rows: rows, scale: scale, onOpen: { [weak self] url in self?.onUpNext(url) })
            footer.view.isHidden = rows.isEmpty
            placeFooter()
        }

        func setNote(_ text: String) {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed != note else { return }
            note = trimmed
            noteHost.rootView = NoteBannerView(text: trimmed, onEdit: { [weak self] in self?.onNote() })
            noteHost.view.isHidden = trimmed.isEmpty
            layout()
        }

        func render(song: Song, mode: SheetMode) {
            let key = "\(song.url)|\(song.transpose)|\(song.scale)|\(mode)"
            guard key != signature else { return }
            signature = key
            scale = song.scale
            let text = song.text ?? ""
            // Transposé, l'accord s'écrit comme dans sa nouvelle tonalité : « Si♭ majeur » montre Bb, pas A#.
            // Do majeur et La mineur n'ont pas d'armure : on garde l'écriture du texte (E/G#, pas E/Ab).
            let target = KeyFinder.Analysis(text: text).origin?.transposed(by: song.transpose)
            let flats = target.flatMap { $0.accidentals == 0 ? nil : $0.usesFlats } ?? Chords.prefersFlats(text)
            lines = text.components(separatedBy: "\n").compactMap { raw in
                var line = raw
                while line.last?.isWhitespace == true { line.removeLast() }
                if Chords.isSection(line) { return Chords.Line(text: line, kind: .section) }
                if Chords.isChordLine(line) {
                    if mode == .lyrics { return nil }
                    return Chords.Line(text: Chords.transpose(line, by: song.transpose, flats: flats), kind: .chord)
                }
                // Accords seuls : les paroles partent, les lignes vides restent pour le tri qui suit.
                if mode == .chords, !line.isEmpty { return nil }
                return Chords.Line(text: line, kind: .lyric)
            }
            if mode != .full { lines = Chords.withoutInnerBlanks(lines) }
            layout()
        }

        func layout() {
            guard let scroll, scroll.bounds.width > 0 else { return }
            let inset = sideInset
            let available = scroll.bounds.width - inset * 2
            let unit = ("M" as NSString).size(withAttributes: [.font: UIFont.monospacedSystemFont(ofSize: 100, weight: .regular)]).width / 100
            // Taille liée à la largeur de l'écran, pas à la ligne la plus longue : une longue ligne
            // passe à la ligne au lieu de rapetisser tout le morceau.
            // iPad : plafonnée à 20 points de base (avant le réglage du morceau), sinon le texte devient énorme sur 13 pouces.
            let base = max(14, available / 35)
            let size = (scroll.traitCollection.userInterfaceIdiom == .pad ? min(20, base) : base) * scale
            visible = Chords.wrap(lines, width: max(10, Int(available / (size * unit))))
            columnWidth = ("M" as NSString).size(withAttributes: [.font: UIFont.monospacedSystemFont(ofSize: size, weight: .bold)]).width
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineSpacing = size * 0.18
            paragraph.lineBreakMode = .byClipping
            let output = NSMutableAttributedString()
            for (index, line) in visible.enumerated() {
                output.append(NSAttributedString(string: line.text + (index < visible.count - 1 ? "\n" : ""), attributes: [
                    .font: UIFont.monospacedSystemFont(ofSize: size, weight: line.kind == .lyric ? .regular : .bold),
                    .foregroundColor: line.kind == .chord ? UIColor(Palette.chord) : line.kind == .section ? UIColor(Palette.section) : .white,
                    .paragraphStyle: paragraph,
                ]))
            }
            // Garde le même passage à l'écran quand le texte change de taille.
            let position = scroll.contentSize.height > 0 ? scroll.contentOffset.y / scroll.contentSize.height : 0
            label.attributedText = output
            let needed = label.sizeThatFits(CGSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude))
            var top = inset + topInset
            if !note.isEmpty {
                let height = noteHost.sizeThatFits(in: CGSize(width: available, height: .greatestFiniteMagnitude)).height
                noteHost.view.frame = CGRect(x: inset, y: top, width: available, height: height)
                top += height + 20
            }
            label.frame = CGRect(x: inset, y: top, width: available, height: needed.height)
            // Une vitesse de 30 parcourt tout le texte en 3 min 30, quels que soient sa taille et le mode.
            pointsPerSecond = Double(needed.height) / 210
            placeFooter()
            scroll.contentOffset.y = position * scroll.contentSize.height
            if let pendingOffset, !lines.isEmpty {
                scroll.contentOffset.y = pendingOffset
                self.pendingOffset = nil
            }
        }

        /// Les suggestions sous le texte. Le vide de fin rétrécit d'autant, sans descendre sous la marge : la main peut tout voir.
        private func placeFooter() {
            guard let scroll else { return }
            var extra: CGFloat = 0
            if !upNext.isEmpty, label.frame.width > 0 {
                let gap: CGFloat = 40
                let height = footer.sizeThatFits(in: CGSize(width: label.frame.width, height: .greatestFiniteMagnitude)).height
                footer.view.frame = CGRect(x: label.frame.minX, y: label.frame.maxY + gap, width: label.frame.width, height: height)
                extra = gap + height
            }
            scroll.contentSize = CGSize(width: scroll.bounds.width,
                                        height: label.frame.maxY + extra + max(sideInset, scroll.bounds.height * 0.55 - extra))
        }

        /// Fin du défilement automatique : la dernière ligne s'arrête au même endroit, quelle que soit la hauteur des suggestions.
        private func autoEnd(_ scroll: UIScrollView) -> CGFloat {
            min(scroll.contentSize.height, label.frame.maxY + max(sideInset, scroll.bounds.height * 0.55)) - scroll.bounds.height
        }

        func setPlaying(_ playing: Bool) {
            // En plein défilement, toucher le bas de l'écran met en pause ou rappelle les commandes, jamais une suggestion.
            footer.view.isUserInteractionEnabled = !playing
            noteHost.view.isUserInteractionEnabled = !playing
            if playing, link == nil {
                accumulated = 0
                // En fin de morceau, « Défiler » repart du début.
                if let scroll, scroll.contentOffset.y >= autoEnd(scroll) - 1 {
                    scroll.contentOffset.y = 0
                }
                let link = CADisplayLink(target: self, selector: #selector(tick))
                link.add(to: .main, forMode: .common)
                self.link = link
            } else if !playing {
                link?.invalidate()
                link = nil
            }
        }

        @objc private func tick(_ link: CADisplayLink) {
            guard let scroll, !scroll.isTracking, !scroll.isDecelerating else { return }
            accumulated += CGFloat(speed / 30 * pointsPerSecond * (link.targetTimestamp - link.timestamp))
            let scaleFactor = scroll.traitCollection.displayScale
            let step = (accumulated * scaleFactor).rounded(.down) / scaleFactor
            guard step > 0 else { return }
            accumulated -= step
            let end = autoEnd(scroll)
            if scroll.contentOffset.y >= end {
                isPlayingBinding.wrappedValue = false
                return
            }
            scroll.contentOffset.y = min(end, scroll.contentOffset.y + step)
        }
    }

    /// Recalcule la taille du texte quand la largeur change (ouverture du Duo, rotation).
    final class SheetScrollView: UIScrollView {
        var onWidthChange: (() -> Void)?
        private var lastWidth: CGFloat = 0

        override func layoutSubviews() {
            super.layoutSubviews()
            guard bounds.width != lastWidth else { return }
            lastWidth = bounds.width
            onWidthChange?()
        }
    }
}
