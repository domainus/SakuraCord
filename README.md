<div align="center">
  <img src="docs/media/header.svg" width="1200" alt="SakuraCord iOS">

  <h1>SakuraCord for iPhone and iPad</h1>

  <p>A fast, native Discord client. No web view, and made for touch.</p>

  <p>
    <a href="https://github.com/domainus/sakuracord-ios/releases/latest"><picture><source media="(prefers-color-scheme: dark)" srcset="https://shieldcn.dev/github/release/domainus/sakuracord-ios.svg?label=Release&amp;mode=dark&amp;size=sm"><img alt="Latest release" src="https://shieldcn.dev/github/release/domainus/sakuracord-ios.svg?label=Release&amp;mode=light&amp;size=sm"></picture></a>
    <a href="#install"><picture><source media="(prefers-color-scheme: dark)" srcset="https://shieldcn.dev/badge/iOS_%26_iPadOS-27-D9578B.svg?logo=apple&amp;logoColor=white&amp;mode=dark&amp;size=sm"><img alt="Needs iOS or iPadOS 27" src="https://shieldcn.dev/badge/iOS_%26_iPadOS-27-D9578B.svg?logo=apple&amp;logoColor=white&amp;mode=light&amp;size=sm"></picture></a>
    <a href="LICENSE"><picture><source media="(prefers-color-scheme: dark)" srcset="https://shieldcn.dev/badge/License-GPL--3.0-18181B.svg?mode=dark&amp;size=sm"><img alt="GPL-3.0 license" src="https://shieldcn.dev/badge/License-GPL--3.0-18181B.svg?mode=light&amp;size=sm"></picture></a>
  </p>

  <p>
    <a href="https://domainus.github.io/sakuracord-ios/"><strong>Install</strong></a>
    ·
    <a href="#whats-new">What’s new</a>
    ·
    <a href="#build-it-yourself">Build it yourself</a>
    ·
    <a href="https://github.com/domainus/sakuracord-ios/issues">Report a problem</a>
  </p>

  <br>

  <img src="docs/media/iphone-conversation.webp" width="30%" alt="A channel on iPhone">
  &nbsp;
  <img src="docs/media/iphone-channels.webp" width="30%" alt="Servers and channels on iPhone">
  &nbsp;
  <img src="docs/media/iphone-widget.webp" width="30%" alt="The Mentions widget on the Home Screen">
</div>

<br>

> [!NOTE]
> **This is an unofficial port of [SakuraCord](https://github.com/SakuraCordApp/SakuraCord), the native Mac client.**
> The SakuraCord team and Discord don't make or support it. Please report problems
> [here](https://github.com/domainus/sakuracord-ios/issues), not to them. Discord doesn't
> support third-party clients, so use it at your own risk.

## Install

**[Open the install page](https://domainus.github.io/sakuracord-ios/)** on your iPhone or
iPad and tap AltStore, SideStore, Feather or FlareStore. To add the source by hand, use:

```
https://domainus.github.io/sakuracord-ios/apps.json
```

- New versions then show up in your store by themselves.
- Keep the app extensions when asked. They add screen sharing, the widget and sharing from other apps.
- The app uses four App IDs. Free Apple accounts have a limit on these.

> [!IMPORTANT]
> This repository was called `SakuraCord` before. If you added the source at its old
> address, add the new one above, because the old one no longer updates.

## What’s new

### Share from any app

<img align="right" src="docs/media/share.webp" width="250" alt="Clip: a shared photo is sent to a channel">

Send a photo, link or file from another app to a channel or direct message. It lands in
the message box first, so you can still add to it.

**Also new in 0.2.0**

- **Notifications while the app is closed.** iOS decides when the app may check, so they can arrive late.
- **A Mentions widget** for the Home Screen and Lock Screen.
- **Siri and Shortcuts** open a conversation or your Inbox.
- **Private notifications** only say that a message arrived.

[Watch as a video](docs/media/share.mp4) · [All releases](https://github.com/domainus/sakuracord-ios/releases)

<br clear="right">

### Gestures that feel right

<img align="left" src="docs/media/gestures.webp" width="250" alt="Clip: swiping between the sidebar, a conversation and the member list, then replying">

| Swipe | On iPhone |
| --- | --- |
| Right | Go back, or open the sidebar |
| Left from the right edge | Show the member list |
| Left on a message | Reply |
| Down on the conversation | Put the keyboard away |
| Sideways on a photo | Next photo |
| Down on a photo | Close it |

On iPad, swipe left on a message to reply, and right on your own message to edit it.

[Watch as a video](docs/media/gestures.mp4)

<br clear="left">

### Room to spread out on iPad

<img src="docs/media/ipad-tour.webp" alt="Clip: switching channels, then opening members and the Inbox on iPad">

Servers, channels, the conversation and its members sit side by side. In a narrow window
they become one column at a time, as on iPhone. [Watch as a video](docs/media/ipad-tour.mp4)

### Your account, your privacy

<div align="center">
  <img src="docs/media/iphone-profile.webp" width="30%" alt="Profile card with Scan QR Code">
  &nbsp;
  <img src="docs/media/iphone-privacy.webp" width="30%" alt="Privacy settings with App Lock">
  &nbsp;
  <img src="docs/media/iphone-settings.webp" width="30%" alt="Settings, with Scan QR Code">
</div>

<br>

- **Scan QR Code** logs you in on a computer from Discord's login page.
- **App Lock** needs Face ID, Touch ID or your passcode. It also hides names in the widget and in Shortcuts.
- **Passkeys** work for signing in, if Discord's own app is on the same device.
- **Clean links** lose their tracking before you send them.

## Made for iPhone and iPad

<table>
  <tr>
    <td width="50%" valign="top">
      <h3>📱 Fits your hand</h3>
      An iPhone header with your unread count, and sheets and settings that fit in portrait.
    </td>
    <td width="50%" valign="top">
      <h3>⚡ Quick to return</h3>
      Reconnects as soon as you come back or the network changes. Scrolls at up to 120 Hz.
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <h3>🎙️ Voice and video</h3>
      Server voice, direct calls, video and screen sharing.
    </td>
    <td width="50%" valign="top">
      <h3>✨ Catch Me Up</h3>
      A summary of what you missed, made on your device. Needs Apple Intelligence.
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <h3>🖼️ Photos and files</h3>
      Save to Photos or Files, and watch videos full screen.
    </td>
    <td width="50%" valign="top">
      <h3>💬 All of Discord's content</h3>
      Threads, forums, embeds, stickers, GIFs, custom emoji and slash commands.
    </td>
  </tr>
</table>

App updates come from your store. Plugins only work in the Mac app.

## Build it yourself

You need Xcode 27 and [XcodeGen](https://github.com/yonaskolb/XcodeGen)
(`brew install xcodegen`):

```sh
git clone https://github.com/domainus/sakuracord-ios.git
cd sakuracord-ios
iPad/build-xcode.sh simulator

# With your own signing team and an app identifier it can register:
iPad/build-xcode.sh device DEVELOPMENT_TEAM=ABCDE12345 SAKURACORD_BUNDLE_ID=com.example.sakuracord
```

The app compiles the Mac app's own sources, on a UIKit version of the AppKit parts they use.
See [iPhone and iPad app](docs/DEVELOPMENT.md#iphone-and-ipad-app) for how it fits together.

| Path | What it holds |
| --- | --- |
| [`iPad/`](iPad) | The iPhone and iPad app, its extensions, the install page and release tools |
| [`App/`](App) | The Mac app's sources, which the port compiles |
| [`Packages/`](Packages) | Discord protocol, storage, message rendering and media |
| [`docs/`](docs/README.md) | Development, architecture and testing guides |

## Looking for the Mac app?

Get it from [SakuraCordApp/SakuraCord](https://github.com/SakuraCordApp/SakuraCord), where it
is made. If you like this port, please support that project too.

## Credits

- [SakuraCord](https://github.com/SakuraCordApp/SakuraCord), the app itself.
- [woofbrush/SakuraCord-iPad](https://github.com/woofbrush/SakuraCord-iPad), the iPad port that wrote the UIKit layer.

Like both, this port is licensed under the [GPL-3.0](LICENSE). The people and messages in
the pictures are made up.

<div align="center">
  <br>
  <sub>Made with Swift, SwiftUI, and a little sakura pink.</sub>
</div>
