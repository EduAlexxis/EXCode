<p align="center">
  <img src="docs/icon.png" width="128" alt="EXCode app icon">
</p>

<h1 align="center">EXCode</h1>

Xcode on your iPad or iPhone. Write an app, build it, sign it and install it, all on the device, with no Mac involved.

EXCode runs macOS inside the app using [SwiptermKit](https://github.com/swipt-automation/SwiptermKit), and Apple's own
Xcode runs inside that. It works on iOS 16 and later.

## What you can do with it

- Start a new app, library, command line tool or package, open a folder from Files, or clone from Git
- Edit with syntax highlighting, completion, live diagnostics, fix-its, project search and UI previews
- Build with Xcode, sign with your certificate, install on your device and read the logs
- Commit, branch and push, sign in to GitHub and create repositories
- Use a real macOS terminal, from the main screen or inside a project
- Bring an AI coding agent if you want one: Claude Code, Codex, Grok Build, OpenCode or Freebuff

It has layouts for iPad, iPhone and iPhone Duo. The debugger and Swift package dependencies are the newest parts,
so expect some rough edges there.

## Before you install

| You need | What for |
|---|---|
| An iPad or iPhone on iOS 16 or later | Running EXCode |
| SideStore, AltStore or a signing service | Installing the IPA. SideStore and AltStore need a computer to set them up the first time |
| A signing certificate | Starting macOS and signing your apps |
| An Apple Account | Downloading Xcode |
| Plenty of free space and Wi-Fi | Xcode needs tens of gigabytes while it installs |
| [LocalDevVPN](https://apps.apple.com/app/localdevvpn/id6755608044) | Installing the apps you build onto your device |
| A pairing file, before iOS 27 | The same. Make it on a computer with [idevice_pair](https://github.com/jkcoxson/idevice_pair) |

## Install

### 1. Install the IPA

Download `EXCode.ipa` from [Releases](https://github.com/EduAlexxis/EXCode/releases) and install it with whichever you use:

- **[SideStore](https://sidestore.io) or [AltStore](https://altstore.io):** set it up by following its own guide, then add
  `EXCode.ipa` from Files.
- **A signing service:** upload the IPA and install what it gives you back.

### 2. Let iOS run it

- Turn on **Developer Mode** in Settings › Privacy & Security, then restart when asked. It appears there once you have
  sideloaded an app.
- If iOS says the developer isn't trusted, trust it in Settings › General › VPN & Device Management.

### 3. Set up EXCode

The first time you open it, EXCode downloads macOS (41 MB) and walks you through three things. You can skip any of them
and come back later in Settings. Only building, running and the terminal need them.

1. **Certificate.** This is what macOS starts with. Pick one:
   - **From SideStore**, if you have it.
   - **From Files**, if you have a `.p12` file and its password, such as one from a signing service.
   - **From Mac**, if you have a Mac with Remote Login turned on. EXCode signs in once to copy the certificate.
2. **Xcode.** Sign in with your Apple Account and download it in the app, or import a `.xip` you already have. Stay on
   Wi-Fi and give it time.
3. **Pairing.** This lets EXCode install the apps you build. Connect LocalDevVPN first, then:
   - **iOS 27 and later:** open Settings › Privacy & Security › Developer Mode, tap **Pair with EXCode** and enter the
     PIN EXCode shows you.
   - **Earlier versions:** import the pairing file you made on a computer.

## iOS versions

| | Pairing | UI preview |
|---|---|---|
| iOS 27 and later | On the device, with a PIN | Runs in its own process |
| iOS 26 | Pairing file from a computer | Runs in its own process |
| iOS 16 to 18 | Pairing file from a computer | Runs inside EXCode |

If you installed the IPA, previews run inside EXCode on every version, so a view that crashes can close the app.
Builds from source run them in their own process on iOS 26 and later.

The pairing file can be an RPPairing file or, on older versions, a classic one. With a classic file your apps still
install, but EXCode can't open them for you.

## Memory

Compiling takes a lot of memory. Apple has two permissions that give an app more of it, *Increased Memory Limit* and
*Extended Virtual Addressing*, and how you sign EXCode decides whether you get them. Setup tells you which you have.

| | Full memory | Standard memory |
|---|---|---|
| You get it with | A paid developer account, or a certificate that includes both permissions | Any other signing |
| Memory per process | About 12 GB | About 4 GB |
| Building apps | Yes | Yes, but very large projects can run out of memory |

Those numbers are from a 12 GB iPad Pro. Devices with less memory get less. If you use the AI agents, Claude Code needs
full memory.

### Getting full memory on a paid account

Sideloading tools usually leave the permissions off. In your Apple Developer account, turn on *Increased Memory Limit*
and *Extended Virtual Addressing* for both of EXCode's app IDs (the app and the one ending in `darwin-worker`), then
re-sign or reinstall EXCode. Do both IDs, or macOS stays limited even if setup says Full memory.

### On a free account

[GetMoreRam](https://github.com/NightVibes33/GetMoreRam) and [iRAM+](https://github.com/NexSideloading/iRAM-Plus) can
reportedly add *Increased Memory Limit* to a free account. Turn it on for both of EXCode's app IDs (the app and its
macOS worker), then reinstall. It helps most on devices with less memory. You'll still be on standard memory, because
*Extended Virtual Addressing* is only for paid accounts.

Those tools aren't mine and they ask for your Apple Account, so use them at your own risk.

### iCloud

The EXCode folder in iCloud Drive needs a paid account. Without it you can still open or save projects in any folder
from Files, iCloud Drive included.

I build and test EXCode with a paid developer account.

## Roadmap

### Done

- [x] macOS and Apple's Xcode running inside the app
- [x] Build, sign and install on the device
- [x] Editor with autocompletion, live diagnostics, fix-its and project search
- [x] UI previews
- [x] Debugger and Swift package dependencies
- [x] Git and GitHub
- [x] A macOS terminal, and AI coding agents
- [x] Downloading Xcode inside the app
- [x] Layouts for iPad, iPhone and iPhone Duo
- [x] iOS 16 and later

### Planned

- [ ] Make the debugger and Swift package dependencies more solid
- [ ] Run previews in their own process for IPA installs, so a crashing view can't close the app
- [ ] Use less memory, so larger projects build on standard memory
- [ ] Clearer messages when something needs a paid account

Plans can change. Ideas and bug reports are welcome in [Issues](https://github.com/EduAlexxis/EXCode/issues).

## Building from source

You only need this if you want to change the code.

You'll need a Mac with Xcode 27.2 or later, [XcodeGen](https://github.com/yonaskolb/XcodeGen) and
[Rust](https://rustup.rs). Two libraries EXCode depends on aren't in the repository, so create them first:

```sh
sh ThirdParty/idevice/build.sh        # installs apps on the device (takes a few minutes)
sh ThirdParty/SwiptermKit/build.sh    # runs macOS inside the app
```

Then, with your Apple Account signed in to Xcode:

```sh
sh scripts/setup.sh      # finds your team and generates the project
open EXCode.xcodeproj
```

`EXCode.xcodeproj` is kept in the repository too, made from `project.yml`. If you can't run XcodeGen (for example
when you build inside EXCode), write `Local.xcconfig` by hand with `DEVELOPMENT_TEAM = YOURTEAMID` and open
`EXCode.xcodeproj` directly.

Run it on a real device; the Simulator can't run macOS. Your app ID is made from your team (`com.TEAMID.EXCode`). To
use a different one, add `APP_ID = com.yourname.EXCode` to `Local.xcconfig`.

To make an IPA to share:

```sh
sh scripts/package-ipa.sh    # build/EXCode.ipa, unsigned
```

The IPA doesn't include the macOS system. The app downloads it from SwiptermKit's releases on first launch.

## Support

If EXCode is useful to you, you can [buy me a coffee](https://buymeacoffee.com/edualexxis).

## License

EXCode is free software under the [GNU General Public License, version 3 or later](LICENSE).

It includes code from [Swipterm](https://github.com/swipt-automation/Swipterm) and uses SwiptermKit, both Copyright (C)
2026 nekohasekai, GPLv3 or later with an added term: no derivative work may use their name or imply association
without consent. EXCode is not affiliated with or endorsed by Swipterm. What was changed is listed in
[NOTICE.md](ThirdParty/SwiptermKit/NOTICE.md). `ThirdParty/idevice` is MIT licensed. Other credits are in the app,
under Settings › About.

Xcode and Apple's SDKs are not included; you download them from Apple under Apple's agreements.
