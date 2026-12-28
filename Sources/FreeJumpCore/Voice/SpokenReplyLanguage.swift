import NaturalLanguage

public enum SpokenReplyLanguage {
    /// Reuse the preferred accent when it matches. Bounded language detection lets
    /// bilingual replies select the other installed system voice automatically.
    public static func preferredTags(for reply: String, fallback: String) -> [String] {
        let defaultLanguage = speechLanguageCode(fallback)
        let preferred = [fallback, defaultLanguage].filter { !$0.isEmpty }
        let excerpt = String(reply.prefix(320))
        guard excerpt.split(whereSeparator: \.isWhitespace).count >= 3 else { return preferred }
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(excerpt)
        let hypotheses = recognizer.languageHypotheses(withMaximum: 1)
        if let (language, confidence) = hypotheses.first, confidence >= 0.65,
           language == .english || language == .vietnamese, language.rawValue != defaultLanguage {
            let tag = language == .vietnamese ? "vi-VN" : "en-US"
            return [tag, language.rawValue, fallback, defaultLanguage]
        }
        return preferred
    }
}
