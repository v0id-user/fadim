# Dependencies and where they come from

Fadim links only Apple's system frameworks at run time. Everything else it needs is
in this repository and built from source by `make`, except the compiled interface
files listed below.

## System frameworks

Cocoa, WebKit, Carbon, Security, SecurityInterface, SystemConfiguration, IOKit,
QuartzCore, Quartz, ExceptionHandling, CoreAudio, AVFoundation, Network and
UserNotifications, from the macOS SDK. The list is `APP_SYSTEM_FRAMEWORKS` in
`build-support/app.mk`.

## Code in this repository

| Path | Origin | License |
| --- | --- | --- |
| `Source`, `Plugins`, `Frameworks/Adium` | [Adium](https://github.com/adium/adium), with Fadim's changes | GPL 2 or later (`License.txt`) |
| `Frameworks/AIUtilities` | Adium | GPL 2 or later |
| `Frameworks/AutoHyperlinks` | Adium's AutoHyperlinks framework | BSD-style (`Frameworks/AutoHyperlinks/License.txt`) |
| `Frameworks/MMTabBarView` | [adium/MMTabBarView](https://github.com/adium/MMTabBarView) at `b884539385da35dfed856c3a782aa1bb6484f621`; asset catalog images flattened into `Resources/` | BSD-style (`Frameworks/MMTabBarView/LICENSE.md`) |
| `Source/IRC`, `Plugins/IRC/FD*`, `Source/FD*`, `tests/` | Written for Fadim | GPL 2 or later |

`AHLinkLexer.l` is turned into C by `flex` from the Command Line Tools at build time.

## Compiled interface files

Interface Builder sources (`.xib`) cannot be compiled without Xcode's `ibtool`, so
these compiled nibs were taken from the Adium 1.5.10.4 release disk image, which
was built from the `.xib` files in this repository:

- `Resources/MainMenu.nib`, `AboutBox.nib`, `ContactListWindow.nib`,
  `ContactListChangeUserPictureMenu.nib`, `DockIconSelectionSheet.nib`
- `Plugins/DualWindowInterface/MessageView.nib`, `MessageWindow.nib`

Fadim has changed some of them since:

- `MessageWindow.nib` uses MMTabBarView in place of the old PSMTabBarControl.
- `AboutBox.nib` has Fadim's name and copyright line.

Strings and menu items that differ from these nibs are set in code
(`AIMenuController`, `LNAboutBoxController`), so a rebuilt nib loses nothing.

## Artwork, sounds and Xtras

Icons, toolbar art, sounds, emoticons, message styles, contact list layouts and
themes come from Adium, under its license, as does the About box's background.
The application icon, the Fadim dock icon pack and the icon in the About box are
Fadim's own, drawn in code by `build-support/fadim-icon.m` (`make icon`); Adium's
dock icon packs stay with their authors' credits.

## Removed from Adium

libpurple and GLib with every non-IRC service, Sparkle (updates), Growl, OTR,
FriBidi (replaced by `AIBidiAdditions`), LMX (replaced by `AILogTextContent`),
ShortcutRecorder (replaced by `AIHotKeyRecorderField`), PSMTabBarControl
(replaced by MMTabBarView), the Xcode project and the dependency build scripts.

## Test tools

Not needed to build or run Fadim; only `make irc-test` uses them:

- [ergo](https://github.com/ergochat/ergo) 2.19.1 and
  [soju](https://codeberg.org/emersion/soju) 0.11.1, built with Go
- [ZNC](https://znc.in) 1.10.3, built from its release tarball, checked against
  its SHA-256, by `tests/integration/build-znc.sh` into
  `~/.cache/fadim-test-tools`; it needs cmake, or uv to run cmake from PyPI
- `openssl`, which macOS includes, to make the throwaway client certificate
- [uv](https://docs.astral.sh/uv/), which installs PyYAML 6 for the test script
  from its inline metadata
