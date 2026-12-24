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
    /// Le morceau quitté et, pour en chercher une autre version, celui qui n'a pas de paroles en texte.
    let onSearch: (Song, TabInfo?) -> Void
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
    /// Le morceau suivant demandé à UG ; celui affiché reste là et utilisable en attendant.
    @State private var asked: TabInfo?
    @State private var loadStatus = LoadingCard.Status.loading
    @State private var loadTask: Task<Void, Never>?
    @State private var browsing: BrowserTarget?
    /// Déjà dans l'historique : annuler le chargement du suivant ne le compte pas une seconde fois.
    @State private var isCounted = false
    @State private var message: String?
    @State private var isPlaying = false
    @State private var mode = SheetMode.full
    /// Suggestions du morceau dont l'adresse est notée : celles du précédent ne s'affichent jamais sous le suivant.
    @State private var upNext: (url: String, rows: [UpNextRow]) = ("", [])
    /// Dernier morceau du programme joué, par nom de concert : la suite reprend après lui, même quand Rechercher a recréé le lecteur.
    private static var lastInProgram: [String: String] = [:]
    @State private var hidesStatusBar = false
    @State private var isClosedScreen = false
    @State private var controlsHidden = false
    @State private var controlsActivity = 0
    /// Accords et tonalité du morceau, relus seulement quand son texte change.
    @State private var keys = KeyFinder.Analysis(text: "")
    @State private var showsKeys = false
    @State private var showsColors = false

    private var isLoading: Bool { asked != nil && loadStatus == .loading }

    var body: some View {
        GeometryReader { proxy in
            // Duo ouvert en paysage : le texte à gauche, les commandes en colonne à droite.
            let isWide = proxy.size.width > proxy.size.height
            let insets = proxy.safeAreaInsets
            // Écran fermé : 466 points sur son petit côté, contre plus de 620 une fois ouvert.
            let isClosed = !isPad && min(proxy.size.width + insets.leading + insets.trailing,
                                         proxy.size.height + insets.top + insets.bottom) < 560
            let isClosedPortrait = isClosed && !isWide
            // Largeur vraiment occupée, avec les zones réservées sous lesquelles le lecteur passe.
            let width = proxy.size.width + (isWide ? insets.leading + insets.trailing : isClosedPortrait ? insets.trailing : 0)
            // Fenêtre étroite d'iPad : commandes réduites comme sur l'écran fermé, sinon les moins et les plus passent sous 64 points.
            let isCompact = isClosed || (isPad && width < 616)
            // Sous 462 points, une seule rangée les ferait passer sous 56 : il en faut deux.
            let isNarrow = isCompact && width < 462
            // 208 points : trois tuiles par rangée, ou un moins, la valeur et un plus, chacun d'au moins 56 de large.
            let sideWidth = max(208, insets.trailing + 34)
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
                    header(topInset: isPad ? 0 : insets.top, isClosed: isClosed, showsSearch: isCompact && !isNarrow, trailing: insets.trailing)
                    Divider().padding(.trailing, isClosedPortrait ? insets.trailing : 0)
                }
                SheetView(song: song, mode: mode, speed: shownSpeed, isPlaying: $isPlaying,
                          startOffset: resume ? SheetView.lastOffset : nil,
                          // Paysage fermé : la caméra cacherait la première ligne du morceau.
                          topInset: isClosed && isWide ? 28 : 0,
                          sideInset: isClosed && isWide ? 8 : 16,
                          upNext: upNext.url == song.url ? upNext.rows : [],
                          note: song.note ?? "",
                          // Pendant un chargement, le morceau peut changer sous la feuille : la note irait au suivant.
                          onNote: { if !isLoading { editsNote = true } },
                          onScale: { value in change { $0.scale = value } },
                          onBack: { dismiss() },
                          onTap: textTapped,
                          onChord: { chord in
                              // En plein défilement, toucher un accord arrête, comme partout dans le texte.
                              if isPlaying { textTapped() } else { tappedChord = TappedChord(name: chord) }
                          },
                          onUpNext: openSuggested)
                    .id(song.url)
                    .overlay {
                        if let message {
                            Text(message)
                                .multilineTextAlignment(.center)
                                .padding(16)
                                .background(.black.opacity(0.9), in: .rect(cornerRadius: 22))
                                .padding(.horizontal, 24)
                                // Le toucher passe au travers : il doit toujours pouvoir arrêter le défilement.
                                .allowsHitTesting(false)
                        }
                    }
                    .overlay(alignment: .bottom) {
                        if let asked {
                            LoadingCard(title: asked.title, status: loadStatus,
                                        onClose: cancelLoading,
                                        onRetry: { openSuggested(asked.url) },
                                        onOpenSite: { browsing = URL(string: asked.url).map { BrowserTarget(url: $0) } },
                                        onSearch: { onSearch(song, asked) })
                                // Commandes repliées : au-dessus du bouton rond qui les ramène.
                                .padding(.bottom, controlsHidden ? insets.bottom + 80 : isWide ? insets.bottom + 12 : 10)
                        }
                    }
              }
              .overlay {
                  if showsKeys {
                      // Six tons par rangée ; quatre quand ils passeraient sous 56 points de large.
                      keysCard(isWide: isWide, columns: (isWide ? width - sideWidth : width) < 432 ? 4 : 6,
                               bottom: isWide ? insets.bottom + 12 : 10)
                  }
              }
              // Les commandes se replient et le texte gagne leur hauteur.
              if !controlsHidden {
              if isWide { Divider() }
              Group {
                  if isWide {
                      // La bande de l'heure existe seulement si iOS la réserve à droite.
                      sideControls(width: sideWidth, top: isClosed ? 10 : insets.trailing > 40 ? 130 : 8, isClosed: isClosed)
                  } else { controls(isCompact: isCompact, isNarrow: isNarrow) }
              }
              // Blocs de taille fixe : au-delà, les valeurs seraient coupées.
              .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
              // Toute la zone de la barre d'accueil reste libre : un toucher là ouvre Siri ou quitte l'app.
              .padding(.bottom, insets.bottom + 12)
              .background(isWide ? Palette.background : Palette.panel,
                          in: .rect(topLeadingRadius: isWide ? 0 : 26, topTrailingRadius: isWide ? 0 : 26))
              .overlay { if showsKeys { keysBackdrop.accessibilityHidden(true) } }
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
        .sheet(item: $browsing) { BrowserView(start: $0.url).presentationSizing(.page) }
        // Lecteur refermé : la page est rendue tout de suite, rien n'arrive après coup.
        .onDisappear { loadTask?.cancel() }
        // Carte ouverte ou refermée : VoiceOver reprend au bon endroit, comme avec une feuille système.
        .onChange(of: showsKeys) { AccessibilityNotification.ScreenChanged().post() }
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
        // Un morceau affiché 10 secondes, y compris depuis « À jouer ensuite », entre dans l'historique ;
        // moins, c'est un toucher par erreur. Changer de morceau, en charger un autre ou fermer annule l'attente.
        .task(id: isLoading ? "" : song.url) {
            guard !isLoading, !isCounted else { return }
            try? await Task.sleep(for: .seconds(10))
            if !Task.isCancelled {
                isCounted = true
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

    /// Hauteur des blocs : assez grands pour viser sans regarder.
    private static let barHeight: CGFloat = 76
    /// Paysage : tuiles et affichage moins hauts, pour que la colonne tienne entière sous l'heure.
    private static let sideHeight: CGFloat = 56

    /// Duo ouvert : l'heure occupe le haut à droite, le titre se place dans la même bande, à sa gauche.
    private func header(topInset: CGFloat, isClosed: Bool, showsSearch: Bool, trailing: CGFloat) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                // Écran fermé : la caméra est en haut à gauche, le retour passe à droite, après les autres boutons.
                if !isClosed { backButton }
                titles.frame(minWidth: 96, idealWidth: 96, maxWidth: .infinity, alignment: .leading)
                headerButtons(isClosed: isClosed, showsSearch: showsSearch)
            }
            // Fenêtre d'iPad trop étroite : le titre passe sous les boutons plutôt que de disparaître.
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    if !isClosed { backButton }
                    Spacer(minLength: 0)
                    headerButtons(isClosed: isClosed, showsSearch: showsSearch)
                }
                titles.frame(maxWidth: .infinity, alignment: .leading).padding(.bottom, 8)
            }
        }
        .padding(.leading, 16)
        .padding(.trailing, isClosed ? trailing + 6 : topInset > 30 ? 180 : 16)
        .padding(.top, 6)
        .frame(minHeight: max(56, topInset))
        .clearOfWindowControls()
    }

    private var titles: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(song.title).font(.headline).lineLimit(2).minimumScaleFactor(0.8)
            Text(song.artist).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
        }
    }

    private var backButton: some View {
        iconButton("chevron.left", label: "Retour à la liste") { dismiss() }
    }

    /// Cibles de 44 points jointives : le titre garde presque toute sa largeur.
    private func headerButtons(isClosed: Bool, showsSearch: Bool) -> some View {
        HStack(spacing: 0) {
            noteButton(side: false)
            colorButton(side: false)
            if isClosed {
                // Écran fermé : la place d'un bouton de plus aurait été prise au titre.
                favoriteButton(side: false)
                moreMenu
            } else {
                markButtons(side: false)
                fileButton(side: false)
            }
            if showsSearch { iconButton("magnifyingglass", label: "Rechercher un morceau") { onSearch(song, nil) } }
            if isClosed { backButton }
        }
    }

    // Portrait : une rangée. Ni lecture (toucher le texte suffit) ni taille (pincer suffit) : la place va à la vitesse et au ton.
    // Compact, la recherche passe dans l'en-tête ; sur deux rangées, elle revient ici, où il y a la place.
    private func controls(isCompact: Bool, isNarrow: Bool) -> some View {
        let value: CGFloat = isCompact ? 58 : 76
        return VStack(spacing: 8) {
            if isNarrow {
                HStack(spacing: 8) {
                    speedStepper(valueWidth: value)
                    modeButton(height: Self.barHeight).frame(width: 78)
                }
                HStack(spacing: 8) {
                    keyStepper(valueWidth: value)
                    searchButton(height: Self.barHeight).frame(width: 78)
                }
            } else {
                HStack(spacing: isCompact ? 8 : 10) {
                    speedStepper(valueWidth: value)
                    keyStepper(valueWidth: value)
                    modeButton(height: Self.barHeight).frame(width: isCompact ? 78 : 84)
                    if !isCompact { searchButton(height: Self.barHeight).frame(width: 62) }
                }
            }
        }
        .padding(.horizontal, isCompact ? 14 : 16).padding(.top, 12)
        // Grand iPad : centrées plutôt qu'étirées ; le Duo ouvert (626 points) reste sous la limite.
        .frame(maxWidth: 660)
        .frame(maxWidth: .infinity)
    }

    // Paysage : tout tient dans la bande de droite, sous l'heure ; le texte garde le reste de l'écran.
    private func sideControls(width: CGFloat, top: CGFloat, isClosed: Bool) -> some View {
        ViewThatFits(in: .vertical) {
            sideColumn(isClosed: isClosed)
            ScrollView(showsIndicators: false) { sideColumn(isClosed: isClosed) }
        }
        .padding(.leading, 4).padding(.trailing, 16).padding(.top, top)
        .frame(width: width)
        .frame(maxHeight: .infinity)
    }

    /// Ouvert, calée en bas : le vide reste sous l'heure, où iOS peut afficher ses propres éléments.
    /// Fermé, calée en haut : selon le sens du paysage, la caméra arrive en bas à droite.
    /// Retour en haut, étoile et drapeau en bas sur les deux écrans ; trois boutons par rangée au plus pour garder 56 points de large.
    private func sideColumn(isClosed: Bool) -> some View {
        VStack(spacing: 10) {
            if !isClosed { Spacer(minLength: 0) }
            HStack(spacing: 10) {
                tile("chevron.left", label: "Retour à la liste", height: Self.sideHeight) { dismiss() }
                searchButton(height: Self.sideHeight)
                noteButton(side: true)
            }
            speedStepper(valueWidth: 76)
            keyStepper(valueWidth: 76)
            HStack(spacing: 10) {
                modeButton(height: Self.sideHeight)
                colorButton(side: true).frame(width: 56)
            }
            HStack(spacing: 10) {
                markButtons(side: true)
                fileButton(side: true)
            }
            if isClosed { Spacer(minLength: 0) }
        }
    }

    private func speedStepper(valueWidth: CGFloat) -> some View {
        stepper(label: "Vitesse", minus: { changeSpeed(by: -5) }, plus: { changeSpeed(by: 5) }) {
            valueLabel("\(Int(shownSpeed))", caption: "Vitesse", width: valueWidth)
        }
    }

    private func keyStepper(valueWidth: CGFloat) -> some View {
        stepper(label: "Ton",
                // Ramené dans −6…+5 comme dans la carte Tonalité : +7 et −5, c'est la même tonalité.
                minus: { change { $0.transpose = KeyFinder.Analysis.normalized($0.transpose - 1) } },
                plus: { change { $0.transpose = KeyFinder.Analysis.normalized($0.transpose + 1) } }) {
            keyValue(width: valueWidth)
        }
    }

    /// Un seul bloc plein, moins et plus séparés par la valeur : jamais l'un pour l'autre.
    private func stepper<Center: View>(label: String, minus: @escaping () -> Void, plus: @escaping () -> Void,
                                       @ViewBuilder center: () -> Center) -> some View {
        HStack(spacing: 0) {
            tile("minus", label: "\(label) moins", height: Self.barHeight, fill: .clear, action: minus)
            center()
            tile("plus", label: "\(label) plus", height: Self.barHeight, fill: .clear, action: plus)
        }
        .background(Palette.block, in: .rect(cornerRadius: 24))
    }

    private func valueLabel(_ value: String, caption: String, tint: Color = .primary, width: CGFloat) -> some View {
        VStack(spacing: 0) {
            Text(value).font(.title.bold()).foregroundStyle(tint)
            Text(caption).font(.footnote).foregroundStyle(Color.secondary)
        }
        .monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)
        .frame(width: width).frame(minHeight: Self.barHeight)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }

    /// La tonalité jouée, d'après les accords du morceau, toujours avec son décalage ; la toucher ouvre le choix.
    /// Sans accords, le décalage seul.
    @ViewBuilder
    private func keyValue(width: CGFloat) -> some View {
        let offset = KeyFinder.signed(song.transpose)
        if let key = keys.origin?.transposed(by: song.transpose) {
            Button(action: openKeys) {
                valueLabel(key.shortName, caption: "Ton \(offset)", tint: Palette.chord, width: width)
            }
            .accessibilityLabel("Tonalité : \(key.name), \(offset == "0" ? "d'origine" : offset). Toucher pour choisir")
        } else {
            valueLabel(offset, caption: "Ton", width: width)
        }
    }

    /// Le défilement s'arrête : le texte ne doit pas filer pendant qu'on choisit.
    private func openKeys() {
        isPlaying = false
        withAnimation(.easeOut(duration: 0.2)) { showsKeys = true }
    }

    private func closeKeys() {
        withAnimation(.easeOut(duration: 0.2)) { showsKeys = false }
    }

    /// Toucher à côté de la carte la ferme sans rien faire d'autre : ni défilement, ni commande.
    private var keysBackdrop: some View {
        Color.clear.contentShape(.rect).onTapGesture(perform: closeKeys)
    }

    /// Au-dessus de la barre en portrait, contre la colonne en paysage.
    private func keysCard(isWide: Bool, columns: Int, bottom: CGFloat) -> some View {
        ZStack(alignment: isWide ? .bottomTrailing : .bottom) {
            keysBackdrop
                .accessibilityLabel("Fermer")
                .accessibilityAddTraits(.isButton)
            KeyChooserView(song: song, analysis: keys, columns: columns, onChange: change, onClose: closeKeys)
                .frame(maxWidth: isPad || isWide ? 560 : .infinity)
                .padding(.horizontal, 12).padding(.bottom, bottom)
                // Lue avant « Fermer ».
                .accessibilitySortPriority(1)
        }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape, closeKeys)
        .transition(.opacity)
    }

    /// Bloc plein, sur la barre comme dans la colonne de paysage : on voit où toucher sans regarder longtemps.
    private func tile(_ icon: String, label: String, height: CGFloat, tint: Color = .primary, fill: Color = Palette.block,
                      action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.title2.bold())
                .frame(maxWidth: .infinity, minHeight: height)
                .background(fill, in: .rect(cornerRadius: 22))
                .contentShape(.rect)
        }
        .accessibilityLabel(label)
        .foregroundStyle(tint)
    }

    private func searchButton(height: CGFloat) -> some View {
        tile("magnifyingglass", label: "Rechercher un morceau", height: height) { onSearch(song, nil) }
    }

    /// Étoile « Mes favoris » puis drapeau « À travailler », toujours côte à côte, remplis et jaunes quand le morceau y est.
    @ViewBuilder
    private func markButtons(side: Bool) -> some View {
        favoriteButton(side: side)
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

    private func favoriteButton(side: Bool) -> some View {
        let isFavorite = favorites.contains(song.url)
        return markButton(isFavorite ? "star.fill" : Favorites.icon, isOn: isFavorite,
                          label: isFavorite ? "Retirer de Mes favoris" : "Ajouter à Mes favoris", side: side, action: toggleFavorite)
    }

    /// Une couleur pour retrouver le morceau d'un coup d'œil dans les listes ; le bouton prend la couleur choisie.
    private func colorButton(side: Bool) -> some View {
        markButton(song.tint == nil ? "paintpalette" : "circle.fill", isOn: false, tint: song.tint?.color,
                   label: song.tint.map { "Couleur \($0.rawValue), changer" } ?? "Donner une couleur", side: side) {
            controlsActivity += 1
            showsColors = true
        }
        .popover(isPresented: $showsColors) {
            SongColorPicker(selected: song.tint) { picked in
                change { $0.color = picked?.rawValue ?? "" }
                showsColors = false
            }
        }
        // Comme la note : la couleur irait au morceau chargé entre-temps.
        .disabled(isLoading)
    }

    private var moreMenu: some View {
        Menu {
            Button(workList.contains(song.url) ? "Retirer de À travailler" : "Ajouter à À travailler",
                   systemImage: workList.contains(song.url) ? "flag.fill" : WorkList.icon, action: toggleWork)
            Button("Ranger dans une playlist", systemImage: "text.badge.plus") {
                controlsActivity += 1
                showsFiling = true
            }
            .disabled(isLoading)
        } label: {
            Image(systemName: "ellipsis").frame(width: 44, height: 56).contentShape(.rect)
        }
        .foregroundStyle(workList.contains(song.url) ? Palette.chord : Color.primary)
        .accessibilityLabel("À travailler et playlists")
    }

    private func noteButton(side: Bool) -> some View {
        let hasNote = !(song.note ?? "").isEmpty
        return markButton("square.and.pencil", isOn: hasNote, label: hasNote ? "Modifier la note" : "Ajouter une note", side: side) {
            controlsActivity += 1
            editsNote = true
        }
        // La feuille suivrait le morceau chargé entre-temps et y écrirait la note tapée pour celui-ci.
        .disabled(isLoading)
    }

    @ViewBuilder
    private func markButton(_ icon: String, isOn: Bool, tint: Color? = nil, label: String, side: Bool,
                            action: @escaping () -> Void) -> some View {
        let tint = tint ?? (isOn ? Palette.chord : Color.primary)
        if side {
            tile(icon, label: label, height: Self.sideHeight, tint: tint, action: action)
        } else {
            iconButton(icon, label: label, tint: tint, action: action)
        }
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
                .minimumScaleFactor(0.7)
                .padding(.horizontal, 6)
                .frame(maxWidth: .infinity, minHeight: height)
                .background(Palette.block, in: .rect(cornerRadius: 22))
                .foregroundStyle(Palette.section)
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

    /// Seul moyen de lancer et d'arrêter : un toucher arrête toujours, et ramène du même coup les commandes masquées.
    private func textTapped() {
        isPlaying.toggle()
        showControls()
    }

    private func change(_ edit: (inout Song) -> Void) {
        edit(&song)
        controlsActivity += 1
        library.update(song)
    }

    /// La suite du concert, dans l'ordre du programme ; vide hors d'un concert et après son dernier morceau.
    private var concertRest: ArraySlice<Song> {
        guard let playlist, concerts.concert(forPlaylistName: playlist.name) != nil else { return [] }
        let list = library.songs(in: playlist)
        guard let index = list.firstIndex(where: { $0.url == song.url }) ?? list.firstIndex(where: { $0.url == Self.lastInProgram[playlist.name] }) else { return [] }
        return list[(index + 1)...]
    }

    /// Ouvre une ligne de « À jouer ensuite » ; la playlist ne change pas. Le morceau en cours n'est quitté qu'une fois le suivant chargé.
    private func openSuggested(_ url: String) {
        // Retoucher la même ligne pendant l'attente ne recommence pas tout ; une autre ligne la remplace.
        guard !(isLoading && asked?.url == url), let chosen = library.song(matching: url) else { return }
        // Suite du concert : sans paroles en texte ou sans réseau (su aussitôt), un morceau est sauté pour ne jamais rester bloqué ;
        // trop long ou refusé, la carte le dit.
        let candidates = concertRest.first?.url == url ? Array(concertRest.prefix(4)) : [chosen]
        loadTask?.cancel()
        loadTask = Task {
            for next in candidates {
                do {
                    let ready = try await loaded(next)
                    leaveSong()
                    song = ready
                    if next.url != url { flash("« \(chosen.title) » indisponible, sauté", seconds: 2.5) }
                    return
                } catch {
                    guard !Task.isCancelled else { return }
                    loadStatus = .init(error)
                    guard loadStatus == .noText || loadStatus == .offline else { return }
                }
            }
            asked = TabInfo(chosen)
        }
    }

    private func cancelLoading() {
        loadTask?.cancel()
        asked = nil
    }

    /// Changer de morceau repart du début, en affichage complet.
    private func leaveSong() {
        isPlaying = false
        showsKeys = false
        mode = .full
        resume = false
        isCounted = false
    }

    /// Le morceau avec ses paroles, demandées à UG seulement s'il ne les a pas encore ; la carte le montre pendant ce temps.
    private func loaded(_ next: Song) async throws -> Song {
        try Task.checkCancellation()
        if !next.isReady {
            asked = TabInfo(next)
            loadStatus = .loading
            let page = try await loader.song(at: next.url)
            // Annulé pendant l'arrivée : il ne remplace pas le morceau affiché.
            try Task.checkCancellation()
            library.store(url: next.url, title: next.title, artist: next.artist, text: page.text)
        }
        guard let ready = library.song(matching: next.url), ready.isReady else { throw LoadError.failed }
        asked = nil
        return ready
    }

    /// D'abord avec les ambiances connues ; puis, si Apple Intelligence est là, dès que ce morceau a la sienne.
    /// Les plus proches sans ambiance sont notés ensuite pour les morceaux suivants, sans refaire la liste affichée.
    private func suggestNext() async {
        let current = song
        if let playlist, library.songs(in: playlist).contains(where: { $0.url == current.url }) { Self.lastInProgram[playlist.name] = current.url }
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
            // En concert, le morceau suivant du programme d'abord ; il ne revient pas parmi les suggestions.
            let next = concertRest.prefix(1).map { Suggestion(url: $0.url, reason: "Suite du concert") }
            upNext = (current.url, (next + found.filter { $0.url != next.first?.url }).compactMap { suggestion in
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

extension Palette {
    /// Blocs de la barre du lecteur et tuiles de la carte Tonalité, un ton au-dessus du panneau : pas besoin de contour.
    static let block = Color(red: 0.165, green: 0.173, blue: 0.192)
}

private extension View {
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
            // En plein défilement, toucher le bas de l'écran arrête, jamais n'ouvre une suggestion.
            footer.view.isUserInteractionEnabled = !playing
            noteHost.view.isUserInteractionEnabled = !playing
            // VoiceOver : le toucher vise le centre du texte et peut tomber sur un accord ; cette action lance ou arrête toujours.
            label.accessibilityCustomActions = [UIAccessibilityCustomAction(name: playing ? "Arrêter" : "Faire défiler") { [weak self] _ in
                self?.onTap()
                return true
            }]
            if playing, link == nil {
                accumulated = 0
                // En fin de morceau, relancer repart du début.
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
