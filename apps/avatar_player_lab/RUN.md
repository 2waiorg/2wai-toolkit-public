# avatar_player_lab — RUN

TwaiPlayer capability exerciser. Every SDK knob as a live control. Boot maxed-out, dial back to bisect.

## First-time setup

```powershell
cd 2wai-toolkit-public   # the repo root
flutter pub get     # workspace-level, resolves this app + all packages
```

## Web (Chrome) — public mode (default)

```powershell
cd apps/avatar_player_lab
flutter run -d chrome --web-port 5179
```

Boots on Sophi Summers (date outfit) via penthouse-staging Adapter 1. Adapter picker is the first tab in the right pane — 4 rows: Penthouse MSE-over-WS live, twai-api REST + WSS live, WebRTC coming-soon, On-device / Shape #3 coming-soon.

## Web — dev mode

Two ways:

```powershell
flutter run -d chrome --web-port 5179 --dart-define=DEV_MODE=1
```

Or with the app already running in public mode, append `?dev=1` to the URL. Or long-press the version chip (`v0.1`) in the top-left for 2 seconds — dev mode enables on release.

Dev mode surfaces the additional Phase-A/B panels (debug overlay, wire recorder, config sliders, wire inspector, sink override). Boot chrome remains identical; only extra tabs appear.

## Android

```powershell
flutter run -d <android-device-id>   # see `flutter devices`
```

## Launch script — `run.ps1`

One file, all the wiring. Reads your key from `TWAI_SK`, verifies it before launching, hands `--dart-define=TWAI_SK` to `flutter run`.

```powershell
cd apps\avatar_player_lab

.\run.ps1                  # web (Chrome), public mode
.\run.ps1 -Dev             # web, dev-mode panels unlocked
.\run.ps1 -Android         # Android device (set $env:ANDROID_DEVICE_ID to pick one)
.\run.ps1 -Android -Dev    # Android device, dev-mode
```

### What it does

1. Reads `TWAI_SK` from the shell env (set it to your `sk_test_...` key before running). The launcher is wired for a secret-store swap — see `Get-PersonalKey` in `run.ps1` if you want to pull from your own vault.
2. Verifies the resolved key starts with `sk_` — bails with an error if not.
3. Prints the key SOURCE + PREFIX (first 12 chars) so you see what got used.
4. `cd`s into the app dir (so you can launch from anywhere).
5. Runs `flutter run` with `--dart-define=TWAI_SK=<key>` + optionally `--dart-define=DEV_MODE=1`.

### Or bypass the script entirely

If you'd rather run flutter directly, both dart-defines are still there:

```powershell
flutter run -d chrome --web-port 5179 `
  --dart-define=TWAI_SK=sk_test_...  ` # your developer-portal key
  --dart-define=DEV_MODE=1
```

## What's live in P0

- Skeleton shell — left stage + right tabbed panel bar
- Adapter picker (leftmost tab) — 4 adapter rows + 5 seeded avatars
- Sophi Summers (default) — plays end-to-end via penthouse-staging
- Bella Vaunt — pipelines wired, should play
- Mila + Dr. Alman — visible in picker but transport wiring is P1 (twai-api credentials panel)
- P1 panel stubs — Construction, Credentials, Methods, Streams, Idle, Immersive — each shows what knobs it will host

## Coming in P1–P5

P0 is the skeleton — panels are stubs with "KNOBS PLANNED" bullets, not live controls yet.

## Dev-mode long-press unlock

Hold the `v0.1` chip in the top-left header for 2 seconds. Dev mode enables silently and the chip turns yellow (`v0.1 · DEV`). No page reload needed. Useful during a customer demo if you need to flip into diagnostic mode without exiting the app.
