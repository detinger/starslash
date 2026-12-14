import AppKit
import StarSlashCore
import SwiftUI

/// The About window (StarSlash ▸ About StarSlash): the icon at full size, the version, what the
/// app is for, and credits. Replaces the small standard About panel.
struct AboutView: View {
    @State private var showNotices = false

    var body: some View {
        HStack(alignment: .top, spacing: 34) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .interpolation(.high)
                .frame(width: 220, height: 220)
                .accessibilityLabel(Branding.iconAccessibilityLabel)

            VStack(alignment: .leading, spacing: 0) {
                Text(Branding.productName)
                    .font(.system(size: 34, weight: .semibold))
                    .foregroundStyle(Color.themeH1)
                Text("A native macOS workspace for writing, previewing and publishing Markdown.")
                    .font(.system(size: 14))
                    .foregroundStyle(Color.themeHeading)
                    .padding(.top, 4)
                Text(Self.versionLine)
                    .font(.system(size: 12).monospacedDigit())
                    .foregroundStyle(Color.themeSidebarText.opacity(0.7))
                    .textSelection(.enabled)
                    .padding(.top, 8)

                Rectangle().fill(Color.themeHeadingUnderline).frame(height: 1).padding(.vertical, 18)

                VStack(alignment: .leading, spacing: 12) {
                    AboutFeature(icon: "doc.text", title: "Source editor",
                                 detail: "SF Mono editor with Markdown highlighting, tabs, outline, autosave and crash recovery.")
                    AboutFeature(icon: "doc.richtext", title: "Live preview",
                                 detail: "Rendered side by side, with math (KaTeX), Mermaid diagrams and your export styles.")
                    AboutFeature(icon: "square.and.arrow.up", title: "Pandoc export",
                                 detail: "HTML, Word and PDF through your installed Pandoc and mdx styles.")
                    AboutFeature(icon: "terminal", title: "Embedded terminal",
                                 detail: "Ghostty in the bottom panel, for shells and command-line AI agents.")
                    AboutFeature(icon: "folder", title: "Plain files",
                                 detail: "Ordinary Markdown in your own folders, local or synced. No account, no telemetry.")
                }

                Text("A personal, opinionated editor, built for its author’s workflow and coded with Claude. Built with Swift, SwiftUI and AppKit. Uses Ghostty, swift-markdown (cmark-gfm), KaTeX and Mermaid. Colours after the Obsidianite theme by Benny Guo.")
                    .font(.system(size: 11))
                    .foregroundStyle(Color.themeSidebarText.opacity(0.6))
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 20)

                HStack {
                    if Self.noticesURL != nil {
                        Button("Acknowledgements…") { showNotices = true }
                    }
                    Spacer()
                    Button("Copy Version") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString("\(Branding.productName) \(Self.versionLine)", forType: .string)
                    }
                }
                .controlSize(.small)
                .padding(.top, 16)
            }
        }
        .padding(36)
        .frame(width: 760)
        .foregroundStyle(Color.themeText)
        .sheet(isPresented: $showNotices) { NoticesSheet() }
    }

    /// "Version 0.3.0 (42) · macOS 15+ · Apple Silicon"; unbundled runs have no version keys.
    static var versionLine: String {
        let info = Bundle.main.infoDictionary ?? [:]
        let version = (info["CFBundleShortVersionString"] as? String).map { short in
            "Version \(short)" + ((info["CFBundleVersion"] as? String).map { " (\($0))" } ?? "")
        } ?? "Development build"
        return "\(version) · macOS 15+ · Apple Silicon"
    }

    /// THIRD_PARTY_NOTICES.md, copied into the bundle's Resources by Scripts/build-app.sh.
    static var noticesURL: URL? {
        Bundle.main.url(forResource: "THIRD_PARTY_NOTICES", withExtension: "md")
    }
}

private struct AboutFeature: View {
    let icon: String
    let title: String
    let detail: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 14))
                .foregroundStyle(Color.themeAccent)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(Color.themeHeading)
                Text(detail).font(.system(size: 12)).foregroundStyle(Color.themeSidebarText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// The bundled notices, read-only (the file lives inside the signed app bundle).
private struct NoticesSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                Text(text)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(Color.themeText)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(20)
            }
            Rectangle().fill(Color.themePaneBorder).frame(height: 1)
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .padding(12)
        }
        .frame(width: 680, height: 520)
        .background(Color.themeBackground)
    }

    private var text: String {
        AboutView.noticesURL.flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? "Notices not found."
    }
}
