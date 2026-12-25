# Changes from Adium

Fadim starts from Adium 1.5.10.4 and its repository. What is different:

## Gone

- Every service but IRC: AIM, ICQ, XMPP and Google Talk, Yahoo!, MSN, Twitter,
  Facebook, MySpace, and the rest, with libpurple and GLib
- File transfers, OTR encryption, the Address Book integration and its Get Info
  pane
- The System Statistics scripts that read Adium's version and build, and the
  status message script, which used a scripting code no dictionary defines
- The browser link toolbar button. Its script took control of System Events,
  asked macOS where long-gone browsers such as Shiira and Camino were, and
  opened Adium to show its chooser. Paste the link instead.
- The Sparkle updater and its preferences, Growl, the help book, the Xtras web
  downloader and the `.AdiumPlugin` loader
- Contact authorization requests (IRC has none)
- The Invisible status: IRC cannot hide that you are online, and choosing it
  only set an away message reading "Invisible"
- Blocking and the Privacy Settings window: IRC accounts have no block list, so
  they did nothing. Block Group asked for confirmation and then blocked no one
- Idle time, sign-on time, client and server-side name in contact tooltips, which
  IRC accounts never filled in. WHOIS still shows idle time in the chat
- Menu items for updates, donations, forums and feedback, and File > Save As…,
  which nothing ever answered

## New

- A native IRC engine with IRCv3 support: tags, batches, server-time, SASL,
  account and away notifications, extended join, echo-message, MONITOR,
  chathistory, read markers, multiline messages, typing and reply tags
- Bouncer support for soju and ZNC, with history replay that shows each message
  once, in order, without alerts; missed history is fetched page by page
- SASL EXTERNAL with a client certificate chosen in the account settings
- IRCv3 STS: a server that requires TLS is reached over TLS from then on, with no
  plaintext fallback while its policy lasts
- Registration without CAP for servers that do not know it
- TLS through Network.framework; untrusted certificates stop the connection
  and can be trusted one at a time by fingerprint
- Reconnection when the network path changes
- Notifications through Notification Center
- `irc://` and `ircs://` links parsed strictly; Fadim becomes the default IRC
  app only when asked
- CTCP VERSION and TIME replies off by default
- Private permissions on the settings and logs folder and the search index
- A setting for how long logs are kept (Forever by default)
- Passwords sent to services (NickServ, ChanServ, Q and the like) are hidden in
  the chat view, the logs and the search index; PASS, OPER and AUTHENTICATE
  lines are hidden in the debug log
- File > Import from Adium…: copies IRC accounts (without passwords, disabled)
  and IRC transcripts from an Adium profile when asked, leaving Adium's files
  as they are
- Fadim's own application and dock icon, in the classic glossy style
- Filter and event AppleScripts run in `osascript`, outside the app
- Builds with `make` and the Command Line Tools, native on Apple silicon
- Unit and integration tests, including a check that mentions stay quiet
  in the chat you are reading and still notify from another tab

## Changed

- Name, bundle identifier, Application Support folder, caches, Keychain items
  and debug log folder are Fadim's own; Fadim never writes Adium's data and
  reads it only for File > Import from Adium…
- Menus, windows, alerts and every translation say Fadim
- The app keeps Adium's light appearance in dark mode
- Long runs of messages from one person stay visible (WebKit stopped drawing
  past about 500 nested messages)
- The chat follows new messages only while you are at the bottom; scrolling up
  to read is never interrupted (Renkoo's smooth scrolling stops too)
- A chat that opened in a tab behind another fills its tab when it comes
  forward; its messages and member list sat in a corner below empty space
- In the Renkoo style, a chat that got messages in a tab behind another shows
  the newest one when you come back, instead of scrolling down to it from where
  it was
- A tab you are not reading shows how many messages came in, in red once one
  mentions you. The setting for it was on, but the tab bar never drew the count
- A channel joined in the Renkoo style shows its newest line; it could stop short
  of it when the topic arrived together with the first lines
- The message view runs on WKWebView. If its web process ends, the view draws
  its messages, marks and topic again and puts you back where you were
- A chat view keeps its last 5,000 messages; older ones leave the view (the
  chat log keeps them when logging is on)
- Messages typed just before quitting are sent instead of dropped
- Saved contacts are watched with MONITOR after every connect, and each channel
  is joined once
- Channels on the same account now write to separate transcripts. Previously,
  messages from several channels could end up in the first channel's log and
  search results. Existing transcripts are unchanged.
- `/list` opens the channel list window; `/who` replies show in the chat
- Tab puts a lone matching nick in at once; the completion list opens only when
  several nicks match
- Transcript search finds logs written before the index existed and rebuilds a
  damaged index
- Chat logs reuse the timestamp formatter across messages. Half-hour offsets
  west of UTC now have a single minus sign, as in `-0330`.
- A transcript search typed a letter at a time no longer ends with no results:
  an older search, ending late, cancelled the newest one
- A transcript search shows as complete only once it has covered every
  transcript; one that started while transcripts were being indexed runs again
- Choosing a dock icon no longer writes into the application bundle, which
  broke its code signature
- A channel's member list is updated once for all the lines read from the
  server together, not once per line: 1,000 joins, parts and quits in a channel
  of 3,000 members take 0.2 to 0.4 s instead of 6 to 8 s
- AppleScript's `make` finds its target with public API instead of a private
  method
- The transcript writer uses text attributes directly. On macOS 26, converting
  them to strings again could run the system's email address parser for each line.
