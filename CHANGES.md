# Changes from Adium

Fadim starts from Adium 1.5.10.4 and its repository. What is different:

## Gone

- Every service but IRC: AIM, ICQ, XMPP and Google Talk, Yahoo!, MSN, Twitter,
  Facebook, MySpace, and the rest, with libpurple and GLib
- File transfers, OTR encryption, the Address Book integration and its Get Info
  pane
- The System Statistics scripts that read Adium's version and build, and the
  status message script, which used a scripting code no dictionary defines
- The Sparkle updater and its preferences, Growl, the help book, the Xtras web
  downloader and the `.AdiumPlugin` loader
- Contact authorization requests (IRC has none)
- The Invisible status: IRC cannot hide that you are online, and choosing it
  only set an away message reading "Invisible"
- Menu items for updates, donations, forums and feedback

## New

- A native IRC engine with IRCv3 support: tags, batches, server-time, SASL,
  account and away notifications, extended join, echo-message, MONITOR,
  chathistory, read markers, multiline messages, typing and reply tags
- Bouncer support for soju and ZNC, with history replay that shows each message
  once, in order, without alerts
- TLS through Network.framework; untrusted certificates stop the connection
  and can be trusted one at a time by fingerprint
- Reconnection when the network path changes
- Notifications through Notification Center
- `irc://` and `ircs://` links parsed strictly; Fadim becomes the default IRC
  app only when asked
- CTCP VERSION and TIME replies off by default
- Private permissions on the settings and logs folder and the search index
- A setting for how long logs are kept (Forever by default)
- Filter and event AppleScripts run in `osascript`, outside the app
- Builds with `make` and the Command Line Tools, native on Apple silicon
- Unit and integration tests

## Changed

- Name, bundle identifier, Application Support folder, caches, Keychain items
  and debug log folder are Fadim's own; Fadim never touches Adium's data
- Menus, windows, alerts and every translation say Fadim
- The app keeps Adium's light appearance in dark mode
- Long runs of messages from one person stay visible (WebKit stopped drawing
  past about 500 nested messages)
- The chat follows new messages only while you are at the bottom; scrolling up
  to read is never interrupted (Renkoo's smooth scrolling stops too)
- The message view runs on WKWebView. If its web process ends, the view draws
  its messages, marks and topic again and puts you back where you were
- A chat view keeps its last 5,000 messages; older ones leave the view (the
  chat log keeps them when logging is on)
- Messages typed just before quitting are sent instead of dropped
