import AppKit
import StarSlashCore

/// The deck theme cards' pictures: a short sample deck's first slide in each theme, rendered by
/// the same marp-core as the preview (`SlideExporter.firstSlide`), one theme after another. A
/// picture is made again when its theme's CSS changes.
@MainActor @Observable
final class DeckThumbnails {
    static let shared = DeckThumbnails()

    /// By `DeckThemeSet.keys`' values.
    private(set) var images: [String: NSImage] = [:]
    /// Keys whose slide could not be rendered: not tried again until the theme changes.
    private(set) var failed: Set<String> = []

    @ObservationIgnored private var queue: [(key: String, name: String, themes: [String])] = []
    @ObservationIgnored private var worker: Task<Void, Never>?

    /// A card's picture: `.some(nil)` while it is being made, nil when there is none.
    func picture(_ key: String?) -> StyleThumbnails.Entry?? {
        guard let key else { return nil }
        if let image = images[key] { return .some(StyleThumbnails.Entry(image: image, look: nil)) }
        return failed.contains(key) ? nil : .some(nil)
    }

    /// Makes the pictures `set` lacks.
    func request(_ set: DeckThemeSet) {
        for choice in set.choices {
            guard let key = set.keys[choice.name], images[key] == nil, !failed.contains(key),
                  !queue.contains(where: { $0.key == key }) else { continue }
            queue.append((key, choice.name, set.css))
        }
        guard worker == nil, !queue.isEmpty else { return }
        worker = Task { [weak self] in await self?.work() }
    }

    private func work() async {
        while !queue.isEmpty {
            let item = queue.removeFirst()
            if let image = await SlideExporter.firstSlide(of: Self.sample(theme: item.name), themes: item.themes) {
                images[item.key] = image
            } else {
                failed.insert(item.key)
            }
        }
        worker = nil
    }

    static func sample(theme: String) -> String {
        """
        ---
        marp: true
        theme: \(theme)
        ---

        # Slide title

        Text with **bold**, `code` and a [link](#).

        - A point
        - Another point

        """
    }
}
