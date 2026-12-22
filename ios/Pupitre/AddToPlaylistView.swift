import SwiftUI

/// « Ranger » depuis le lecteur : on coche le morceau dans « À travailler », mes playlists et les concerts sans le quitter.
struct AddToPlaylistView: View {
    let song: Song
    @Environment(MyPlaylists.self) private var myPlaylists
    @Environment(WorkList.self) private var workList
    @Environment(Concerts.self) private var concerts
    @Environment(\.dismiss) private var dismiss
    @State private var isNaming = false
    @State private var newName = ""

    var body: some View {
        // Même ordre que l'onglet Playlists, « À travailler » toujours en tête.
        let keys = [MyPlaylists.workKey] + myPlaylists.orderedKeys(concerts: concerts.all).filter { $0 != MyPlaylists.workKey }
        let lists = Dictionary(myPlaylists.lists.map { (MyPlaylists.listKey($0.id), $0) }, uniquingKeysWith: { first, _ in first })
        let shows = Dictionary(concerts.all.map { (MyPlaylists.concertKey($0.id), $0) }, uniquingKeysWith: { first, _ in first })
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Text("Ranger « \(song.title) »")
                    .font(.title3.weight(.heavy))
                    .lineLimit(2)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                Button { dismiss() } label: {
                    Text("OK")
                        .font(.headline)
                        .padding(.horizontal, 20)
                        .frame(minWidth: 64, minHeight: 44)
                        .background(Palette.button, in: .capsule)
                        .foregroundStyle(.black)
                        .contentShape(.capsule)
                }
                .buttonStyle(.plain)
            }
            Text("Coche une ou plusieurs playlists.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .padding(.top, 4).padding(.bottom, 8)
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(keys, id: \.self) { key in
                        if key == MyPlaylists.workKey {
                            row(WorkList.name, count: workList.urls.count, isOn: workList.contains(song.url)) {
                                workList.toggle(song.url)
                            }
                        } else if let list = lists[key] {
                            row(list.name, count: list.urls.count, isOn: myPlaylists.contains(song.url, in: list.id)) {
                                myPlaylists.toggle(song.url, in: list.id)
                            }
                        } else if let concert = shows[key] {
                            let positions = concert.positions(of: song.url)
                            row("Concert · \(concert.name)", count: concert.urls.count, isOn: !positions.isEmpty) {
                                if positions.isEmpty {
                                    concerts.add(song.url, to: concert.id)
                                } else {
                                    concerts.remove(at: positions, from: concert.id)
                                }
                            }
                        }
                    }
                    Button {
                        newName = ""
                        isNaming = true
                    } label: {
                        Text("+ Nouvelle playlist avec ce morceau")
                            .font(.headline)
                            .foregroundStyle(Palette.chord)
                            .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .padding(.horizontal, 20).padding(.top, 24)
        // Comme la maquette : le haut du morceau reste visible au-dessus ; .large pour une longue liste de playlists.
        .presentationDetents([.fraction(0.72), .large])
        .presentationDragIndicator(.visible)
        .presentationBackground(Palette.panel)
        .alert("Nouvelle playlist", isPresented: $isNaming) {
            TextField("Nom de la playlist", text: $newName)
            Button("Créer") {
                let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
                myPlaylists.create(name: name.isEmpty ? "Nouvelle playlist" : name, with: song.url)
            }
            Button("Annuler", role: .cancel) {}
        } message: {
            Text("« \(song.title) » y sera rangé.")
        }
    }

    /// Toute la ligne se touche ; la coche jaune dit où le morceau est déjà.
    private func row(_ name: String, count: Int, isOn: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Text(name)
                    .font(.headline)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text("\(count)")
                    .font(.subheadline)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                Image(systemName: "checkmark")
                    .font(.title3.bold())
                    .foregroundStyle(Palette.chord)
                    .frame(width: 28)
                    .opacity(isOn ? 1 : 0)
            }
            .frame(minHeight: 58)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .overlay(alignment: .bottom) { Divider() }
        .accessibilityLabel("\(name), \(count) morceau\(count > 1 ? "x" : "")")
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

extension Concert {
    /// Places du morceau dans le programme ; son lien peut avoir une autre forme, on compare aussi le numéro UG.
    func positions(of url: String) -> IndexSet {
        let id = Song(url: url, title: "", artist: "").tabID
        return IndexSet(urls.indices.filter { urls[$0] == url || (id != nil && Song(url: urls[$0], title: "", artist: "").tabID == id) })
    }
}
