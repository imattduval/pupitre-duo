import Foundation

/// Tonalité d'un morceau devinée d'après ses accords, et tonalités faciles au piano pour une voix d'homme ou de femme.
enum KeyFinder {
    /// Gardée telle quelle dans Song.originalVoice.
    enum Voice: String, CaseIterable {
        case femme, homme
    }

    enum Quality { case major, minor, diminished }

    struct Chord: Equatable {
        let root: Int
        let quality: Quality
    }

    struct Key: Equatable {
        let tonic: Int
        let isMinor: Bool

        func transposed(by steps: Int) -> Key { Key(tonic: ((tonic + steps) % 12 + 12) % 12, isMinor: isMinor) }

        /// La gamme majeure qui a la même armure : la mineure se lit sur sa relative.
        private var relativeMajor: Int { isMinor ? (tonic + 3) % 12 : tonic }

        /// Facilité au piano : nombre de dièses ou de bémols à l'armure.
        var accidentals: Int { [0, 5, 2, 3, 4, 1, 6, 1, 4, 3, 2, 5][relativeMajor] }

        /// Armure en bémols ; sans altération, les accords empruntés (Si♭, Mi♭) s'écrivent plus souvent en bémols.
        /// Six altérations des deux côtés : F# en majeur mais Ebm en mineur, comme on les écrit d'habitude.
        var usesFlats: Bool { [0, 1, 3, 5, 8, 10].contains(relativeMajor) || (isMinor && tonic == 3) }

        /// À l'écran, « Bb », « F#m » : la fonction qui transpose les accords du morceau, pour que les deux s'écrivent pareil.
        var shortName: String { Chords.transpose(isMinor ? "Cm" : "C", by: tonic, flats: usesFlats) }
        /// Pour VoiceOver, « Si♭ majeur », « Fa♯ mineur ».
        var name: String { note + (isMinor ? " mineur" : " majeur") }

        private var note: String {
            (usesFlats
                ? ["Do", "Ré♭", "Ré", "Mi♭", "Mi", "Fa", "Sol♭", "Sol", "La♭", "La", "Si♭", "Si"]
                : ["Do", "Do♯", "Ré", "Ré♯", "Mi", "Fa", "Fa♯", "Sol", "Sol♯", "La", "La♯", "Si"])[tonic]
        }
    }

    /// Décalage par rapport à l'original, ramené dans -6…+5 : « 0 », « +2 », « −3 ».
    static func signed(_ steps: Int) -> String {
        let steps = Analysis.normalized(steps)
        return steps > 0 ? "+\(steps)" : steps < 0 ? "−\(-steps)" : "0"
    }

    /// Une tonalité atteinte par un décalage de -6 à +5.
    struct Option: Equatable {
        let transpose: Int
        let key: Key
        /// Accords du morceau transposé dont la fondamentale tombe sur une touche noire.
        let blackRoots: Int
    }

    /// Les accords du texte, dans l'ordre, et la tonalité qu'ils dessinent ; nil sans accords.
    struct Analysis {
        let chords: [Chord]
        let origin: Key?

        init(text: String) {
            let lines = text.components(separatedBy: "\n").filter(Chords.isChordLine).map { line in
                line.split(whereSeparator: \.isWhitespace).map(String.init)
                    .filter(Chords.isChordLine).compactMap(KeyFinder.chord)
            }
            chords = lines.flatMap { $0 }
            origin = KeyFinder.estimate(lines)
        }

        /// Ramène n'importe quel décalage dans -6…+5 : c'est la même tonalité.
        static func normalized(_ steps: Int) -> Int { ((steps + 6) % 12 + 12) % 12 - 6 }

        func option(_ steps: Int) -> Option? {
            guard let origin else { return nil }
            let transpose = Self.normalized(steps)
            let black = chords.filter { [1, 3, 6, 8, 10].contains(((($0.root + transpose) % 12) + 12) % 12) }.count
            return Option(transpose: transpose, key: origin.transposed(by: transpose), blackRoots: black)
        }

        /// Les douze tonalités, de -6 à +5.
        var options: [Option] { (-6...5).compactMap(option) }

        /// La plus facile à `reach` demi-tons de `center` ; à égalité, la plus proche.
        func easiest(around center: Int, within reach: Int) -> Option? {
            (center - reach...center + reach)
                .compactMap { steps in option(steps).map { (distance: abs(steps - center), option: $0) } }
                .min { ($0.option.key.accidentals, $0.option.blackRoots, $0.distance, $0.option.transpose)
                    < ($1.option.key.accidentals, $1.option.blackRoots, $1.distance, $1.option.transpose) }?
                .option
        }

        /// Facile au piano à ±3 de l'original, puis la plus facile autour de chaque voix à ±2.
        func suggestions(originalVoice: Voice?) -> (easy: Option, male: Option, female: Option)? {
            guard let easy = easiest(around: 0, within: 3),
                  let male = easiest(around: KeyFinder.target(for: .homme, original: originalVoice), within: 2),
                  let female = easiest(around: KeyFinder.target(for: .femme, original: originalVoice), within: 2)
            else { return nil }
            return (easy, male, female)
        }
    }

    /// Décalage visé pour une voix : la même voix garde l'original, l'autre change d'une quarte ; inconnue, on part de l'original.
    static func target(for singer: Voice, original: Voice?) -> Int {
        guard let original, original != singer else { return 0 }
        return singer == .femme ? 5 : -5
    }

    /// Fondamentale et couleur d'un accord déjà reconnu par Chords ; la basse après « / » ne compte pas.
    static func chord(_ word: String) -> Chord? {
        var rest = Substring(word.trimmingCharacters(in: CharacterSet(charactersIn: "()")))
        guard let letter = rest.first, var root = ["C": 0, "D": 2, "E": 4, "F": 5, "G": 7, "A": 9, "B": 11][letter] else { return nil }
        rest = rest.dropFirst()
        if rest.first == "#" { root += 1; rest = rest.dropFirst() } else if rest.first == "b" { root += 11; rest = rest.dropFirst() }
        let color = rest.prefix { $0 != "/" }
        let diminished = color.contains("dim") || color.contains("°") || color.contains("ø") || color.hasPrefix("m7b5")
        let minor = color.hasPrefix("m") && !color.hasPrefix("maj")
        return Chord(root: root % 12, quality: diminished ? .diminished : minor ? .minor : .major)
    }

    /// Accords propres à chaque mode, en demi-tons depuis la tonique ; le mineur garde aussi le V majeur (mineur harmonique).
    private static let majorChords: [(Int, Quality)] = [(0, .major), (2, .minor), (4, .minor), (5, .major), (7, .major), (9, .minor), (11, .diminished)]
    private static let minorChords: [(Int, Quality)] = [(0, .minor), (2, .diminished), (3, .major), (5, .minor), (7, .minor), (7, .major), (8, .major), (10, .major)]

    /// Score de chaque tonalité : un point par accord qui lui appartient, deux de plus par ligne qui commence ou finit sur sa tonique.
    /// Par ligne : un bonus unique pour tout le morceau ne pèse plus rien sur 16 lignes face à un accord emprunté par mesure.
    /// Relative majeure et mineure partagent leurs accords : à égalité, la tonique la plus jouée gagne, puis le majeur.
    static func estimate(_ lines: [[Chord]]) -> Key? {
        let chords = lines.flatMap { $0 }
        guard !chords.isEmpty else { return nil }
        let keys = (0..<12).map { Key(tonic: $0, isMinor: false) } + (0..<12).map { Key(tonic: $0, isMinor: true) }
        func score(_ key: Key) -> (Int, Int) {
            let scale = key.isMinor ? minorChords : majorChords
            let tonic = Chord(root: key.tonic, quality: key.isMinor ? .minor : .major)
            let fits = chords.filter { chord in scale.contains { (key.tonic + $0.0) % 12 == chord.root && $0.1 == chord.quality } }.count
            let ends = lines.filter { $0.first == tonic }.count + lines.filter { $0.last == tonic }.count
            return (fits + 2 * ends, chords.filter { $0 == tonic }.count)
        }
        return keys.max { score($0) < score($1) }
    }
}
