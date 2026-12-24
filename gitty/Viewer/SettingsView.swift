import SwiftUI
import UIKit

/// Settings, from the bottom of the sidebar: how code looks, the options, the GitHub account,
/// the space saved files and clones take, and About.
struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    @State private var account: Account = .loading
    @State private var usage: (count: Int, bytes: Int64)?
    /// Cloned projects and the space their clones take.
    @State private var cloneUsage: (count: Int, bytes: Int64)?
    @State private var isSigningIn = false
    @State private var isConfirmingSignOut = false
    @State private var isConfirmingDeleteAll = false
    /// The code font and its size, for pages and the symbol levels.
    @AppStorage(CodeTextStyle.fontKey) private var codeFont: CodeFont = .courier
    @AppStorage(CodeTextStyle.sizeKey) private var codeFontSize = Double(CodeTextStyle.defaultSize)
    @AppStorage(CodeTextStyle.themeKey) private var syntaxTheme: SyntaxTheme = .default
    /// How comments are written in the review.
    @AppStorage("reviewFormat") private var reviewFormat: ReviewFormat = .compact
    /// Occurrences matches only identifiers of the selection's kind (tree-sitter).
    @AppStorage(OccurrenceTerm.sameKindKey) private var occurrencesSameKind = false

    /// Projects open on their Diffs page (`BrowserView`).
    @AppStorage("opensOnDiffs") private var opensOnDiffs = false
    @AppStorage(DownloadPrompt.key) private var downloadPrompt: DownloadPrompt = .onMobile
    @AppStorage(AutoUpdate.refreshKey) private var autoRefresh: AutoUpdate = .off
    @AppStorage(AutoUpdate.downloadKey) private var autoDownload: AutoUpdate = .off

    private enum Account {
        case loading
        case signedOut
        /// The account name, when GitHub told us.
        case signedIn(String?)
    }

    var body: some View {
        NavigationStack {
            Form {
                codeSection
                optionsSection
                branchesSection
                gitHubSection
                storageSection
                aboutSection
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .task { await reload() }
        .sheet(isPresented: $isSigningIn) {
            GitHubSignInView {
                isSigningIn = false
                Task { await reload() }
            }
        }
    }

    // MARK: Code and options

    /// The code font, its size and colors, with a line of code in them.
    private var codeSection: some View {
        Section("Code") {
            Picker("Font", selection: $codeFont) {
                ForEach(CodeFont.allCases, id: \.self) { font in
                    Text(font.title).tag(font)
                }
            }
            Stepper(value: $codeFontSize, in: CodeTextStyle.sizes, step: 1) {
                LabeledContent("Size") {
                    Text("\(Int(codeFontSize)) pt").monospacedDigit()
                }
            }
            Picker("Colors", selection: $syntaxTheme) {
                ForEach(SyntaxTheme.allCases, id: \.self) { theme in
                    Text(theme.title).tag(theme)
                }
            }
            CodePreviewLine(font: codeFont, size: codeFontSize, theme: syntaxTheme)
        }
    }

    private var optionsSection: some View {
        Section {
            Picker("Comments", selection: $reviewFormat) {
                Text("Compact").tag(ReviewFormat.compact)
                Text("Markdown").tag(ReviewFormat.markdown)
            }
            Toggle("Same Kind Occurrences", isOn: $occurrencesSameKind)
        } header: {
            Text("Options")
        } footer: {
            Text(optionsFooter)
        }
    }

    private var branchesSection: some View {
        Section {
            Toggle("Open Projects on Diffs", isOn: $opensOnDiffs)
            autoUpdatePicker("Refresh Automatically", selection: $autoRefresh)
            autoUpdatePicker("Download Diffs", selection: $autoDownload)
            Picker("Ask Before Downloading", selection: $downloadPrompt) {
                ForEach(DownloadPrompt.allCases, id: \.self) { Text($0.title).tag($0) }
            }
        } header: {
            Text("Branches and Downloads")
        } footer: {
            Text("Open Projects on Diffs shows a project’s Diffs first, with its code underneath. The others, as you open the app or come back to it: lists the open project’s branches, and downloads the first 5 unread in Diffs so they open at once (cloned projects). Wi-Fi Only leaves out hotspots and Low Data Mode. Ask Before Downloading is for cloning, and for opening a branch or a diff that isn’t downloaded.")
        }
    }

    private func autoUpdatePicker(_ title: LocalizedStringKey, selection: Binding<AutoUpdate>) -> some View {
        Picker(title, selection: selection) {
            ForEach(AutoUpdate.allCases, id: \.self) { Text($0.title).tag($0) }
        }
    }

    /// What the options do, briefly.
    private var optionsFooter: String {
        let comments = reviewFormat == .compact
            ? String(localized: "Comments start with the file and lines, like main.c:12-14.")
            : String(localized: "Comments start with a heading for the file and lines, and the code.")
        let kind = occurrencesSameKind
            ? String(localized: "Occurrences finds only names of the same kind (a field, a type…), not in comments or strings; slower on big projects.")
            : String(localized: "Occurrences finds the word anywhere.")
        return comments + " " + kind
    }

    // MARK: GitHub

    @ViewBuilder
    private var gitHubSection: some View {
        Section {
            switch account {
            case .loading:
                ProgressView()
            case .signedOut:
                Button("Sign In to GitHub") { isSigningIn = true }
            case .signedIn(let login):
                LabeledContent("Account", value: login ?? "Signed In")
                Button("Choose Repositories") { openURL(GitHubAppConfig.installURL) }
                Button("Sign Out", role: .destructive) { isConfirmingSignOut = true }
                    .confirmationDialog("Sign out of GitHub?", isPresented: $isConfirmingSignOut,
                                        titleVisibility: .visible) {
                        Button("Sign Out", role: .destructive) { signOut() }
                        Button("Manage Access on GitHub") { openURL(GitHubAppConfig.authorizationsURL) }
                    } message: {
                        Text("Saved files stay on this device. To revoke gitty’s access, use GitHub’s settings.")
                    }
            }
        } header: {
            Text("GitHub")
        } footer: {
            Text("Signing in opens private repositories. gitty can only read the repositories you choose for its GitHub app.")
        }
    }

    private func signOut() {
        account = .signedOut
        Task { await GitHubAuth.shared.signOut() }
    }

    // MARK: Storage

    private var storageSection: some View {
        Section {
            LabeledContent("Saved Files") {
                if let usage {
                    Text("^[\(usage.count) file](inflect: true), \(Text(usage.bytes, format: .byteCount(style: .file)))")
                } else {
                    ProgressView()
                }
            }
            LabeledContent("Clones") {
                if let cloneUsage {
                    if cloneUsage.count == 0 {
                        Text("None")
                    } else {
                        Text("^[\(cloneUsage.count) project](inflect: true), \(Text(cloneUsage.bytes, format: .byteCount(style: .file)))")
                    }
                } else {
                    ProgressView()
                }
            }
            Button("Delete All Saved Files", role: .destructive) { isConfirmingDeleteAll = true }
                .disabled((usage?.count ?? 0) == 0)
                .confirmationDialog("Delete all saved files?", isPresented: $isConfirmingDeleteAll,
                                    titleVisibility: .visible) {
                    Button("Delete All Saved Files", role: .destructive) { deleteAll() }
                } message: {
                    Text("Files download again when you open them. Your projects, recent files and clones stay.")
                }
        } header: {
            Text("Storage")
        } footer: {
            Text("Saved files open offline and never expire. They download again only when you pull to refresh. A clone has a whole project; delete it by swiping the project in the sidebar (Delete Clone keeps the project).")
        }
    }

    private func deleteAll() {
        usage = (0, 0)
        Task {
            await DocumentStore.shared.deleteAll()
            usage = await DocumentStore.shared.storageUsage()
        }
    }

    // MARK: About

    private var aboutSection: some View {
        Section("About") {
            LabeledContent("Version", value: Self.version)
            NavigationLink("Open-Source Licenses") { LicensesView() }
        }
    }

    private static var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(short) (\(build))"
    }

    // MARK: Loading

    private func reload() async {
        let auth = GitHubAuth.shared
        if await auth.isSignedIn {
            account = .signedIn(await auth.login)
        } else {
            account = .signedOut
        }
        usage = await DocumentStore.shared.storageUsage()
        cloneUsage = await Task.detached(priority: .userInitiated) { CloneIndex.shared.storageUsage() }.value
    }
}

/// The open-source code gitty is built with, and each one's license.
private struct LicensesView: View {
    private struct Package: Identifiable {
        let name: String
        let license: String
        let url: URL
        var id: String { name }
    }

    private let packages = [
        Package(name: "SwiftTreeSitter", license: "BSD 3-Clause License",
                url: URL(string: "https://github.com/tree-sitter/swift-tree-sitter")!),
        Package(name: "tree-sitter", license: "MIT License",
                url: URL(string: "https://github.com/tree-sitter/tree-sitter")!),
        Package(name: "tree-sitter-c", license: "MIT License",
                url: URL(string: "https://github.com/tree-sitter/tree-sitter-c")!),
        Package(name: "tree-sitter-c-sharp", license: "MIT License",
                url: URL(string: "https://github.com/tree-sitter/tree-sitter-c-sharp")!),
        Package(name: "tree-sitter-swift", license: "MIT License",
                url: URL(string: "https://github.com/alex-pinkus/tree-sitter-swift")!),
        Package(name: "tree-sitter-proto", license: "MIT License",
                url: URL(string: "https://github.com/coder3101/tree-sitter-proto")!),
        Package(name: "tree-sitter-rust", license: "MIT License",
                url: URL(string: "https://github.com/tree-sitter/tree-sitter-rust")!),
        Package(name: "tree-sitter-python", license: "MIT License",
                url: URL(string: "https://github.com/tree-sitter/tree-sitter-python")!),
        Package(name: "tree-sitter-zig", license: "MIT License",
                url: URL(string: "https://github.com/tree-sitter-grammars/tree-sitter-zig")!),
        Package(name: "tree-sitter-javascript", license: "MIT License",
                url: URL(string: "https://github.com/tree-sitter/tree-sitter-javascript")!),
        Package(name: "tree-sitter-typescript", license: "MIT License",
                url: URL(string: "https://github.com/tree-sitter/tree-sitter-typescript")!),
        Package(name: "tree-sitter-html", license: "MIT License",
                url: URL(string: "https://github.com/tree-sitter/tree-sitter-html")!),
        Package(name: "tree-sitter-css", license: "MIT License",
                url: URL(string: "https://github.com/tree-sitter/tree-sitter-css")!),
        Package(name: "libgit2", license: "GPL v2 with Linking Exception",
                url: URL(string: "https://github.com/libgit2/libgit2")!),
        Package(name: "JetBrains Mono", license: "SIL Open Font License 1.1",
                url: URL(string: "https://github.com/JetBrains/JetBrainsMono")!),
    ]

    var body: some View {
        List(packages) { package in
            Link(destination: package.url) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(package.name)
                        .foregroundStyle(.primary)
                    Text(package.license)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("Open-Source Licenses")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// How code looks in the chosen font, size and colors. Its own view, with only those as inputs:
/// it's colored (parsed) only when one of them changes, not each time Settings redraws.
private struct CodePreviewLine: View {
    let font: CodeFont
    let size: Double
    let theme: SyntaxTheme

    var body: some View {
        Text(SyntaxColoring.shared.attributed("int main(void) { return 0; } // hi", fileExtension: "c", theme: theme))
            .font(CodeTextStyle(font: font, size: CGFloat(size)).swiftUIFont)
            .lineLimit(1)
            .minimumScaleFactor(0.5)
            .accessibilityHidden(true)
    }
}
