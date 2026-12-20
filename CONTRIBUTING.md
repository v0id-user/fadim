# Contributing to Fadim

## Build and test

```bash
make              # build/Debug/Fadim.app
make unit-test    # engine tests, no network
make irc-test     # the app against local IRC servers; see tests/README.md
make release      # build/Release/Fadim.app, universal
```

Only the Command Line Tools are needed. Run `make clean` before measuring the
bundle: resources deleted from the repository stay in an existing build.

## Where things are

| Path | What it is |
| --- | --- |
| `Source/IRC` | The IRC engine: parsing, connection, session, formatting, links. ARC, no Adium classes. |
| `Plugins/IRC` | The IRC account, its settings view, certificate trust, the channel list |
| `Source`, `Plugins/*` | Adium's app: controllers, preferences, windows, events |
| `Frameworks/Adium` | Adium's model: accounts, chats, contacts, content, statuses |
| `Frameworks/AIUtilities` | Adium's Cocoa helpers |
| `Plugins/WebKitMessageView` | The message view and its message styles |
| `Resources` | Nibs, images, sounds, emoticons, styles, `Info.plist` |
| `build-support` | The makefiles and the scripts they call |
| `tests` | Unit tests, the UI probe and the integration tests |
| `docs` | Decisions, security, dependencies, performance |

## Code

- `build-support/app.mk` compiles `Source/IRC/*.m` and `Plugins/IRC/*.m` with ARC
  and everything else with manual reference counting, as Adium did. Match the
  memory model of the folder you are in.
- Keep Adium's look. Change a nib only if the change cannot be made in code: the
  compiled nibs cannot be rebuilt without Xcode (see `docs/dependencies.md`).
- Keep the IRC engine free of AppKit and Adium classes so it stays unit-testable.
- A comment says why, not what. No TODO placeholders and no half-built features:
  if something is not done, leave it out and say so in `PROGRESS.md`.
- Untrusted input (anything from a server or a link) is parsed strictly and
  escaped before display. Read `docs/security.md` before changing how text,
  links or certificates are handled.

## Tests

Test each behavior once, at the lowest layer that can show it: engine behavior in
`tests/unit`, what the user sees in an integration scenario. Integration tests
must run against servers on 127.0.0.1 with throwaway accounts, never a public
network or a real account, and only through the test copy of the app that
`tests/integration/run.sh` makes, never a Fadim someone uses.

A test that receives messages checks every one of them, in order, not only the
last. Do not delete or weaken a test to make it pass, retry it blindly, or shrink
its workload; find the cause. A test that cannot run says SKIP and why.

## Commits

One logical change per commit. The subject is a present-tense sentence of
50 to 72 characters that says what changed; the body says why, when that is not
obvious. Update `PROGRESS.md` when a requirement's state changes, and
`CHANGES.md` when users would notice.

## License

Fadim is GPL 2 or later, like Adium. By contributing you license your work the
same way. Keep the existing copyright and license headers.
