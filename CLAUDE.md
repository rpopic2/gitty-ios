# gitty

An iOS app for reading Git projects: SwiftUI with UIKit, libgit2 and tree-sitter. What it does is listed in `README.md`.

**The goal:** keep the app as simple as possible, with few rules, few exceptions and one way to do each thing.

## Working together
- **Discuss first.** For an idea, a question or "what if", answer with the options, what each one costs and a pick, then wait. Change code only when asked to.
- Don't add features nobody asked for. If something in the app already does most of the job, say so before building a second one.
- Fix the cause, not the symptom. If the cause isn't known, ask how it behaves instead of guessing.
- Keep replies short and in plain words. After a change, say what wasn't checked, and list what to test, the riskiest first.
- Say how many lines a change adds or removes.

## Git
- Work on `dev`. `main` only gets merges, and only when asked.
- One commit for each change, the riskiest last. The message is just a good title.
- No pull requests unless asked. Never force-push.
- This repository is public: no device names, local paths, email addresses or anything else personal, in files or in commit messages.

## Building
- `./build.sh <branch>` builds and installs the app. It needs a Mac with Xcode.
- Without a Swift compiler, say that nothing was compiled.
- GitHub Actions is off on purpose, and there's no automatic release. Leave both as they are.
- New files in `gitty` and `gittyShare` join the Xcode project by themselves.
- iOS 18 and later, Swift 5 mode, everything on the main actor unless it says otherwise.

## Code
- Less code, fewer rules and fewer exceptions. One rule everywhere beats a better one with a special case.
- Few parameters. Don't hide them in member variables, globals or structs that only hold arguments.
- No default parameters and no overloads in the project's own functions.
- No tests, no migrations and no fallbacks just in case.
- Short comments, only for reasons, edge cases and workarounds.
- When a feature is added, changed or removed, update `README.md` in the same commit. It has only the app's name and the list of features.

## How the app works
- **Kinds of projects:** a Web project is read through GitHub's API without cloning. A cloned project and a local folder are read from Git. Codeberg projects have to be cloned.
- **Cloned projects and local folders don't use GitHub's API** for anything Git can do, such as deleting a branch. Only issues and pull requests may, including merging and closing them.
- Issues go through `IssueService` and `IssueWriter`, so that other services can be added.
- Signed in or out, the code is the same.
- **Pulling down only looks for news.** Only Pull changes files. (A file's page in a Web project downloads that file again.)
- **Bottom capsules:** on the left what this page can do, in the middle moving around, on the right search. They never show a spinner.
- **The capsule at the top** shows background work and failed refreshes.
- **Feed:** one post for each commit, and it says exactly what happened. Only the feed remembers what was read.
- **Sheets** have a handle at the top, and no Done or Cancel button.
- **Settings:** the default choice comes first in a menu, and every switch is on by default.

## Keep these
They were discussed and stay: everything in `README.md`, setting stacks aside, folder groups, liking, double tap and hold-to-highlight on a card, the capsule's own hold menu (`HoldFan`), and both feed timelines.
