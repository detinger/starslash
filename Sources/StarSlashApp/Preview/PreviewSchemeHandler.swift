import Foundation
import UniformTypeIdentifiers
import WebKit

/// Which local files the preview may read (PLAN.md §12). Paths are canonical (`realpath`), so
/// symlinks and `..` are resolved before the containment check.
struct PreviewAccessPolicy: Sendable, Equatable {
    var assetRoot: String?
    var docRoots: [String] = []

    init(assetRoot: URL, docRoots: [URL]) {
        self.assetRoot = Self.canonicalPath(assetRoot.path)
        var roots: [String] = []
        for root in docRoots {
            if let path = Self.canonicalPath(root.path), !roots.contains(path) { roots.append(path) }
        }
        self.docRoots = roots
    }

    /// Extensions the preview may load from documents' folders: images, stylesheets and fonts.
    static let documentExtensions: Set<String> = [
        "png", "jpg", "jpeg", "gif", "webp", "avif", "svg", "bmp", "ico", "tif", "tiff", "heic",
        "css", "woff", "woff2", "ttf", "otf",
    ]

    static let maxFileSize = 128 * 1024 * 1024

    static func canonicalPath(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    static func isInside(_ path: String, root: String) -> Bool {
        if root == "/" { return true }
        return path == root || path.hasPrefix(root.hasSuffix("/") ? root : root + "/")
    }

    /// Resolves an asset path (relative to the bundled Preview folder) to a readable file.
    func assetFile(_ relativePath: String) -> String? {
        guard let assetRoot else { return nil }
        let components = relativePath.split(separator: "/", omittingEmptySubsequences: true)
        guard !components.isEmpty,
              !components.contains(where: { $0 == ".." || $0 == "." || $0.hasPrefix(".") }) else { return nil }
        let joined = assetRoot + "/" + components.joined(separator: "/")
        guard let canonical = Self.canonicalPath(joined), Self.isInside(canonical, root: assetRoot) else { return nil }
        return canonical
    }

    /// Resolves an absolute path from a `starslash://doc/` URL to a readable file within the roots.
    func documentFile(_ absolutePath: String) -> String? {
        guard absolutePath.hasPrefix("/"),
              Self.documentExtensions.contains((absolutePath as NSString).pathExtension.lowercased()),
              let canonical = Self.canonicalPath(absolutePath) else { return nil }
        // The extension check applies to the symlink target too.
        guard Self.documentExtensions.contains((canonical as NSString).pathExtension.lowercased()) else { return nil }
        return docRoots.contains(where: { Self.isInside(canonical, root: $0) }) ? canonical : nil
    }
}

/// Serves `starslash://asset/<path>` from the bundled Preview resources and `starslash://doc/<path>`
/// from local files allowed by `PreviewAccessPolicy`. Files are read off the main actor.
@MainActor
final class PreviewSchemeHandler: NSObject, WKURLSchemeHandler {
    var policy: PreviewAccessPolicy

    private var active: [ObjectIdentifier: any WKURLSchemeTask] = [:]

    init(policy: PreviewAccessPolicy) {
        self.policy = policy
    }

    struct Payload: Sendable {
        var status: Int
        var mimeType: String
        var data: Data
    }

    func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
        let key = ObjectIdentifier(urlSchemeTask)
        active[key] = urlSchemeTask
        let url = urlSchemeTask.request.url
        let policy = self.policy
        Task { [weak self] in
            let payload = await Task.detached(priority: .userInitiated) {
                Self.load(url, policy: policy)
            }.value
            guard let self, let task = self.active.removeValue(forKey: key) else { return }
            self.respond(task, url: url, payload: payload)
        }
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {
        active.removeValue(forKey: ObjectIdentifier(urlSchemeTask))
    }

    private func respond(_ task: any WKURLSchemeTask, url: URL?, payload: Payload) {
        guard let url else {
            task.didFailWithError(URLError(.badURL))
            return
        }
        var headers = [
            "Content-Length": String(payload.data.count),
            "Cache-Control": "no-cache",
            "X-Content-Type-Options": "nosniff",
            // Fonts are fetched in CORS mode from the starslash://doc page origin.
            "Access-Control-Allow-Origin": "*",
        ]
        if payload.status == 200 { headers["Content-Type"] = payload.mimeType }
        guard let response = HTTPURLResponse(
            url: url, statusCode: payload.status, httpVersion: "HTTP/1.1", headerFields: headers
        ) else {
            task.didFailWithError(URLError(.cannotParseResponse))
            return
        }
        task.didReceive(response)
        if !payload.data.isEmpty { task.didReceive(payload.data) }
        task.didFinish()
    }

    nonisolated static func load(_ url: URL?, policy: PreviewAccessPolicy) -> Payload {
        let notFound = Payload(status: 404, mimeType: "text/plain", data: Data())
        guard let url, url.scheme?.lowercased() == PreviewURL.scheme, let host = url.host()?.lowercased() else {
            return notFound
        }
        let path: String?
        switch host {
        case PreviewURL.assetHost:
            path = policy.assetFile(url.path(percentEncoded: false))
        case PreviewURL.docHost:
            path = policy.documentFile(url.path(percentEncoded: false))
        default:
            path = nil
        }
        guard let path else { return Payload(status: 403, mimeType: "text/plain", data: Data()) }
        let fileURL = URL(fileURLWithPath: path)
        guard let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true,
              (values.fileSize ?? 0) <= PreviewAccessPolicy.maxFileSize,
              let data = try? Data(contentsOf: fileURL, options: .mappedIfSafe) else {
            return notFound
        }
        return Payload(status: 200, mimeType: mimeType(forExtension: fileURL.pathExtension), data: data)
    }

    nonisolated static func mimeType(forExtension ext: String) -> String {
        switch ext.lowercased() {
        case "html", "htm": "text/html; charset=utf-8"
        case "css": "text/css; charset=utf-8"
        case "js", "mjs": "text/javascript; charset=utf-8"
        case "json": "application/json"
        case "svg": "image/svg+xml"
        case "png": "image/png"
        case "jpg", "jpeg": "image/jpeg"
        case "gif": "image/gif"
        case "webp": "image/webp"
        case "avif": "image/avif"
        case "bmp": "image/bmp"
        case "ico": "image/x-icon"
        case "tif", "tiff": "image/tiff"
        case "heic": "image/heic"
        case "woff": "font/woff"
        case "woff2": "font/woff2"
        case "ttf": "font/ttf"
        case "otf": "font/otf"
        default: UTType(filenameExtension: ext)?.preferredMIMEType ?? "application/octet-stream"
        }
    }
}
