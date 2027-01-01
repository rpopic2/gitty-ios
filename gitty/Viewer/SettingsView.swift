import SwiftUI

/// From the bottom of the sidebar.
struct SettingsView: View {
    @Environment(\.openURL) private var openURL

    @State private var account: Account = .loading
    @State private var isSigningIn = false
    @State private var isConfirmingSignOut = false
    @AppStorage(CodeTextStyle.fontKey) private var codeFont: CodeFont = .default
    @AppStorage(CodeTextStyle.sizeKey) private var codeFontSize = Double(CodeTextStyle.defaultSize)
    @AppStorage(CodeTextStyle.themeKey) private var syntaxTheme: SyntaxTheme = .default
    @AppStorage(CodeTextStyle.wrapsLinesKey) private var wrapsLines = true
    /// Occurrences matches only identifiers of the selection's kind.
    @AppStorage(OccurrenceTerm.sameKindKey) private var occurrencesSameKind = true

    @AppStorage(AutoUpdate.refreshKey) private var autoRefresh = AutoUpdate.defaultRefresh
    @AppStorage(AutoUpdate.downloadKey) private var autoDownload = AutoUpdate.defaultDownload

    /// A line of text's, so rows with a control (which may reach past it) are as tall as the others.
    @ScaledMetric(relativeTo: .body) private var lineHeight = 22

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
                aboutSection
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
        }
        .presentationDragIndicator(.visible)
        .task { await reload() }
        .sheet(isPresented: $isSigningIn) {
            GitHubSignInView {
                isSigningIn = false
                Task { await reload() }
            }
        }
    }

    // MARK: Code and options

    private var codeSection: some View {
        Section("Code") {
            Group {
                Picker("Font", selection: $codeFont) {
                    ForEach(CodeFont.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Stepper(value: $codeFontSize, in: CodeTextStyle.sizes, step: 1) {
                    LabeledContent("Size") {
                        Text("\(Int(codeFontSize)) pt").monospacedDigit()
                    }
                }
                Picker("Colors", selection: $syntaxTheme) {
                    ForEach(SyntaxTheme.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Toggle("Wrap Lines", isOn: $wrapsLines)
            }
            .frame(height: lineHeight)
            CodePreviewLine(font: codeFont, size: codeFontSize, theme: syntaxTheme)
                .frame(height: lineHeight * 2)
        }
    }

    private var optionsSection: some View {
        Section {
            Toggle("Same Kind Occurrences", isOn: $occurrencesSameKind)
                .frame(height: lineHeight)
        } header: {
            Text("Options")
        } footer: {
            Text("Leaves out comments, strings and names of another kind.")
        }
    }

    private var branchesSection: some View {
        Section {
            Group {
                Picker("Refresh Automatically", selection: $autoRefresh) {
                    ForEach(AutoUpdate.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Picker("Download Automatically", selection: $autoDownload) {
                    ForEach(AutoUpdate.allCases, id: \.self) { Text($0.title).tag($0) }
                }
            }
            .frame(height: lineHeight)
        } header: {
            Text("Branches and Downloads")
        } footer: {
            Text("Refresh looks for new branches, commits and issues. Download gets their code. What gitty doesn’t do by itself has a button.")
        }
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
                        Text("Files already downloaded stay on this device. To revoke gitty’s access, use GitHub’s settings.")
                    }
            }
        } header: {
            Text("GitHub")
        } footer: {
            Text("For private repositories. gitty can only reach the ones you choose.")
        }
    }

    private func signOut() {
        account = .signedOut
        Task { await GitHubAuth.shared.signOut() }
    }

    // MARK: About

    private var aboutSection: some View {
        Section("About") {
            LabeledContent("Version", value: Self.version)
            NavigationLink("Usage") { UsageView() }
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
    }
}

/// The open-source code gitty is built with.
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

/// A line of code in the chosen style. Its own view, so it's parsed only when one of them changes, not
/// each time Settings redraws.
private struct CodePreviewLine: View {
    let font: CodeFont
    let size: Double
    let theme: SyntaxTheme

    var body: some View {
        Text(SyntaxColoring.shared.attributed("int main(void) { return 0; } // hi", fileExtension: "c", theme: theme))
            .font(CodeTextStyle(font: font, size: CGFloat(size), theme: theme, wrapsLines: true).swiftUIFont)
            .lineLimit(1)
            .minimumScaleFactor(0.5)
            .accessibilityHidden(true)
    }
}
