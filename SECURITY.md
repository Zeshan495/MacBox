# Security policy

MacBox is a security tool, so reports are very welcome.

## Reporting a vulnerability

Please **do not open a public issue** for security problems. Instead, use GitHub's private reporting:
**Security tab → Report a vulnerability** on https://github.com/Zeshan495/MacBox/security/advisories/new

Include what you found, how to reproduce it, and what an attacker could gain (for example: reading files outside the shared folder, bypassing the VPN kill switch, or escaping the box).

## Scope

In scope:
- Anything that lets code inside a box read or change files on the Mac other than the shared folder.
- Bypassing the network mode (internet when it is Off, traffic outside the VPN in VPN mode, DNS leaks).
- Weaknesses in the update process (installing something that was not built by this repository).
- Problems in VPN file cleaning that let a VPN file run commands.

Out of scope: bugs in Apple's Virtualization framework or the Linux kernel themselves (please report those upstream), and anything that requires the person to share a folder that already contains the secret.

## Supported versions

Only the latest release receives fixes. MacBox updates itself from the sidebar.
