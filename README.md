# Lidlight for macOS

Turn the illuminated logo on your MacBook Pro into a status light. See when a coding agent needs input, follow the beat of your music, or set a steady glow.

**Free and open source** · [Build](#build-and-run) · [User guide](docs/GUIDE.md) · [Support Nick on Ko-fi](https://ko-fi.com/nickrae)

<p align="center">
  <img src="docs/images/agents.png" width="320" alt="The Lidlight menu showing that Codex needs input while Claude Code is working">
  <img src="docs/images/settings.png" width="440" alt="Lidlight settings for connecting agents, enabling notifications and choosing the logo pattern">
</p>

[Watch the 30-second demo](https://github.com/nicholasrae/Lidlight-macOS/releases/tag/v1.4.2#demo) · The video and screenshots show simulated activity.

## Compatibility

You need an Apple silicon MacBook Pro with a [PROLED XDR display and an illuminated Apple logo](https://support.apple.com/en-us/149248). The app cannot add lighting to a Mac without that hardware.

> [!IMPORTANT]
> Lidlight uses private macOS interfaces. An OS update can change or break how the logo responds. Testing on physical hardware has been limited to one Mac. Quit other logo utilities before opening Lidlight, including other apps with the same name. If control fails, leave the recovery files in place and follow the [recovery steps](docs/GUIDE.md#brightness-and-recovery).

## Build and run

**Lidlight 1.4.2 is a source release.** You’ll need an Apple silicon Mac and a recent Xcode toolchain with Swift 6 and an SDK with Core Audio taps. The deployment target is macOS 14.4. Only the hardware listed above supports the light.

For a first install, quit other logo utilities. Open Terminal in a folder where you want to keep Lidlight and run this block. It builds the released version and opens it only if the build succeeds.

```sh
git clone --branch v1.4.2 --depth 1 https://github.com/nicholasrae/Lidlight-macOS.git &&
  cd Lidlight-macOS &&
  ./build.sh &&
  open build/Lidlight.app
```

Already downloaded the [source ZIP](https://github.com/nicholasrae/Lidlight-macOS/archive/refs/tags/v1.4.2.zip)? Unzip it, open Terminal in the extracted folder and run `./build.sh && open build/Lidlight.app`. To check the code with simulated hardware, run `./test.sh`.

The build script signs the app locally without a paid developer account. Quit the running app before upgrading. Keep the app in a stable location if you enable Open at Login. Rebuilding may prompt macOS to request audio approval again.

Click the sun in the menu bar. Choose **Settings…** or press **⌘,** with the menu open. The default global shortcut **⌃⌘B** turns the logo on or off. Change or disable it in [General](docs/images/general.png).

If a compatible Mac shows **No lit logo found**, open the lid and choose **Retry Logo Detection**. [Read about detection and recovery](docs/GUIDE.md#brightness-and-recovery).

## Five lighting modes

| Mode | What the logo does |
| --- | --- |
| Steady | Holds the brightness you choose within the room’s limits. |
| Breathe | Fades in and out over a 2–8 second cycle. |
| Battery | Dims as your battery drains. |
| Music | Responds to bass in system playback. Strobe is optional and off by default. |
| Agents | Pulses during work and signals an input request with the pattern you choose. |

**Agents** works with Claude Code, Codex, Gemini in Antigravity, and the standalone Gemini CLI. Grok Bot reports local tool activity only. The menu prioritizes requests for input over ongoing work. You can enable macOS notifications separately.

Open **Settings → Agents** to connect a provider. Connecting can edit that tool’s hook configuration. Review the [files, backups and permissions](docs/GUIDE.md#agents) first. Disconnect integrations before uninstalling.

## Privacy and control

- Lidlight runs locally without an account, ads or analytics. It never uploads audio, prompts, code or transcripts.
- Music uses system audio with your permission. It processes playback in memory and does not use the microphone.
- Notifications are optional. A notification can name the agent requesting input. The request text stays out of the alert.
- If you prefer steady lighting, turn off Music strobe and choose **Steady light** for agent requests. Reduce Motion affects the on-screen preview.
- To return brightness control to macOS, quit Lidlight and resolve any [recovery warning](docs/GUIDE.md#brightness-and-recovery) before removing the app.

## Contribute or support

[Report a bug](https://github.com/nicholasrae/Lidlight-macOS/issues), read the [contribution guide](CONTRIBUTING.md) or [report a security concern privately](SECURITY.md).

Lidlight is free. [Buy Nick a coffee on Ko-fi](https://ko-fi.com/nickrae) if you find it useful. Tips support the creator personally. Every feature is available without a donation. Ko-fi opens in your browser and handles payments.

Created by [Nick Rae](https://nickrae.net/). Distributed under the [MIT License](LICENSE). This independent project is unaffiliated with Apple or the providers listed above. Use **nicholasrae/Lidlight-macOS** to identify this project when reporting issues.
