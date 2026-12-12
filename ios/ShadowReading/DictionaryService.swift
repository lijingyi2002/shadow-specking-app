import Foundation

struct DictionarySense: Identifiable, Hashable {
    let id = UUID()
    let partOfSpeech: String
    let definition: String
    let example: String?
}

enum DictionaryService {
    private static let lock = NSLock()
    private static var cache: [String: [DictionarySense]] = [:]

    static func lookup(_ word: String) async -> [DictionarySense] {
        let key = word.lowercased()
        lock.lock()
        if let cached = cache[key] {
            lock.unlock()
            return cached
        }
        lock.unlock()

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
            lock.lock()
            cache[key] = senses
            lock.unlock()
            return senses
        } catch {
            return []
        }
    }
}
