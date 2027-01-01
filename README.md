# gitty

Read and review code on iPhone and iPad: Safari's raw-text look, Photos-style browsing, and a review you can paste into any chat. Offline first: nothing is downloaded unless you ask.

## Features

- **Projects** from a GitHub or Codeberg link, or a **local folder** (Files, or Finder on a Mac), read where it is, uncommitted edits included.
- **Code level:** every symbol of the project under its folders and files, with its code. Tap a title to fold it (hold it for Collapse All or Expand All), tap the code for its full-screen card.
- **Cards:** swipe between symbols, search, find occurrences, and double tap a selection to grow it by syntax. Set a stack of cards aside and come back to it from the bar's menu.
- **Stacks:** cards and search results stack over the Code level; set a stack aside and bring it back from the menu of the bar at the bottom (tap the name, or hold it and slide to an item), which lists the stack's pages too. Search is on the bar's right (symbols, pull requests and issues, commits or branches), what can be done with the view itself on its left. Swipe a branch in its search to delete it, or hold it to check it out. Pages you go back from stay among them, to go forward to, until another opens in their place or the stack closes.
- **Git** (libgit2): clone, branches, history, blame, and diffs of commits and between branches, as pages of the stack. A Web project (GitHub's, not cloned) reads its history, commits and comparisons from GitHub's API; a cloned one only from its clone. A branch is deleted over Git (a push), whatever the project. Issues and pull requests are always from the API (`IssueService`: one for each forge; Codeberg's only to read). Codeberg projects are read only from a clone (Clone in the menu on the left of the feed's and the Code level's bar); `RepoLink` is where another forge's addresses go. What goes on behind the pages (a Git operation, refreshing) shows in a capsule at the top of each (`StatusCapsule`).
- **Feed**: a project's first screen: its commits (the checked-out branch's, and the latest of each other downloaded one), issues and pull requests as posts, the new ones first. Once a post is seen, its blue dot is gone in the search too. The menu on the bar's left has the Full Timeline (seen posts too), a filter for the files, and Pull (or Clone). **To Do** has the reviews, your pull requests, what's assigned to you and your bookmarks.
- **Review:** select code and choose Comment. Comments are Markdown: the file and line, the code, then what you write. Then Share.
- **Syntax** for C, C#, Swift, Rust, Python, Zig, JavaScript, TypeScript, HTML, CSS and Protocol Buffers (tree-sitter), with GitHub, Xcode, Subtle or Solarized colors.

## Building

- Xcode with the iOS 18 SDK or later. iOS 18.0+, iPhone and iPad, and Apple Silicon Macs (My Mac, Designed for iPad).
- Open `gitty.xcodeproj`. The Swift packages (tree-sitter grammars, libgit2) resolve by themselves.
- `./build.sh` pulls, lists the new commits, builds, and installs gitty on the devices named in `devices.local` (not in Git): one on each line, as `xcrun devicectl list devices` names them, and `mac` for this Mac. With a branch's name, it switches to that one first. With `-c`, it builds only if something new came.
- `gitty/` is a synchronized folder: new files join the target automatically. The default actor isolation is `MainActor`; code that runs off the main thread is `nonisolated`.
- **Between devices**, how far each feed was read, the read branches and the bookmarks go through iCloud's key-value storage (`CloudSync`). It needs the iCloud capability with Key-value storage on, so a paid developer account; without it they stay on the device. Bookmarks are kept by repository, so a local folder has those of its `origin`.
- **Private repositories** use gitty's GitHub App, signed in with the device flow. Its client ID and name are in `GitHubAppConfig` (`gitty/Core/GitHubAuth.swift`). For your own app, create a GitHub App with Device Flow on and read and write Contents (to merge pull requests and delete branches), Issues and Pull requests (for likes and comments, and to close pull requests), and put its values there.

## Adding a language

1. Add the grammar's Swift package to the `gitty` target. A grammar without one (Zig) is vendored as a local package in `Packages/`: see `Packages/tree-sitter-zig/README.md`.
2. Put its `highlights.scm` in `gitty/Languages/highlights-<name>.scm`, and a `symbols-<name>.scm` based on its `tags.scm` (`@definition.function`, `.method`, `.class`… with `@name`).
3. Add an entry to `SymbolLanguage.all`: file extensions, body node types, and container node types (whose members get their own entries).

When two patterns of a symbols query capture the same node, the later one gives its kind, so write the general pattern first (`(function_item) @definition.function`) and the specific one after (`(impl_item … (function_item) @definition.method)`). A kind that Symbols mode doesn't show, such as `@definition.import`, hides the node. In highlights queries the later pattern wins too, and only `#eq?`, `#match?` and `#any-of?` (and their `not-` forms) are understood: change Neovim's `#lua-match?` to `#match?`.

## Layout

| Folder | What's in it |
|---|---|
| `gitty/App` | The app, and the root view |
| `gitty/Core` | Projects, local folders, Git (`Git.swift`, `CloneStore.swift`), documents, symbols, diffs, reviews |
| `gitty/Viewer` | The screens: Code level (`SymbolsView`, `CodeTable`), cards (`SymbolPager`), bar, sidebar, diffs |
| `gitty/Languages` | Tree-sitter queries for symbols and highlighting |
| `gittyShare` | Share extension: opens a link shared from Safari in gitty |
| `Packages` | Grammars vendored as local Swift packages (Zig) |
