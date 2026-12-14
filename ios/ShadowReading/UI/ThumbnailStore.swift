import CryptoKit
import Foundation
import SwiftUI
import UIKit

/// 从 SMB 读取缩略图（优先同名 -thumb.jpg），内存 + 沙盒磁盘缓存。
@MainActor
final class ThumbnailStore: ObservableObject {
    @Published private(set) var images: [String: UIImage] = [:]

    private var client: SMBClient?
    private var inFlight: Set<String> = []
    private var failed: Set<String> = []
    private let cacheDirectory: URL

    init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        cacheDirectory = docs.appendingPathComponent("ThumbnailCache", isDirectory: true)
        try? FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
    }

    func bind(client: SMBClient) {
        self.client = client
        failed.removeAll()
    }

    func image(for path: String?) -> UIImage? {
        guard let path else { return nil }
        return images[path]
    }

    func load(_ path: String?) async {
        guard let path, !path.isEmpty, images[path] == nil, !inFlight.contains(path), !failed.contains(path), let client else {
            return
        }
        inFlight.insert(path)
        defer { inFlight.remove(path) }

        let file = cacheURL(for: path)
        if let data = try? Data(contentsOf: file), let image = UIImage(data: data) {
            images[path] = image
            return
        }

        do {
            let data = try await client.read(path: path)
            guard let image = UIImage(data: data) else {
                failed.insert(path)
                return
            }
            images[path] = image
            try? data.write(to: file, options: .atomic)
        } catch {
            failed.insert(path)
        }
    }

    private func cacheURL(for path: String) -> URL {
        let digest = SHA256.hash(data: Data(path.utf8))
        let name = digest.map { String(format: "%02x", $0) }.joined()
        return cacheDirectory.appendingPathComponent(name + ".jpg")
    }
}

/// 优先显示 SMB 缩略图，失败或无图时显示暖色渐变 fallback。
struct RemoteThumbnail: View {
    let path: String?
    var seed: String = "小影"
    var symbol: String = "play.rectangle.fill"
    var showsSymbolOnFallback: Bool = true

    @EnvironmentObject private var store: ThumbnailStore

    var body: some View {
        Group {
            if let image = store.image(for: path) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                FallbackCover(seed: seed, symbol: symbol, showsSymbol: showsSymbolOnFallback)
            }
        }
        .task(id: path) {
            if let path { await store.load(path) }
        }
    }
}
