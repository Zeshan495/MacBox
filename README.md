# MacBox v0.1

A small macOS app that runs a Linux VM (Apple Virtualization.framework) with access to **one** project folder and **no network by default**. Works on Apple Silicon (ARM64 Linux guest) and Intel (x86_64 Linux guest).

## Requirements
- macOS 13 or newer
- Xcode command line tools: `xcode-select --install`

## Quick start (one command)
```bash
curl -fsSL https://raw.githubusercontent.com/Zeshan495/MacBox/main/install.sh | MACBOX_REPO=Zeshan495/MacBox bash
```
Installs MacBox and opens it. Then, with no Terminal needed:
1. **Get started** downloads a finished Linux desktop disk (about 1 GB, once) from GitHub, with a progress bar.
2. **Create a safe box**: tick the apps you want (browser, office, email, video, developer tools), choose whether to share a folder (default: nothing) and whether the internet is allowed, then **Create**.
3. **Turn on**: the desktop appears in about a minute. Firefox, Tor, a terminal, Git, Python and Node are already installed. Optional extras (LibreOffice, VLC, Thunderbird, Chromium) download once on the first start.
4. Later: **Turn on / Turn off**. Use the ⋯ menu to cut off the internet, change the shared folder, or erase the box and start fresh.

The most secure setup is: no shared folder and internet off after setup. Nothing in the box can see your Mac's files, passwords or accounts.

## Internet modes
Choose per box (and change any time from the ⋯ menu while the box is off):
- **Off**: the box has no network card at all.
- **Normal**: direct internet. The box still cannot see your Mac's files.
- **Through Tor**: Tor runs inside the box and a firewall forces every connection through it (TCP via Tor, DNS via Tor, everything else including IPv6 and UDP blocked). The `agent` user has no administrator rights in this mode, so apps cannot switch the firewall off. The firewall mode is read at every boot from a tiny read-only disk, and if that disk is missing the box fails closed (no network).

MacBox shows Tor's connection progress ("Connecting to Tor… 45%"). If your network blocks Tor, turn the box off and use ⋯ → **Tor bridges…** to paste obfs4 bridges from bridges.torproject.org.

The network policy itself ships inside the app and is handed to the box on every start (`image/policy/policy.sh`), so fixes do not need a new Linux disk.

Tor hides your location from websites; it is not a full anonymity guarantee. A normal browser like Firefox ESR is easier to fingerprint than Tor Browser, and logging in to personal accounts identifies you. Your internet provider can see that you use Tor.

## Updates and version
The bottom of the sidebar shows the MacBox version and the Linux disk in use. MacBox checks GitHub on launch: **Update now** downloads the new app, verifies its checksum, replaces itself and reopens (turn your boxes off first). When a newer Linux disk is published, **Download new Linux disk** fetches it for new boxes; existing boxes are not changed.

## Copy and paste
Off by default. Switch it on per box (when creating it, or ⋯ → **Allow copy and paste** while the box is off). It uses Apple's built-in SPICE clipboard channel and the `spice-vdagent` helper in the disk. Only use it for boxes you trust: the box can read what you copy and can put text on your clipboard.

## How the Linux disk is built
GitHub Actions builds the disk on native ARM and Intel Linux machines (`scripts/bake-image.sh`, `image/`): it takes the official Debian 12 cloud image, installs the XFCE desktop, Firefox, Tor and developer tools, removes the SSH server, adds the MacBox firewall service, then compresses it. Your Mac downloads the finished disk once; every box is an instant copy-on-write clone of it.

## Install from GitHub
Once a release is published (see "Publishing" below):
```bash
curl -fsSL https://raw.githubusercontent.com/OWNER/MacBox/main/install.sh | MACBOX_REPO=OWNER/MacBox bash
```
This downloads the latest universal build (Apple Silicon + Intel), verifies its checksum, installs it to `/Applications`, and clears the quarantine flag (the app is ad-hoc signed, not notarized). Or download `MacBox.zip` from the Releases page and drag the app to Applications; the first launch then needs right-click > Open.

## Publishing (maintainer)
```bash
git tag v0.1.0 && git push origin main --tags
```
The GitHub Actions workflow builds the universal app on a macOS runner and attaches `MacBox.zip` to a new Release.

## Build from source
```bash
cd MacBox
./scripts/build.sh        # builds build/MacBox.app, signed with the virtualization entitlement
./scripts/fetch-iso.sh    # downloads + verifies the Alpine ISO matching your Mac's architecture
open build/MacBox.app
```

## Manual install with an ISO (advanced)
1. **New sandbox** → pick a project folder, leave internet off, choose the downloaded Alpine ISO from `~/Library/Application Support/MacBox/images/`.
2. **Start**. The Display tab shows the VM. Log in as `root` (no password) on the Alpine live ISO.
3. Install to the VM disk: run `setup-alpine`, answer the prompts, choose `sys` mode on `vda`, then power off.
4. Menu (…) → **Detach installer ISO**, then **Start** again. It now boots from its own disk.
5. In the guest, mount your project: `mkdir -p /mnt/workspace && mount -t virtiofs workspace /mnt/workspace`
6. Installing agent tooling (Node, Python, your CLI agent) needs the internet. Either enable NAT for that setup session, or do it with the sandbox network on and turn it back off afterwards via a new sandbox cloned from the prepared disk (v0.1 has no clone button yet).

## What is enforced (on the host, not by the agent's good behaviour)
- Exactly one virtiofs share, validated first: refuses `/`, your home folder or any parent of it, Desktop/Documents/Downloads/Library themselves, system paths, and folders containing `.ssh`, `.aws`, `.gnupg`, `.kube`, etc.
- No network device unless you turn it on.
- No clipboard, audio, USB passthrough, bridged networking or extra shares are ever added.
- Reset wipes the guest disk; Delete removes the VM. Your project folder is never touched by either.
- Per-sandbox audit log (start/stop/permissions, no file contents).

## Not done yet (honest list)
- Domain allow-listing. v0.1 network is all or nothing (NAT).
- Guest-side agent runner and a streaming terminal (use the Display tab; serial log is read-only).
- Sandbox clone/snapshot, clipboard grant, multiple agents.
- VM-level isolation tests. Unit tests cover the folder-sharing policy (`swift test`); none of this has been security-reviewed.
- The file-share check is a path-based guard, not a defence against a hostile project folder that you chose yourself.

Data lives in `~/Library/Application Support/MacBox/`.
