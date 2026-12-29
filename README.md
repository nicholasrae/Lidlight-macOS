# Lidlight for macOS

<img src="docs/images/icon.png" width="100" align="right" alt="Lidlight app icon with a glowing sun on a silver laptop lid">

**Give your MacBook logo a purpose.** Step away while Codex works. When it asks permission, the Apple logo can flash in pairs to call you back.

**For [MacBook Pro with PROLED XDR](#compatibility).** You’ll need a view of the back of the open lid to see the signal.

**Free and open source** · [Build with Xcode](#build-and-run) · [User guide](docs/GUIDE.md) · [Optional tips](https://ko-fi.com/nickrae)

[Watch the 30-second tour](https://github.com/nicholasrae/Lidlight-macOS/releases/tag/v1.4.4#demo) · Simulated lighting and agent activity using the 1.4.1 interface.

- **[Agents](#see-a-codex-request)** pulses while Codex works and signals when it needs permission.
- **Music** follows the bass in your Mac’s playback. Strobe is off by default.
- **Battery** dims the logo as your battery drains. Check the menu for the percentage.

Prefer a steady glow, a gentle fade or darkness? Choose **Steady**, **Breathe** or the on/off switch. No agent connection or audio access required.

## Compatibility

You need an Apple silicon MacBook Pro with a [PROLED XDR display and an illuminated Apple logo](https://support.apple.com/en-us/149248). Lidlight uses **private macOS interfaces** that can break after an update. Physical testing has been limited to one Mac.

> [!IMPORTANT]
> Quit other logo utilities, including similarly named apps, before opening Lidlight. If control fails, leave the recovery files in place and follow the [recovery steps](docs/GUIDE.md#brightness-and-recovery).

## Build and run

[**Lidlight 1.4.4**](https://github.com/nicholasrae/Lidlight-macOS/releases/tag/v1.4.4) is a source release with no prebuilt installer. Use a recent Xcode toolchain with Swift 6 and an SDK with Core Audio taps. The build targets macOS 14.4 or later on Apple silicon.

In Terminal, choose a folder for the project. These commands build and open the release.

```sh
git clone --branch v1.4.4 --depth 1 https://github.com/nicholasrae/Lidlight-macOS.git &&
  cd Lidlight-macOS &&
  ./build.sh &&
  open build/Lidlight.app
```

Already have the [1.4.4 source ZIP](https://github.com/nicholasrae/Lidlight-macOS/archive/refs/tags/v1.4.4.zip)? Unzip it and run `./build.sh && open build/Lidlight.app` in the extracted folder. The script signs your copy locally without a paid developer account.

**First check.** Click the menu bar sun, choose **Steady** and check the lid. **⌃⌘B** toggles the light by default. Change it in [Settings → General](docs/images/general.png). If you see **No lit logo found**, open the lid, wake the display and choose **Retry Logo Detection**.

**Upgrading?** Quit Lidlight before rebuilding. Keep the app in a stable location for Open at Login. If Music shows a playback explanation, review it and choose **Start Music**. macOS may ask for audio approval again.

## See a Codex request

1. Open Lidlight’s menu and choose **Settings… → Agents**. Connecting Codex adds six local hooks and can edit your existing configuration. [Review the files, backups and disconnect steps](docs/GUIDE.md#agents) before connecting.
2. Choose **Connect** beside Codex. In Codex, [review the hooks](https://learn.chatgpt.com/docs/hooks#review-and-trust-hooks) in **Settings → Hooks** or use `/hooks` in the CLI. Start a fresh local session.
3. Choose **Agents** in Lidlight with the logo on. Run a local task and check the Codex row. Review any permission request in Codex. Lidlight cannot grant permission.

By default, a permission request holds the logo bright. It flashes in pairs once the keyboard and pointer have been idle for 15 seconds and the request is at least two seconds old. Display sleep pauses all effects. A brightness limit at or below the room minimum leaves no range for flashes.

The menu names the agent driving the light. Input requests take priority over work. Claude Code, Gemini in Antigravity and standalone Gemini CLI support different events. Grok Bot shows local tool activity only. [Compare provider support](docs/GUIDE.md#agents).

<p align="center">
  <img src="docs/images/agents.png" width="320" alt="Lidlight prioritizes a Codex input request while Claude Code is working">
  <img src="docs/images/settings.png" width="440" alt="Agents settings for connections, notifications, logo pattern and delay">
</p>

*Lidlight 1.4.3 with simulated lighting and agent activity.*

## Privacy and control

- Lidlight runs locally without an account, ads or analytics. Agent hooks save status without prompts, code, transcripts or tool results.
- [Music](docs/GUIDE.md#music) needs System Audio Recording permission. It processes playback in memory, uses no microphone and never saves or sends audio.
- Optional macOS notifications can name the provider. Request text stays private.
- Reduce Motion affects the on-screen preview only. For a steady light during requests, choose **Settings → Agents → Logo pattern → Steady light**.

## Restore macOS control or uninstall

1. If uninstalling, disconnect each provider in **Settings → Agents**, check its configuration and start fresh sessions. Disable Open at Login in General. Turning off the light alone leaves connections installed.
2. Choose **Quit Lidlight**. If the logo is off, choose **Turn It Back On** (⌘T) for normal lighting. Return keeps it off. Escape cancels.
3. If restoration fails, choose **Stay Open**, preserve the recovery files and [follow the recovery guide](docs/GUIDE.md#brightness-and-recovery). Once normal behavior returns, you can [remove the app](docs/GUIDE.md#uninstall). Other apps may share the support folder.

## Can you try it on another Mac?

[Try three quick checks](CONTRIBUTING.md#try-lidlight-on-another-mac). [Tell us](https://github.com/nicholasrae/Lidlight-macOS/issues/new) where you got stuck, whether you saw the light from your usual spot and which mode you chose again, if any. Include the general Mac model, macOS version and Lidlight version. Omit serial numbers, paths, account details and agent content.

## Contribute or support

[Report a bug](https://github.com/nicholasrae/Lidlight-macOS/issues) · [Contribute and run simulated tests](CONTRIBUTING.md#check-a-change) · [Report a security concern privately](SECURITY.md)

[Buy Nick a coffee on Ko-fi](https://ko-fi.com/nickrae) if you find Lidlight useful. Tips support the creator personally. Ko-fi opens in your browser and handles payments. Every feature is free.

Created by [Nick Rae](https://nickrae.net/) · [MIT license](LICENSE). This independent project is unaffiliated with Apple or the providers listed above. Use **nicholasrae/Lidlight-macOS** to identify this project when reporting issues.
