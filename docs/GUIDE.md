# Using Lidlight

[Back to the project](../README.md)

## Menu bar

A filled icon means the logo is on and an outlined icon means off. The sun is the default. A pause symbol, muted speaker, warning triangle or bell identifies a paused effect, an audio problem, a control or setup issue, or an agent asking for input. **⌃⌘B** toggles the logo when the shortcut is available.

## Settings

Click the menu bar icon and choose **⚙ Settings…** or press **⌘,** while the menu is open. Changes save automatically. **⌘W** closes Settings. **⌘Q** quits Lidlight.

| Tab | Controls |
| --- | --- |
| General | Set Open at Login, choose Sun, Bulb or Dot, and select **⌃⌘B**, **⌃⌘G**, **⌃⌘L**, **⌃⌘P** or Off for the global logo shortcut. When a new shortcut cannot be registered, the existing shortcut stays active. |
| Lighting | Start with the last used mode or choose a particular mode for the next launch. Set Low Power Mode behavior, adjust brightness or enable a maximum in nits across all five modes. The room minimum always takes priority. Removing the maximum keeps the slider position. |
| Agents | Manage connections, opt into macOS alerts, and choose the logo pattern and delay for input requests. |
| Advanced | Check whether the Music tap is running, open macOS audio privacy settings, retry failed audio, copy diagnostics or restore defaults. |

The optional GitHub and Ko-fi links in General open in your browser. All lighting and agent features are free.

**Copy Diagnostics** puts app and macOS versions, operating state, selected settings and connection states on the clipboard. It excludes paths, raw errors and agent content. **Restore Defaults…** asks first. It switches to Steady at 50%, restores last-used startup, resets effects, icon and shortcut, and turns off notifications. It preserves logo power, Open at Login, agent connections and macOS permissions.

## Controls

| Mode | Behavior |
| --- | --- |
| Steady | Holds a target within the current room-dependent brightness range. |
| Breathe | Fades between the minimum and the selected peak over a 2–8 second cycle. |
| Battery | Scales the interval above the room minimum with charge, with a 3% floor on that interval. |
| Music | Uses playback bass energy to drive the logo. Intensity and optional strobe are adjustable. |
| Agents | Dims while idle, pulses during work and signals requests for input. The default pattern is a double flash after 15 seconds away from the keyboard. |

Use the switch at the top of the menu to turn the logo on or off. Longer setup and recovery details scroll between the mode selector and the Settings and Quit controls. With keyboard navigation enabled, use Tab and Shift-Tab to move between controls. Reduce Motion replaces rapid preview changes with a static symbol. It leaves the physical logo effect you chose unchanged.

**Brightness.** The slider uses a logarithmic scale. Steady shows its requested brightness. Other modes show a limit the effect may never reach. When the limit constrains the slider, the percentage shows its saved position alongside the effective brightness in nits. A maximum at or below the room minimum leaves no range for flashing or fading. A very narrow range can also make changes hard to see. The limit stays saved as room conditions change.

**Preview.** The light on screen represents the requested effect. macOS can smooth or limit actual brightness. In Breathe, moving **Cycle speed** toward Fast shortens the duration shown in seconds. When room readings are missing, only the saved slider percentage is available. Missing battery readings are labeled as unavailable.

**Power.** Off stops effects and audio while keeping mode and connection controls available. Display sleep pauses all modes. Screen lock pauses every mode except Agents. Low Power Mode does the same by default. In Lighting you can also pause all effects or keep them running during Low Power Mode.

Use **Settings → General → Open at Login** to register or unregister this copy. If approval is pending, **Approve in Login Items…** opens System Settings. If another app uses the same shortcut, choose another combination or use the menu switch.

### Music

With the logo on, choose **Music**, review the playback explanation and choose **Start Music**. This one-time step also applies when upgrading from 1.4.2 or starting directly in Music. Choose another mode to skip it. Lidlight remembers this choice locally. macOS manages System Audio Recording permission separately and may ask you to allow **Lidlight**.

The app processes playback in memory and keeps filter state and scalar levels. It uses no microphone and saves or sends no audio. Turning the logo off, pausing, leaving Music or quitting cancels capture. An outstanding permission dialog may need to be dismissed. If audio fails, expand **Details** for the diagnostic. For access errors, choose **Open System Settings…**, check the permission and choose **Retry Audio**. Changing the default output restarts the tap.

### Agents

Choose **Agents** to see each connected source. Use **Manage…** to open **Settings → Agents** and connect, update or disconnect providers. Setup opens automatically if there are no active connections. The preview identifies which agent is driving the logo. A request for input highlights the matching row and takes priority over work, then idle. The most recent signal breaks a tie. Disconnecting one source leaves the others running. Mode changes and the power switch do not uninstall hooks.

**Codex setup.** After connecting, review the hooks in Codex and start a new local session. Choose Agents with the logo on. “Waiting for signal” means Lidlight hasn’t seen a fresh Codex event since launch or reconnection. It cannot determine whether you have trusted the hooks. After a signal arrives, the review hint clears. “No recent signal” means the last status is missing or has expired. “Idle” means the provider reported that work stopped.

| Source | Setup and coverage |
| --- | --- |
| Claude Code | Uses seven hooks in `~/.claude/settings.json`. Only input requests trigger the attention signal. Connect only if you use Claude Code. |
| Codex | Six [local hooks](https://learn.chatgpt.com/docs/hooks#review-and-trust-hooks) in `~/.codex/hooks.json`, or the absolute `CODEX_HOME` seen by Lidlight. Review Lidlight in **Settings → Hooks** or use `/hooks` in the CLI. Only reviewed hooks can run. Model requests and tool results indicate activity. Permission requests signal attention. Stop, interrupt and session end clear activity. |
| Gemini | The [Antigravity app and agy CLI](https://antigravity.google/docs/hooks/) use `~/.gemini/config/hooks.json`. Start a fresh session. Model calls indicate activity and explicit `ask_question` calls signal attention. A stop with background work still running keeps the working signal. Ordinary permission dialogs have no dedicated hook here. |
| Grok Bot | **Local tools only.** Connect enables a read-only check of two fields in `~/.grokbot/local-exec-daemon.json`. A positive in-flight count pulses the logo. Zero means local tools are idle. The heartbeat expires after eight seconds. This local format may change with updates. It cannot show remote work or requests for approval. See [Grok Bot’s desktop and cloud settings](https://docs.grok.com/grok-bot/settings-and-notifications). |
| Gemini CLI | A separate optional integration for the [standalone Gemini CLI](https://geminicli.com/docs/hooks/reference/), using `~/.gemini/settings.json`. It tracks agent and tool activity, tool permission prompts, and completion. Antigravity users only need the Gemini row. |

**Input requests.** Choose double flash, single flash, slow pulse or steady light. Animated patterns can start immediately or after 5, 15, 30 or 60 seconds of keyboard and pointer inactivity. Delayed patterns give new requests at least two seconds at the chosen peak. With a delay, the logo stays bright while you are active. The menu distinguishes this hold from the repeating pattern. If the brightness range collapses, the menu still identifies the request even when the logo cannot flash.

**Show macOS notifications** starts off. Enabling it can prompt for permission. While Agents is active, a new request can display the provider’s name and a request for input. No prompt text or project details are included. Existing requests stay silent on launch or resume. Resolving a request, changing modes or turning off the logo clears the corresponding alerts.

**Privacy and recovery.** Hooks parse event JSON in memory, use a digest of the session ID as the filename, and write only a status word under `~/Library/Application Support/Lidlight/agent-sessions/`. Lidlight does not save prompts, code, transcripts or tool results. Agent hooks keep each connection’s state in a separate directory. Hook signals expire after 15 minutes without an update. New sessions pick up changed hooks. Grok Bot uses its existing heartbeat and no hooks.

When an existing file is edited, Lidlight refreshes a sibling backup with the suffix `.lidlight-backup`. It writes updated JSON atomically with sorted keys and owner-only permissions. It refuses unrecognized hook structures, linked files and detected concurrent edits. **Disconnect** removes the recognized Lidlight entries for the selected provider. Codex will require review again after reconnecting.

## Brightness and recovery

Until Lidlight detects the logo, it checks at launch and display wake, then tries again two seconds later if the display is awake. Opening the menu also checks for the logo. You can also choose **Retry Logo Detection**. If the logo is still unavailable, check hardware compatibility and make sure the lid is open. Until detection succeeds, Lidlight leaves the light alone and keeps Music capture off.

With a brightness cap, the slider can move while the output stays the same. Its accessibility value includes the slider percentage and the effective limit when a reading is available.

Lidlight reads the room limits from `LEPWMState` and switches the logo with `LEBacklightMode`. It pins the brightness with a flat `LEPWMBrightnessNitsMapping` and resends the built-in panel’s unchanged brightness. These daemon settings persist after a crash.

Before overriding the table, Lidlight validates the live mapping and reads its backup back from disk. Files are in `~/Library/Application Support/Lidlight/`.

- `apple-original-mapping.plist` stores the verified system table. A different or corrupt previous copy is archived before replacement.
- `active-override.plist` holds a separate recovery copy while the app controls the logo. Normal quit, SIGTERM, SIGINT and SIGHUP attempt verified restoration. A different valid system mapping takes precedence over an older saved table.
- `control.lock` helps prevent two instances of this project from controlling the logo together. Other utilities can still conflict. The file can remain after quit.

After a crash, reopen this build. Once it detects the logo, resolve any recovery warning and quit to restore normal behavior. If a change fails, the menu shows the error and lets you retry. Leave recovery files in place. When the app cannot establish a valid original it stops changing brightness.

When quitting with the logo off, choose **Keep It Off** (Return) or **Turn It Back On** (⌘T). Choose **Cancel** or press **Escape** to keep using Lidlight. If restoration fails during quit, **Escape** selects **Stay Open** so you can retry.

## Uninstall

1. In Settings → Agents, disconnect each source you connected. Verify that its settings show the expected change. Start fresh sessions in the affected tools.
2. Switch off Open at Login in General. Turn the logo on if you want the usual macOS behavior.
3. Choose Quit Lidlight and resolve any recovery warning before removing the app.
4. Remove the app bundle. Keep any recovery data you still need. Avoid deleting the whole support folder because unrelated software can use the same folder name.
