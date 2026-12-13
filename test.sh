#!/bin/zsh
# No live brightness, audio, login, permission or Claude settings changes.
set -euo pipefail
cd "$(dirname "$0")"
work=$(mktemp -d -t LidlightTests)
trap 'rm -rf "$work"' EXIT
flags=(-parse-as-library -target arm64-apple-macos14.4 -swift-version 6 -strict-concurrency=complete -warnings-as-errors)
swiftc "${flags[@]}" -typecheck Sources/*.swift
for test in Logo Agent Gemini Grok Provider Music LogoShortcut AgentNotification Controller; do
  case "$test" in
    Logo) testSources=(Sources/LogoLight.swift) ;;
    Agent|Provider|Grok) testSources=(Sources/{AgentHooks,GeminiHooks,GrokBot}.swift) ;;
    Gemini) testSources=(Sources/GeminiHooks.swift) ;;
    Music) testSources=(Sources/MusicTap.swift) ;;
    LogoShortcut) testSources=(Sources/LogoShortcut.swift) ;;
    AgentNotification) testSources=(Sources/{AgentNotifications,AgentHooks,GeminiHooks,GrokBot}.swift) ;;
    Controller) testSources=(Sources/*.swift) ; testSources=("${(@)testSources:#Sources/App.swift}") ;;
  esac
  swiftc "${flags[@]}" "${testSources[@]}" "Tests/${test}Tests.swift" -o "$work/$test"
  if [[ $test == Controller && -n "${LIDLIGHT_RENDER_DIR:-}" ]]; then
    mkdir -p "$LIDLIGHT_RENDER_DIR"
    "$work/$test" "$LIDLIGHT_RENDER_DIR"
  else
    "$work/$test"
  fi
done
# Force compilation to fail in a disposable project. The original must survive.
mkdir -p "$work/project/build/Lidlight.app/Contents/MacOS" "$work/project/Sources"
cp build.sh "$work/project/"
echo 'old executable' > "$work/project/build/Lidlight.app/Contents/MacOS/Lidlight"
echo '#error("Intentional compilation failure")' > "$work/project/Sources/Fail.swift"
if "$work/project/build.sh" > "$work/build.log" 2>&1; then exit 1; fi
grep -q 'Intentional compilation failure' "$work/build.log"
grep -qx 'old executable' "$work/project/build/Lidlight.app/Contents/MacOS/Lidlight"
echo 'PASS failed rebuild leaves existing executable untouched'
