# Security

What Fadim does to protect you, and what it does not. Each point names the code
or test that backs it.

## Connections

- TLS is on by default for new accounts (port 6697). The engine uses
  Network.framework with the system's trust evaluation (`Source/IRC/FDIRCConnection.m`).
- A certificate the system does not trust stops the connection at once and shows
  an alert with the certificate. Nothing is sent before you decide. Trust and
  Connect pins that certificate's SHA-256 fingerprint to the account; any other
  untrusted certificate is refused again. Tested by the `tls-trust` integration
  scenario.
- You can turn TLS off per account. Then everything, passwords included, travels
  in clear text. Fadim does not warn about this beyond the setting itself.
- IRCv3 STS: a server that advertises a policy over plaintext gets nothing but
  `CAP LS` before Fadim closes and reconnects over TLS to the port it names. Over
  TLS, the policy's duration is recorded for the host in Fadim's preferences, and
  until it ends every account that names the host connects over TLS to that port,
  even with TLS turned off in its settings. If TLS cannot be reached then, Fadim
  keeps trying TLS and never falls back to plaintext. A certificate the system
  does not trust is refused on such a connection with no offer to trust it,
  unless its fingerprint was pinned already. A duration of 0 ends the policy.
  The `preload` flag is ignored: Fadim ships no preload list. Tested by the `sts`
  scenario and the `FDIRCSTSTests` unit tests.
- SASL PLAIN is supported. With authentication set to SASL, a failed login
  disconnects instead of falling back to a server password (unit tests
  `requiredSASLNeverFallsBackToPass`, `failedSASLDisconnectsWithAuthenticationError`).
- SASL EXTERNAL logs in with a client certificate chosen from your Keychain's
  identities in the account settings. The account keeps only the certificate's
  SHA-256 fingerprint, which is not a secret; the private key stays in the
  Keychain. If no identity with that fingerprint is there any more, Fadim says so
  and does not connect. Tested by the `certfp` scenario.
- A line from the server longer than 16 KiB closes the connection, and at most
  4 MB of received data waits to be shown: past that Fadim stops reading until
  it catches up. A server cannot make Fadim buffer without limit
  (`Source/IRC/FDIRCConnection.m`).
- Outgoing lines are rate limited (5 at once, then one every half second) so the
  server does not disconnect you for flooding. CTCP replies have their own limit
  (`ctcpRepliesAreRateLimited`).

## Passwords

- Account passwords are kept in your login Keychain as internet passwords with the
  protocol code `FdIM`. Adium uses `AdIM`, so the two apps never read or
  overwrite each other's items (`Source/AdiumPasswords.m`).
- Passwords never reach the debug log: `PASS`, `AUTHENTICATE` and similar lines
  are logged as `<redacted>` (`passwordsNeverReachTheLog`).
- When NickServ asks you to identify, Fadim can keep that password in the
  Keychain and send it for you. A password you type yourself, as in
  `/msg NickServ IDENTIFY …`, `/ns identify …` or `/msg Q AUTH …`, is sent as
  typed but shown, logged and indexed with the password hidden. Services Fadim
  does not know by name get no such care (`FDIRCServicesTests`, `services`
  scenario).

## What other people send you

- Messages, topics, nicks and notices are IRC text, not HTML. They are escaped
  before they reach the message view, so markup, scripts and `javascript:` links
  show as text. IRC colors and formatting codes become styled text. Tested by the
  `untrusted` scenario, which sends HTML, `<script>`, an `onerror` image and a
  `javascript:` link in messages and in a topic.
- Web addresses in messages become links. Clicking one opens it in your browser;
  Fadim never loads a page or a preview itself.
- `irc://` and `ircs://` links, from a chat or from another app, are parsed
  strictly (`Source/IRC/FDIRCLink.m`): a target or key with spaces, control
  characters or commas is refused, so a link cannot smuggle a second IRC command.
  A link clicked in a chat always opens in Fadim, whichever app the system
  uses for IRC links. Tested by `FDIRCLinkTests` and the `untrusted` scenario.
- The message view loads nothing from the network. Its page may load only
  `fadim-file:` and `data:` URLs (a Content-Security-Policy), and `fadim-file:`
  serves only the app bundle, Fadim's folders in Application Support (where your
  Xtras are) and Caches, and images in the temporary folder. Message
  styles that link to web fonts or images get none of them. The view keeps no
  cookies or site data (a non-persistent data store). Tested by `untrusted`: a
  stylesheet outside those folders and one on a web server at 127.0.0.1 are both
  refused, and the server sees no connection. Not checked: DNS lookups for the
  host names in links.
- Clicking a web link opens it in your browser; the view itself never leaves its
  page and opens no windows.
- Other people's DCC offers (file transfers and direct chats) are refused
  without connecting (`dccOffersAreRefused`).
- Fadim answers CTCP PING and CLIENTINFO. VERSION (which tells others you use
  Fadim) and TIME (which tells them your time zone) are off unless you turn them
  on in the account's options (`ctcpRepliesFollowPrivacySettings`).
- Notifications show the sender and the message text on your screen, including
  the lock screen if your system settings allow it. Replayed bouncer history
  raises none.

## What runs inside Fadim

- Fadim loads no code plugins. Adium's `.AdiumPlugin` loader is removed.
- Xtras are still installed by opening them: message styles, emoticons, sounds,
  icons and contact list themes. A message style is HTML, CSS and JavaScript, and
  its JavaScript runs in the message view, so install message styles only from
  sources you trust. A script in the page can reach native code only to log, to
  say the page has loaded, and to report where it is scrolled and where marks go.
  Topic edits come from a separate script world that the page cannot reach, and
  count only when they began with your double-click: a script in the page
  cannot set the topic. Tested by `untrusted`.
- AppleScript: Fadim can be scripted like Adium. A script set (Adium's
  `.AdiumScripts` Xtras, plus the bundled System Statistics set) runs when you
  type one of its `%_` keywords in a message, and a "Run AppleScript" event
  action runs the script you chose. Each script runs in its own
  `/usr/bin/osascript` process with your user's rights, so install script sets
  only from sources you trust. Arguments reach a script as data, never as
  source text. macOS asks before a script controls another app: the bundled
  `%_activeApp` and `%_safari` use System Events and Safari. `%_uptime` needs
  no permission and is tested by the `channel` scenario.
- The message view is a `WKWebView`: message styles and the text they show run
  in a WebContent process of their own, apart from Fadim's process. See
  [decisions.md](decisions.md).

## Data on disk

- Settings, chat logs and the contact list live in
  `~/Library/Application Support/Fadim`. The folder is reset to mode 0700 at
  each launch and log files are written 0600. Tested by the `channel` scenario.
- The log search index lives in `~/Library/Caches/Fadim/<user>`, mode 0700.
- General preferences decide how long logs are kept. The default, Forever,
  deletes nothing. With a limit, logs whose files are all older than it are
  deleted shortly after launch, once a day and when the setting changes; a log
  still being written is kept. Deleted logs cannot be recovered.
- The debug log (`~/Library/Logs/Fadim Debug`) is kept by debug builds, and by
  release builds only when the hidden `AIEnableDebugLogging` default is set. It
  contains the IRC traffic, message text included, with passwords redacted.
- Fadim never writes Adium's folder, caches, preferences, Keychain items or logs.
  It reads Adium's folder only when you choose File > Import from Adium…, and then
  copies IRC account settings (no passwords, and no connect command that sends
  one) and IRC transcripts, following no symbolic links. The `adium-import`
  scenario checks every file and folder under Adium's folder is unchanged
  afterwards. Builds before
  commit 772b257 did not get this fully right: they kept the search index in
  `~/Library/Caches/Adium/<user>`, moved any loose file in
  `~/Library/Caches/Adium` into that folder, and broadcast their start-up to
  other processes under a name Adium's helpers share. Builds before commit
  5cf6cce sent filter scripts to any running `AdiumApplescriptRunner`, Adium's
  included, and told every such helper to quit when the runner shut down.

## The app itself

- Fadim makes no network connections of its own: no updater, no analytics, no
  crash reporter, no web lookups. The only connections are to the IRC servers you
  configure and to pages you choose to open.
- `make` signs the app ad hoc: no Developer ID, no notarization and no hardened
  runtime, because the hardened runtime's library validation refuses an ad hoc
  app's own frameworks. macOS cannot tell you who built such a copy, so build it
  yourself or get it from a source you trust. `make SIGN_IDENTITY="Developer ID
  Application: …"` signs with a real identity and turns the hardened runtime on.
- The app is not sandboxed.
