import SwiftUI

/// Note perso d'un morceau (intro, capo, à qui le jouer…), affichée en tête du texte dans le lecteur.
struct NoteEditorView: View {
    let title: String
    /// Passe par le lecteur, qui l'enregistre dans le morceau ; nil efface la note.
    let onSave: (String?) -> Void
    private let original: String
    @State private var text: String
    @FocusState private var isFocused: Bool
    @Environment(\.dismiss) private var dismiss

    init(title: String, note: String?, onSave: @escaping (String?) -> Void) {
        self.title = title
        self.onSave = onSave
        original = note ?? ""
        _text = State(initialValue: note ?? "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Text("Note · « \(title) »")
                    .font(.title3.weight(.heavy))
                    .lineLimit(2)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                Button(action: save) {
                    Text("Enregistrer")
                        .font(.headline)
                        .padding(.horizontal, 20)
                        .frame(minHeight: 44)
                        .background(Palette.button, in: .capsule)
                        .foregroundStyle(.black)
                        .contentShape(.capsule)
                }
                .buttonStyle(.plain)
            }
            TextEditor(text: $text)
                .font(.system(size: 18))
                .scrollContentBackground(.hidden)
                .padding(10)
                .frame(minHeight: 80, maxHeight: .infinity)
                .background(Palette.background, in: .rect(cornerRadius: 14))
                .overlay(RoundedRectangle(cornerRadius: 14).stroke(.white.opacity(0.35), lineWidth: 1))
                .focused($isFocused)
                .accessibilityLabel("Note")
            HStack(spacing: 12) {
                // Cadre et forme dans le label : avec le style .plain, seul le label reçoit le toucher.
                Button { dismiss() } label: {
                    Text("Annuler").frame(minWidth: 44, minHeight: 44).contentShape(.rect)
                }
                Spacer(minLength: 0)
                // Vide le champ seulement : rien n'est perdu avant « Enregistrer ».
                Button(role: .destructive) { text = "" } label: {
                    Label("Effacer", systemImage: "trash").frame(minHeight: 44).contentShape(.rect)
                }
                .foregroundStyle(Palette.chord)
                .disabled(text.isEmpty)
            }
            .font(.headline)
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 20).padding(.top, 24).padding(.bottom, 12)
        // Le clavier prend le bas de l'écran : en hauteur moyenne, il ne resterait presque rien du champ.
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .presentationBackground(Palette.panel)
        // Un glissement vers le bas ne jette pas une note en cours : il faut Enregistrer ou Annuler.
        .interactiveDismissDisabled(text != original)
        .onAppear { isFocused = true }
    }

    private func save() {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        onSave(trimmed.isEmpty ? nil : trimmed)
        dismiss()
    }
}
