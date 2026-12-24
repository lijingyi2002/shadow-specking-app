import Foundation

struct DictionarySense: Identifiable, Hashable {
    let id = UUID()
    let partOfSpeech: String
    let definition: String
    let example: String?
}

struct DictionaryLookupResult {
    enum Source: Equatable {
        case offline
        case online
        case none
    }

    let offline: OfflineDictionaryEntry?
    let onlineSenses: [DictionarySense]
    let source: Source
}

enum DictionaryService {
    private static let lock = NSLock()
    private static var cache: [String: [DictionarySense]] = [:]

    static func lookup(
        _ word: String,
        offline offlineService: OfflineDictionaryService = .shared
    ) async -> DictionaryLookupResult {
        if let offline = await offlineService.lookupAsync(word) {
            return DictionaryLookupResult(offline: offline, onlineSenses: [], source: .offline)
        }

        let senses = await lookupOnline(word)
        return DictionaryLookupResult(
            offline: nil,
            onlineSenses: senses,
            source: senses.isEmpty ? .none : .online
        )
    }

    private static func lookupOnline(_ word: String) async -> [DictionarySense] {
        let key = OfflineDictionaryService.normalize(word)
        guard !key.isEmpty else { return [] }
        if let cached = cachedSenses(for: key) { return cached }

        guard let encoded = key.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
              let url = URL(string: "https://api.dictionaryapi.dev/api/v2/entries/en/\(encoded)") else {
            return []
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { return [] }
            guard let root = try JSONSerialization.jsonObject(with: data) as? [[String: Any]],
                  let first = root.first,
                  let meanings = first["meanings"] as? [[String: Any]] else { return [] }
            var senses: [DictionarySense] = []
            for meaning in meanings {
                let part = meaning["partOfSpeech"] as? String ?? ""
                guard let definitions = meaning["definitions"] as? [[String: Any]] else { continue }
                for definition in definitions.prefix(3) {
                    guard let text = definition["definition"] as? String, !text.isEmpty else { continue }
                    senses.append(DictionarySense(
                        partOfSpeech: part,
                        definition: text,
                        example: definition["example"] as? String
                    ))
                }
            }
            store(senses, for: key)
            return senses
        } catch {
            return []
        }
    }

    private static func cachedSenses(for key: String) -> [DictionarySense]? {
        lock.lock()
        defer { lock.unlock() }
        return cache[key]
    }

    private static func store(_ senses: [DictionarySense], for key: String) {
        lock.lock()
        defer { lock.unlock() }
        cache[key] = senses
    }
}
