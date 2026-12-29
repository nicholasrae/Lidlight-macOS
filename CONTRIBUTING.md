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

If you have a [compatible Mac](README.md#compatibility), try the [first install](README.md#build-and-run) without help. Note the first step that was unclear or stopped you. No agent connection or audio permission is needed for these checks.

1. Quit other logo utilities. Open Lidlight and try Steady. Check the physical logo and the menu status. Put the display to sleep and wake it. If the menu shows **No lit logo found**, choose **Retry Logo Detection**. For a control error, use **Retry Logo Control**.
2. With macOS keyboard navigation enabled, use Tab and Shift-Tab in the menu and all four Settings tabs. If you use VoiceOver, listen for the selected mode, brightness percentage, cap and button labels.
3. Turn the logo off, choose Quit and press Escape. Confirm the logo stays off and the app stays open. Then quit with **Turn It Back On**. Check that macOS regains brightness control. If a warning appears, [keep the recovery files](docs/GUIDE.md#brightness-and-recovery).

If you choose to use Lidlight again, tell us which mode brought you back. [Share a report](https://github.com/nicholasrae/Lidlight-macOS/issues) with the version, Mac model and macOS version. Leave out serial numbers, account names, agent content and private paths.

## Pull requests

Keep the change focused. Explain what changed and include the checks you ran. For interface changes, attach a preview with simulated data. Distinguish simulated checks from tests on a compatible Mac. Avoid posting logs that include home directories, credentials, project names, account IDs or session data.

If you test on compatible hardware, quit other logo utilities first. Confirm that normal quit restores the system brightness behavior. If restoration fails, preserve the recovery files and use the [recovery guide](docs/GUIDE.md#brightness-and-recovery).
