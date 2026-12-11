<p align="center"><img src="docs/icon.png" alt="MacBox icon" width="128" height="128"></p>

# MacBox: a secure sandbox for AI agents, apps and untrusted files on Mac

**MacBox runs AI coding agents, browsers and risky files inside a disposable Linux virtual machine on your Mac, so they can't touch your files, passwords or accounts.** Free and open source. Works on Apple Silicon (M1, M2, M3, M4) and Intel Macs.

[Download](https://github.com/Zeshan495/MacBox/releases/latest) · [Website](https://zeshan495.github.io/MacBox/) · [How it works](#how-it-works) · [Security model](#security-model) · [FAQ](#faq)

> **Status: early beta.** MacBox works and is improving quickly, but it has not had an independent security audit yet. Read the [honest limits](#limits) before trusting it with anything important.

---

## Why MacBox?

AI agents such as **Claude Code**, **Codex CLI** or **Aider** can run commands, install packages and edit files by themselves. On your normal Mac, they run with *your* permissions: they can read your SSH keys, browser data, documents and every other project. A prompt injection hidden in a README, a malicious npm package, or a simple mistake can delete files or send private data out.

macOS app sandboxing doesn't help here, because a terminal tool runs as you. **MacBox puts a real wall in between: a separate Linux computer** (a virtual machine) that only gets what you explicitly hand it.

| | Agent on your Mac | Agent inside MacBox |
|---|---|---|
| Reads `~/.ssh`, `~/.aws`, browser profiles | Yes | **No.** They don't exist in the box |
| Sees your other projects and Documents | Yes | **No.** Only the one folder you share (or none) |
| Internet | Unrestricted | **Your choice:** off, normal, or through a VPN with a kill switch |
| Undo the damage | Hard | **One click:** "Erase and start fresh" |
| Your clipboard | Shared | **Not shared** unless you switch it on |

## Who it's for

- **Developers using AI coding agents** who want them to work freely without risking their machine.
- **Anyone opening untrusted things**: unknown repositories, scripts, downloads or websites.
- **Privacy-minded users** who want a separate browser that can only go online through their VPN.
- **Security researchers and students** who need a throwaway Linux desktop on a Mac.

## Features

- **Full screen, like a real computer**: one click (or automatically when a box turns on); sharp 2x Retina scaling; exit with Ctrl+Cmd+F.
- **One-click Linux desktop**: Debian 12 with XFCE, Firefox, a terminal, Git, Python and Node, ready in about a minute.
- **Share one folder, or nothing**: MacBox refuses to share your home folder, Desktop, Documents, system folders or anything containing `.ssh` / `.aws` / `.gnupg` keys.
- **Internet control per box**: **Off** (no network card at all), **Normal**, or **Through VPN**.
- **VPN with kill switch**: import an **OpenVPN** (`.ovpn`) or **WireGuard** (`.conf`) file. If the VPN drops, the box has no internet, so your real IP never leaks. Works with most VPN services' "manual setup" files and with company VPNs.
- **Mac keyboard inside the box**: Cmd works like Ctrl in Linux, so Cmd+C, Cmd+V, Cmd+X, Cmd+Z, Cmd+A, Cmd+F... behave like on a Mac (in the Terminal: Cmd+Shift+C / Cmd+Shift+V). Cmd+V pastes what you copied last, in the box or on your Mac (the Mac text is typed in, so the box never reads your clipboard). Option+Cmd+V always pastes from the Mac.
- **Sound** through your Mac's speakers (on by default); the **microphone** is a separate switch, off by default.
- **Shared folder works like home**: when you share a folder, the box's Downloads, Documents, Pictures, Music and Videos are stored inside it, so what you save in the box lands on your Mac.
- **Optional two-way copy and paste**, off by default, switchable per box.
- **No admin rights by default**: programs in the box can't change its system settings. Switch on "Allow admin rights (sudo)" per box when you need to install software.
- **Erase and start fresh** in one click; your Mac and shared folder are never touched.
- **Activity log** of what each box was allowed to do (never file contents).
- **Optional extra apps**: LibreOffice, VLC, Thunderbird, Chromium, compilers.
- **Updates itself**: the app and the Linux disk update from inside MacBox.
- **Native speed** with Apple's Virtualization framework: ARM64 Linux on Apple Silicon, x86_64 Linux on Intel. No emulation.
- **No kernel extensions, no root helper, no account, no telemetry.**

## Install

Requires **macOS 13 Ventura or newer**.

```bash
curl -fsSL https://raw.githubusercontent.com/Zeshan495/MacBox/main/install.sh | MACBOX_REPO=Zeshan495/MacBox bash
```

The installer downloads the latest release, checks its SHA-256 checksum, installs MacBox in `/Applications` and opens it. Then:

1. **Get started**: downloads the ready-made Linux desktop (about 1 GB, once) with a progress bar.
2. **Create a safe box**: choose a folder to share (default: nothing), internet mode, copy and paste, and optional extra apps.
3. **Turn on**: the desktop appears in about a minute.

Prefer clicking? Download `MacBox.zip` from [Releases](https://github.com/Zeshan495/MacBox/releases/latest), move MacBox to Applications, then right-click it and choose **Open** the first time (the app is not yet notarized by Apple).

## How it works

```
 macOS
 └─ MacBox.app (SwiftUI)
     └─ Apple Virtualization.framework
         └─ Linux VM ("box"): Debian 12 + XFCE desktop
              • its own disk (instant copy-on-write clone)
              • at most ONE shared folder (virtiofs)
              • network card only if you allow internet
              • firewall policy delivered read-only by the app at every start
```

- **The Linux disk is built on GitHub**, not on your Mac. GitHub Actions takes the official Debian 12 cloud image, installs the desktop, Firefox, OpenVPN, WireGuard and developer tools, removes the SSH server, adds MacBox's firewall service and compresses it ([scripts/bake-image.sh](scripts/bake-image.sh), [image/](image/)). Your Mac downloads the finished disk once; each box is a copy-on-write clone of it.
- **The network policy ships inside the app** ([image/policy/policy.sh](image/policy/policy.sh)) and is handed to the box on a read-only disk at every start. If that disk is missing, the box **fails closed** (no network).

## Security model

MacBox assumes whatever runs inside the box **may be malicious**, and enforces limits from the outside:

- **Isolation by a virtual machine**, not by the agent's good behaviour.
- **Files**: one validated shared folder at most (symlinks resolved first), optionally read-only. Nothing else from your Mac is visible.
- **Secrets**: no keys, passwords or credentials are ever passed into a box.
- **Devices**: no USB passthrough, audio, bridged networking or extra shares. Clipboard only if you switch it on.
- **VPN mode**: the firewall only allows traffic to your VPN server outside the tunnel; DNS goes through the VPN; server names are looked up on the Mac; the box user loses administrator rights so nothing inside can disable the kill switch. VPN files are cleaned of anything that runs scripts (`up`, `plugin`, `script-security`, WireGuard `PostUp`, ...). VPN files and logins stay on your Mac, readable only by your user.
- **No admin rights by default**: the desktop user is not in the sudo group and has no password. Admin rights are an explicit per-box switch, only in Normal internet mode, and never in VPN mode. If a box ever had admin rights, MacBox warns that its VPN kill switch can't be guaranteed until you erase it.
- **VPN files** are filtered with an allowlist (only known-safe OpenVPN settings and key/certificate blocks are kept); the kill switch lets only the VPN program itself reach the VPN server.
- **Shared folders**: system and app locations (`/etc`, `/var`, `/opt`, `/Applications`, `~/Applications`, `~/Library`, ...) can never be shared.
- **Recovery**: erase a box at any time; the copy-on-write disk is discarded.

See [SECURITY.md](SECURITY.md) to report a vulnerability.

## FAQ

**How is this different from Docker?**
Docker containers share your Mac's Linux VM kernel and are built for servers. MacBox gives each box its own virtual machine with a desktop, a strict folder and network policy, and one-click reset, designed for running untrusted agents and apps rather than deploying services.

**Can I run Claude Code, Codex CLI or other agents in it?**
Yes. Node, npm, Python and Git are preinstalled. Install the agent inside the box's terminal, share your project folder, and run it there. The agent only sees that folder.

**Does it work on Intel Macs?**
Yes. Intel Macs get an x86_64 Linux disk, Apple Silicon Macs get an ARM64 disk. Both are built natively.

**Which VPNs work?**
Any service that provides OpenVPN (`.ovpn`) or WireGuard (`.conf`) configuration files, usually under "manual setup" or "router setup", plus most company VPNs that use OpenVPN.

**Is it free?** Yes, MIT-licensed open source.

**Does MacBox collect data?** No. It only contacts GitHub to download releases and check for updates.

**Where is my data?** `~/Library/Application Support/MacBox/`.

## Limits

Honest list of what MacBox does **not** do yet:
- No independent security audit. Virtual machines are strong isolation, but hypervisor bugs exist; keep macOS updated.
- Not notarized by Apple yet (ad-hoc signed).
- Normal internet mode is unfiltered (no per-website allow list yet).
- The shared-folder check is path-based: if you share a folder containing secrets, the box can read them.

## Build from source

```bash
xcode-select --install
git clone https://github.com/Zeshan495/MacBox.git && cd MacBox
swift test                 # unit tests (folder policy, VPN file cleaning, updater)
./scripts/build.sh         # builds build/MacBox.app (universal, signed with the virtualization entitlement)
open build/MacBox.app
```

Releases: push a tag like `v0.9.0`. The workflow runs the unit tests and builds the universal app, bakes both Linux disks on native ARM and Intel runners, **boots each disk four times (Normal with admin rights, OpenVPN, WireGuard, internet off) and runs 25+ checks inside it** (desktop and re-login, no SSH, admin rights only when allowed, internet and DNS, VPN kill switch for both VPN types, IPv6 block, locked mode, screen scaling) via [scripts/test-disk.sh](scripts/test-disk.sh), and only then publishes everything to GitHub Releases.

## Contributing
MacBox is open source and contributions are welcome: bug reports, ideas, docs and code. Start with [CONTRIBUTING.md](CONTRIBUTING.md), look for issues labelled **good first issue**, and please follow the [code of conduct](CODE_OF_CONDUCT.md). Security problems: see [SECURITY.md](SECURITY.md).

## License

MIT. See [LICENSE](LICENSE).

---

*Keywords: AI agent sandbox for Mac, run Claude Code safely, Codex CLI sandbox, secure Linux VM for macOS, Apple Virtualization framework app, disposable virtual machine, isolated browser, VPN kill switch, prompt injection protection, Apple Silicon Linux desktop.*
