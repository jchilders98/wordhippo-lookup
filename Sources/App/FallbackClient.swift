import Foundation

/// Fetches Datamuse / Wiktionary fallbacks when WordHippo is gated or unreachable.
/// Completions run on the main queue. Never used to bypass the WordHippo check.
final class FallbackClient {
    static let shared = FallbackClient()
    private let session: URLSession

    init() {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 8
        cfg.timeoutIntervalForResource = 10
        cfg.httpAdditionalHeaders = [
            "User-Agent": "WordHippoLookup/1.5 (macOS personal research tool)",
            "Accept": "application/json",
        ]
        session = URLSession(configuration: cfg)
    }

    func lookup(word: String, tab: LookupTab, completion: @escaping ([ResultEvent], String) -> Void) {
        switch tab {
        case .synonyms, .antonyms, .rhymes:
            fetchWords(word: word, tab: tab, completion: completion)
        case .meaning:
            fetchMeaning(word: word, completion: completion)
        case .sentences:
            fetchSentences(word: word, completion: completion)
        }
    }

    private func fetchWords(word: String, tab: LookupTab, completion: @escaping ([ResultEvent], String) -> Void) {
        guard let url = FallbackResults.datamuseURL(word: word, tab: tab) else {
            DispatchQueue.main.async { completion([], FallbackResults.sourceLabel(for: tab, usedMeansLike: false)) }
            return
        }
        get(url) { [weak self] data in
            guard let self = self else { return }
            var words = data.map { FallbackResults.parseDatamuse($0, excluding: word) } ?? []
            self.wikitext(word: word) { wt in
                if tab == .synonyms {
                    words = Self.merge(words, FallbackResults.wikiList(wt, template: "syn"))
                } else if tab == .antonyms {
                    words = Self.merge(words, FallbackResults.wikiList(wt, template: "ant"))
                }
                if tab == .synonyms && words.count < 3, let ml = FallbackResults.datamuseMeansLikeURL(word: word) {
                    self.get(ml) { mlData in
                        let extra = mlData.map { FallbackResults.parseDatamuse($0, excluding: word) } ?? []
                        let merged = Self.merge(words, extra)
                        let section = tab == .synonyms ? "Synonyms" : tab.title
                        DispatchQueue.main.async {
                            completion(FallbackResults.wordEvents(merged, section: section),
                                       FallbackResults.sourceLabel(for: tab, usedMeansLike: words.isEmpty && !extra.isEmpty))
                        }
                    }
                    return
                }
                let section = tab.title
                DispatchQueue.main.async {
                    completion(FallbackResults.wordEvents(words, section: section),
                               FallbackResults.sourceLabel(for: tab, usedMeansLike: false))
                }
            }
        }
    }

    private func fetchMeaning(word: String, completion: @escaping ([ResultEvent], String) -> Void) {
        guard let url = FallbackResults.wiktionaryDefinitionURL(word: word) else {
            DispatchQueue.main.async { completion([], FallbackResults.sourceLabel(for: .meaning, usedMeansLike: false)) }
            return
        }
        get(url) { data in
            let events = data.map { FallbackResults.meaningEvents(fromDefinitionJSON: $0) } ?? []
            DispatchQueue.main.async {
                completion(events, FallbackResults.sourceLabel(for: .meaning, usedMeansLike: false))
            }
        }
    }

    private func fetchSentences(word: String, completion: @escaping ([ResultEvent], String) -> Void) {
        wikitext(word: word) { wt in
            let events = FallbackResults.sentenceEvents(wikitext: wt, word: word)
            DispatchQueue.main.async {
                completion(events, FallbackResults.sourceLabel(for: .sentences, usedMeansLike: false))
            }
        }
    }

    private func wikitext(word: String, completion: @escaping (String) -> Void) {
        guard let url = FallbackResults.wiktionaryWikitextURL(word: word) else { completion(""); return }
        get(url) { data in
            completion(data.map { FallbackResults.wikitext(fromAPI: $0) } ?? "")
        }
    }

    private func get(_ url: URL, completion: @escaping (Data?) -> Void) {
        session.dataTask(with: url) { data, resp, _ in
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            completion(code == 200 ? data : nil)
        }.resume()
    }

    private static func merge(_ a: [String], _ b: [String]) -> [String] {
        var seen = Set(a.map { $0.lowercased() })
        var out = a
        for w in b where seen.insert(w.lowercased()).inserted { out.append(w) }
        return out
    }
}
