# Security

3xuist is an independent macOS client for 3x-ui. This project is in beta.

## Reporting security issues

Please do not publish secrets or unredacted server information in a GitHub
issue. If private vulnerability reporting is enabled for the repository, use
it; otherwise contact the maintainer privately at https://t.me/goyongsu.

## Data handling

- Panel credentials, API tokens, persistent cookies and VPN links remain in
  macOS Keychain. OTP codes are not saved.
- The application uses HTTPS and the platform's standard TLS validation.
- Exported profile settings contain server URLs and usernames, but not secrets
  held in Keychain. Database backups may contain sensitive client data.
- Shareable load reports use an explicit numeric allowlist and known process labels, omit profile/host/user, client data, raw SSH/API responses, key material and log text. Reports save locally only; review operational details before sharing.
- Keep backups private. Never commit them, a downloaded panel OpenAPI document,
  real server addresses, tokens, private keys or unredacted screenshots.
- Installation of panel/Xray updates and destructive client operations require
  deliberate confirmation. Test on a non-production panel first.

- Optional SSH uses local OpenSSH, strict known-host validation, key authentication, and fixed commands only. For a selected identity, the macOS system ssh can retrieve its previously stored passphrase from Keychain. No remote password or keyboard-interactive authentication is permitted, and arbitrary SSH_ASKPASS programs are not used. Private keys and passphrases are not copied or read by the application. The server-side swap helper requires explicit installation, a dedicated restricted sudo rule and conservative preflight checks; no automatic execution. It cannot guarantee recovery during kernel or host failure. See Documentation/SSH.ru.md.

Linux/Telegram Proxy profiles use fixed read-only SSH collectors for systemd, /proc, and sysstat. Optional MTProxy stats are fetched only over loopback. No sudo, remote installation, service mutation, log capture, or raw execution arguments are used in this profile type. The Linux diagnostic report contains only normalized technical metrics and known service labels; inspect it before sharing.

The system update inventory uses a fixed read-only SSH collector for known systemd units, /proc/comm and local APT metadata. It does not refresh repositories, request sudo, install packages, execute service binaries or restart services. Package candidates reflect the server’s existing cache and configured repositories; no result is treated as proof of the most recent upstream release. Results stay in memory per SSH profile.

The beta release build is ad-hoc signed. Developer ID signing and notarization
are not configured; prefer building from source locally until they are added.
