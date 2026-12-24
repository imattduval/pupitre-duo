// Test autonome de KeyFinder : xcrun swiftc -enable-bare-slash-regex Pupitre/Chords.swift Pupitre/KeyFinder.swift tools/test-tonalite.swift -o test-tonalite && ./test-tonalite

func key(_ text: String, line: UInt = #line) -> KeyFinder.Key {
    guard let key = KeyFinder.Analysis(text: text).origin else { preconditionFailure("pas de tonalité pour \(text)", line: line) }
    return key
}

@main enum TestTonalite {
    static func main() {
        // Estimation d'après les accords.
        precondition(key("C G Am F\nLes paroles ici\nC G Am F\nencore des paroles").name == "Do majeur")
        precondition(key("Am Dm E Am\nparoles\nAm Dm E7 Am").name == "La mineur")
        precondition(key("Intro: Bb Eb F\nparoles\nBb Eb F Gm\nparoles\nEb F Bb").name == "Si♭ majeur")
        precondition(key("Em C G D\nparoles\nEm C G D").name == "Mi mineur")
        precondition(key("[Couplet]\nF#m D A E\nparoles\nF#m D A E\nF#m").name == "Fa♯ mineur")
        precondition(key("(G) G/B C D7\nparoles").name == "Sol majeur")
        // Morceaux de 16 lignes : un accord emprunté par ligne ne doit pas l'emporter sur la tonique qui ouvre chaque ligne.
        for (line, name) in [("G B C Cm", "Sol majeur"), ("C E7 Am F", "Do majeur"), ("D C G D", "Ré majeur"),
                             ("E D A E", "Mi majeur"), ("C Bb F C", "Do majeur"), ("Em7 G Dsus4 A7sus4", "Mi mineur")] {
            let text = Array(repeating: line + "\nparoles", count: 16).joined(separator: "\n")
            precondition(key(text).name == name, "\(line) ×16 : \(key(text).name)")
        }
        precondition(KeyFinder.Analysis(text: "Que des paroles\nsans accords").origin == nil)
        precondition(KeyFinder.Analysis(text: "").origin == nil)

        // Lecture d'un accord.
        precondition(KeyFinder.chord("F#m7") == KeyFinder.Chord(root: 6, quality: .minor))
        precondition(KeyFinder.chord("Cmaj7") == KeyFinder.Chord(root: 0, quality: .major))
        precondition(KeyFinder.chord("Bbm/F") == KeyFinder.Chord(root: 10, quality: .minor))
        precondition(KeyFinder.chord("Bm7b5") == KeyFinder.Chord(root: 11, quality: .diminished))

        // Facilité : altérations de l'armure.
        precondition(KeyFinder.Key(tonic: 0, isMinor: false).accidentals == 0)
        precondition(KeyFinder.Key(tonic: 9, isMinor: true).accidentals == 0)
        precondition(KeyFinder.Key(tonic: 7, isMinor: false).accidentals == 1)
        precondition(KeyFinder.Key(tonic: 4, isMinor: true).accidentals == 1)
        precondition(KeyFinder.Key(tonic: 2, isMinor: true).accidentals == 1)
        precondition(KeyFinder.Key(tonic: 10, isMinor: false).accidentals == 2)
        precondition(KeyFinder.Key(tonic: 6, isMinor: false).accidentals == 6)

        // À l'écran : notation américaine, écrite comme les accords du morceau ; VoiceOver garde le nom français.
        precondition((0..<12).map { KeyFinder.Key(tonic: $0, isMinor: false).shortName }
            == ["C", "Db", "D", "Eb", "E", "F", "F#", "G", "Ab", "A", "Bb", "B"])
        precondition((0..<12).map { KeyFinder.Key(tonic: $0, isMinor: true).shortName }
            == ["Cm", "C#m", "Dm", "Ebm", "Em", "Fm", "F#m", "Gm", "G#m", "Am", "Bbm", "Bm"])
        precondition(KeyFinder.Key(tonic: 3, isMinor: true).name == "Mi♭ mineur")
        precondition([0, 2, -3, 7, -12, 6].map(KeyFinder.signed) == ["0", "+2", "−3", "−5", "0", "−6"])

        // Morceau d'homme en sol.
        let song = KeyFinder.Analysis(text: "G C D Em\nparoles\nG C D G")
        precondition(song.origin?.name == "Sol majeur")
        guard let forMan = song.suggestions(originalVoice: .homme) else { preconditionFailure("pas de propositions") }
        precondition(forMan.easy.transpose == 0, "facile : \(forMan.easy)")
        precondition(forMan.male.transpose == 0, "homme : \(forMan.male)")
        precondition((3...5).contains(forMan.female.transpose), "femme : \(forMan.female)")
        precondition(forMan.female.key.accidentals <= 1, "femme : \(forMan.female)")
        precondition(forMan.female.key.name == "Do majeur", "femme : \(forMan.female)")
        // Chantée à l'origine par une femme : la voix d'homme descend d'environ une quarte.
        guard let forWoman = song.suggestions(originalVoice: .femme) else { preconditionFailure("pas de propositions") }
        precondition(forWoman.female.transpose == 0)
        precondition((-7 ... -3).contains(forWoman.male.transpose) || forWoman.male.transpose == 5, "homme : \(forWoman.male)")
        precondition(forWoman.male.key.accidentals <= 1, "homme : \(forWoman.male)")

        // Tout reste dans -6…+5, quel que soit le décalage demandé.
        for text in ["F#m D A E", "Db Gb Ab", "C G Am F", "B E F#"] {
            let analysis = KeyFinder.Analysis(text: text)
            precondition(analysis.options.map(\.transpose) == Array(-6...5))
            for voice in [nil, KeyFinder.Voice.homme, .femme] {
                guard let found = analysis.suggestions(originalVoice: voice) else { preconditionFailure(text) }
                for option in [found.easy, found.male, found.female] {
                    precondition((-6...5).contains(option.transpose), "\(text) : \(option)")
                }
            }
        }
        precondition(KeyFinder.Analysis.normalized(7) == -5 && KeyFinder.Analysis.normalized(-7) == 5 && KeyFinder.Analysis.normalized(6) == -6)
        // Facile au piano : fa♯ mineur (3 dièses) a mi mineur ou la mineur à portée.
        let sharp = KeyFinder.Analysis(text: "F#m D A E\nF#m")
        precondition(sharp.suggestions(originalVoice: nil)!.easy.key.accidentals <= 1)

        print("ok")
    }
}
