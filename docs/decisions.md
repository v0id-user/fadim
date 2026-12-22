# Decisions

Why Fadim is built the way it is. Each entry says what was chosen, what it replaced,
and what it costs.

## A native IRC engine instead of libpurple

Adium reached every service through libpurple, a C library built on GLib with its
own plugin system and event loop glue. For an IRC-only app that meant shipping
GLib, libpurple and every service's build machinery to use one protocol plugin,
and writing the IRCv3 features (tags, batches, server-time, chathistory, read
markers, multiline) in C inside that plugin model.

Fadim has its own engine in `Source/IRC` (about 3,400 lines, and 3,000 more for
the account, its settings and certificate trust in `Plugins/IRC`): `FDIRCMessage` parses and writes lines, `FDIRCConnection` runs
the socket, `FDIRCSession` runs the protocol, and `FDIRCFormatting` converts IRC
formatting codes. It is ARC Objective-C, independent of Adium's classes, and unit
tested without a network. `ESIRCAccount` adapts it to Adium's account, chat and
contact model, so the rest of the interface works as it did. Removing libpurple
and the other services deleted about 795,000 lines.

Cost: the engine is new code. Anything libpurple's IRC plugin handled that the
engine does not (DCC file transfers and direct chats, for one) is gone.

## Network.framework for sockets and TLS

`FDIRCConnection` uses Network.framework: TLS 1.2 or later with the system's trust
evaluation, and viability events for the network path. When the path
drops (Wi-Fi off, VPN change) the connection is closed after a short grace period
so the account reconnects on whatever path exists, instead of waiting minutes for
TCP to time out. Sleep and wake still go through Adium's connectivity plugin,
which disconnects before sleep and reconnects after wake. The `reconnect`
scenario drives both the way the system does: it posts the sleep and wake
notifications, reports the server's host unreachable and back, and tells the
connection its path went away and came back, as Network.framework would. The Mac
does not really sleep and its network does not change during the test, which runs
on a machine whose network it must not disturb; a real sleep, Wi-Fi or VPN change
has not been tested.

## Untrusted certificates stop the connection

A certificate the system rejects ends the connection before anything is sent, and
the user sees the certificate and chooses. Trusting it pins its SHA-256
fingerprint to that account only. There is no "always accept" setting and no
silent fallback to plain text.

## The message view is a WKWebView

`FDMessageWebView` (`Plugins/WebKitMessageView`) draws Adium's template and message
styles in a WebContent process of its own, apart from Fadim's. The legacy
`WebView` ran them inside Fadim and is deprecated.

- Files reach the page through a `fadim-file:` URL scheme
  (`FDMessageViewResources`). It serves only the app bundle, Fadim's Application
  Support and Caches folders, and images in the temporary folder, after resolving
  symlinks. Each page is served once, with a Content-Security-Policy that allows
  `fadim-file:` and `data:` and nothing on the network.
- The controller cannot touch the DOM from Objective-C, so every change (a new
  message, the topic, a mark, the focus line) is a script. Scripts queue in order
  and run in one batch per turn of the run loop, once the page is ready.
- Message styles keep `window.client` (`debugLog`, `zoomImage`). `document.body`
  reports the page's scroll position and height, as WebKit did when the styles
  were written; Renkoo and minimal_mod read them to scroll.
- Topic edits and the image under a context menu come from a script world of
  Fadim's own, which page scripts cannot reach. An edit counts only when it began
  with a trusted double-click, so a script in the page cannot send TOPIC. A topic
  edited to the text it already had sends nothing, since the server announces
  every TOPIC to the channel.
- Mention and focus marks are drawn in a view over the scroller's edge, from
  positions the page reports. Each mark is a comment at the start of the
  message it marks, so it stays on that message when the view is resized and
  lines wrap again, and leaves with it.
- The view keeps the messages it shows, up to its scrollback limit (5,000 by
  default). If the WebContent process exits, the view loads its template again
  and draws them again: same order, groups, focus classes, marks, topic and
  style, and a reader who had scrolled up goes back to the same place.
  Messages that arrive meanwhile follow them. This needs no chat log, so it
  works with logging off.
- Past the limit, the oldest messages leave the page in whole groups, a tenth
  of the limit at a time, so the WebContent process stops growing with the
  conversation. A reader scrolled up keeps the same messages in view. The
  limit is the `Scrollback Limit` preference in the message display group;
  0 keeps every message. It has no control in the preferences window yet,
  because the compiled nibs cannot be changed without Xcode.

The `styles` scenario checks all seven bundled styles and saves a snapshot of
each. On the last build with the legacy view, five of them (Mockie, Renkoo,
Stockholm, minimal_mod, yMous) drew without their stylesheets; Smooth Operator
and Gone Dark drew the same in both.

## Built with make and the Command Line Tools

The Xcode project and Adium's dependency scripts are gone. `make` builds four
frameworks and the app with clang from the Command Line Tools, signs ad hoc, and
needs no Xcode, no `xcodebuild` and no `ibtool`. Because `.xib` files cannot be
compiled without Xcode, the compiled nibs from the Adium 1.5.10.4 release are
committed (see [dependencies.md](dependencies.md)), and anything that has to
differ from them is done in code.

Adium's code keeps manual reference counting; files written for Fadim use ARC.
Both build in one target; `build-support/app.mk` picks the flags per file.

## Adium's look, unchanged

Fadim keeps Adium's nibs, toolbar art, tab bar, member list, message styles,
sounds and emoticons. The app opts out of dark mode
(`NSRequiresAquaSystemAppearance`), because those resources are drawn for the
light appearance and the system recolored only some views, leaving a dark chat
next to a light member list. Dark message styles still work as Xtras.

## A separate identity

Fadim uses its own bundle identifier (`io.github.v0id-user.fadim`), Application
Support folder, preferences, Keychain protocol code (`FdIM`), debug log folder and
URL scheme registration, so installing it can never change an Adium setup.

File > Import from Adium… is the one place Fadim reads Adium's folder, and only
when chosen. It says what it found and copies what the user ticks: IRC accounts
with their server, port, TLS, user name, real name, encoding, quit message, CTCP
answers and connect commands, and IRC transcripts. It takes no passwords (Fadim
asks for each when its account connects), no contacts, groups or other
preferences, and no connect command that sends a password (`/msg NickServ
IDENTIFY …`, `/quote PASS …` and the like). Imported accounts start disabled. A
transcript or account Fadim already has is left as it is, so importing twice adds
nothing. Adium's files are opened for reading only; the `adium-import` scenario
checks that every file and folder under Adium's folder is unchanged afterwards.

## Fadim's own icon

The application and dock icon is Fadim's own drawing: a pearl speech bubble with
an Aqua gel "#", in the glossy style of Mac OS X 10.4 to 10.6. It is drawn in code
(`build-support/fadim-icon.m`) at every size from 16 to 1024 pixels, so the small
sizes are drawn for their size rather than scaled down; `make icon` writes
`Resources/Fadim.icns`, the dock icon pack `Resources/Dock Icons/Fadim.AdiumIcon`
and the icon images the About box shows. Drawing it in code keeps it reproducible with the
Command Line Tools and keeps it under the same license as the rest of Fadim.
Adium's other dock icon packs stay available in Appearance preferences with their
authors' credits.

Adium wrote the chosen dock icon into its own application bundle as a custom
Finder icon. That breaks the bundle's code signature and needs a writable
bundle, so Fadim leaves its bundle alone: Finder always shows Fadim's icon, and
the dock icon choice changes the Dock and alerts only.

From macOS 26, Finder and the Dock (while the app is not running) put an icon
that is not a full square on a grey plate. Avoiding that takes an icon made with
Icon Composer and compiled by `actool`, which come with Xcode only; Fadim builds
with the Command Line Tools, so the plate stays. While Fadim runs, its Dock tile
is drawn by Fadim and has no plate.

The About box and README say that Fadim is built on Adium and not affiliated
with it.

## Notifications through Notification Center

Adium's events system stays: events (message received, mention, contact online,
error) trigger actions (sound, dock bounce, notification). Growl was the
notification action and is gone. "Display a notification" is now a
`UNUserNotificationCenter` action (`Source/FDNotificationsPlugin.m`). Permission is
asked for when the first notification is due, not at launch.

## No code plugins, no updater

Adium loaded native `.AdiumPlugin` bundles from Application Support, which ran any
code placed there with Fadim's privileges; and Adium plugins built for libpurple
would crash Fadim anyway. The loader is removed. Xtras that are data (styles,
sounds, emoticons, icons) still install by opening them.

Sparkle and its update feed are removed. Fadim does not check for updates;
releases are published on the repository.

## Left out on purpose

- **DCC (file transfers and direct chats).** A DCC connection goes straight
  between two computers, so it gives the other person your IP address, needs a
  port open to the internet for anything you receive, and carries files and text
  with no encryption or authentication. Fadim says in the chat that someone
  offered a DCC connection and ignores it (unit test `dccOffersAreRefused`); a link
  to a file host does the same job without those risks. Adium's file transfer
  window and menu items are gone with it.
- **OTR encryption.** Adium's OTR needed libotr and libgcrypt, two more C libraries
  to build and keep patched, and protected one-to-one chats only. TLS to the
  server protects every chat on the way to the server; end-to-end encryption
  is left to tools made for it.
- **Every other service.** Fadim is an IRC client; see the first section.
- **Code plugins, the updater, Growl and the Xtras downloader.** See above; Growl
  is replaced by Notification Center. The Xtras downloader fetched from Adium's
  website, which Fadim does not depend on; Xtras still install by opening them.
- **The help book.** It described Adium's services and settings, most of which are
  gone; README and the documents in `docs/` take its place.
- **Address Book integration.** It read the user's Contacts to show their names
  and pictures for chat accounts, and needs the Contacts permission. Fadim keeps
  away from personal data it does not need.
- **The Invisible status and contact authorization requests.** IRC has neither:
  Invisible only set an away message reading "Invisible".
- **Blocking and Privacy Settings.** They edited a list the service keeps, and
  Fadim's IRC accounts have none.
- **An STS preload list.** Fadim learns STS policies from servers; it ships none,
  so it makes no promise about servers it has never connected to.

## Flood limit

Outgoing lines go through a token bucket of 5 lines, refilled at one line every
half second. Common server limits allow about that rate. QUIT and PONG bypass the
queue; lines still queued when the user quits are sent before the QUIT.
