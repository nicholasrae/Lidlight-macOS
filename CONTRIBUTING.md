# Contributing to Lidlight

For a reproducible bug report, include the app version, macOS version, general Mac model, mode, expected behavior and steps to reproduce. Describe whether the logo was on and whether Low Power Mode was active. Remove any private information before posting. For security issues, use the [private reporting process](SECURITY.md).

## Check a change

Run these commands from the repository root on an Apple silicon Mac with Swift 6 and the macOS SDK.

```sh
./test.sh
./build.sh
```

To render the menu and Settings in both appearances from a graphical session, use this command.

```sh
LIDLIGHT_RENDER_DIR="$PWD/build/previews" ./test.sh
```

The tests use simulated hardware, audio sources, agent settings and notification services. They should never change real logo settings, capture system audio or install agent hooks. Keep new fixtures synthetic. Include regression tests for recovery, permission handling or configuration changes whenever they apply.

## Try Lidlight on another Mac

If you have a [compatible Mac](README.md#compatibility), quit other logo utilities and notice how the logo responds to room lighting. Try the [first install](README.md#build-and-run) without help. Note the first step that was unclear or stopped you, including any trouble getting Xcode or building the app. No agent connection or audio permission is needed for these three checks.

1. Try Steady and compare the physical logo with the menu status. Put the display to sleep and wake it. Note whether lighting resumes on its own. If the menu shows **No lit logo found**, choose **Retry Logo Detection**. For a control error, use **Retry Logo Control**.
2. With macOS keyboard navigation enabled, use Tab and Shift-Tab in the menu and all four Settings tabs. If you use VoiceOver, listen for the selected mode, brightness percentage, cap and button labels.
3. Turn the logo off, choose Quit and press Escape. Confirm the logo stays off and the app stays open. Then quit with **Turn It Back On**. Check whether the logo responds to room lighting as it did before launch. If a warning appears, stop and [keep the recovery files](docs/GUIDE.md#brightness-and-recovery).

**Optional for Codex users.** If you already want to [connect Codex](README.md#see-a-codex-request), use it from your usual workspace with your regular alerts. When a real permission request occurs, what first got your attention? Could you see the lid, interpret the signal and find the right session? If no request occurred, say so.

If you choose to use Lidlight again, tell us which mode brought you back and why. [Share a report](https://github.com/nicholasrae/Lidlight-macOS/issues/new) with the general Mac model, macOS version and Lidlight release or development revision. Mention any help or retries you needed. Leave out serial numbers, account names, agent content and private paths.

## Pull requests

Keep the change focused. Explain what changed and include the checks you ran. For interface changes, attach a preview with simulated data. Distinguish simulated checks from tests on a compatible Mac. Avoid posting logs that include home directories, credentials, project names, account IDs or session data.

If you test on compatible hardware, quit other logo utilities first. Confirm that normal quit restores the system brightness behavior. If restoration fails, preserve the recovery files and use the [recovery guide](docs/GUIDE.md#brightness-and-recovery).
