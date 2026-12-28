import Foundation

/// The tables made by tools/predict/build_predict.py. They live in the keyboard extension, which
/// reads its own bundle; the app looks into its PlugIns folder, as with the fonts.
enum Prediction {
    static let words: NextWords? = find("next_words.tsv").flatMap { NextWords(url: $0) }
    static let letters: LetterModel? = find("letters.bin").flatMap { try? Data(contentsOf: $0) }.flatMap { LetterModel(data: $0) }
    static let spanish: LatinWords? = {
        guard let words = find("es_words.tsv"), let next = find("es_next.tsv") else { return nil }
        return LatinWords(words: words, next: next)
    }()
    static let spanishLetters: LetterModel? = find("es_letters.bin").flatMap { try? Data(contentsOf: $0) }.flatMap { LetterModel(data: $0) }

    static let faces: Faces? = find("ay_faces.txt").flatMap { try? String(contentsOf: $0, encoding: .utf8) }.map { Faces(text: $0) }

    private static func find(_ file: String) -> URL? {
        let own = Bundle.main.bundleURL
        return [own.appendingPathComponent("Predict/\(file)"),
                own.appendingPathComponent("PlugIns/AYIMEKeyboard.appex/Predict/\(file)")]
            .first { FileManager.default.fileExists(atPath: $0.path) }
    }
}

extension WordHistory {
    static func load(_ url: URL) -> WordHistory {
        (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(WordHistory.self, from: $0) } ?? WordHistory()
    }

    func save(_ url: URL) {
        guard let data = try? JSONEncoder().encode(self) else { return }
        #if os(iOS)
        try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try? data.write(to: url, options: .atomic)
        #endif
    }
}
