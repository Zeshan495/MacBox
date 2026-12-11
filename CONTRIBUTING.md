# Contributing to MacBox

Thanks for helping make MacBox better! MacBox is a security tool, so we care about careful, well-tested changes. Everyone is welcome: first-time contributors included.

## Ways to help
- **Report a bug**: open an issue with the *Bug report* form.
- **Suggest a feature**: open an issue with the *Feature request* form, or start a Discussion.
- **Improve docs**: README, website (`docs/`), comments.
- **Write code**: pick an issue labelled `good first issue` or `help wanted`, and say in the issue that you're working on it.
- **Security problems**: do **not** open a public issue. See [SECURITY.md](SECURITY.md).

## How changes get in (pull requests)
Like Bitcoin and most open-source projects, nobody pushes straight to `main`:
1. Fork the repo and create a branch: `git checkout -b fix-short-name`.
2. Make your change, small and focused. One topic per pull request.
3. Run the checks below.
4. Open a pull request and fill in the template. CI builds the app and runs the unit tests automatically.
5. A maintainer reviews. Security-sensitive parts (see below) need extra careful review. We may ask for changes; that's normal.
6. When approved and green, a maintainer merges. Releases are made by maintainers by pushing a version tag.

## Project layout
| Path | What it is |
|---|---|
| `Sources/MacBox/` | The macOS app (Swift, SwiftUI, Apple Virtualization framework) |
| `Tests/MacBoxTests/` | Unit tests (`swift test`) |
| `image/` | What goes into the Linux disk (`bake-inside.sh`, `rootfs/`) |
| `image/policy/policy.sh` | Network/firewall/folder policy run inside the box at every start. **Must stay identical** to the text in `Sources/MacBox/PolicyScript.swift` (a test checks this) |
| `scripts/` | Build the app, bake and test the Linux disk |
| `.github/workflows/` | CI (every push/PR) and release (version tags) |
| `docs/` | Website (GitHub Pages) |

## Before you open a pull request
On a Mac (macOS 13+, Xcode command line tools):
```bash
swift test               # unit tests
./scripts/build.sh       # builds build/MacBox.app
open build/MacBox.app    # try your change
```
Shell scripts: run `shellcheck -S warning` on any script you change.
If you change `image/policy/policy.sh`, copy it into `Sources/MacBox/PolicyScript.swift` too.
Changes to the Linux disk (`image/`, `scripts/bake-image.sh`) are built and boot-tested by the release workflow; maintainers can run it for you.

## Security-sensitive areas (extra review)
Anything that changes what a box can reach: `FolderPolicy.swift`, `VPN.swift`, `VMRunner.swift` (devices), `CloudInit.swift`, `image/policy/policy.sh`, `image/rootfs/`, `Updater.swift`. Explain in the pull request why the change is safe. The rule of MacBox: **the box is assumed hostile; limits are enforced from outside it.**

## Style
- Plain, friendly wording in the app: MacBox is for non-technical people too.
- Small functions, comments that say *why*.
- Swift: compile cleanly with no new warnings; keep macOS 13 support (`#available` for newer APIs).

## License
By contributing you agree your contribution is licensed under the [MIT License](LICENSE).
