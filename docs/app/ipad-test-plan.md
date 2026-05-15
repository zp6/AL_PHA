# iPad clean-install test plan

For dogfooding planyr on a personal iPad via Xcode free-signing
(no Apple Developer Program required). Use this for the first
real iOS install before TestFlight is set up.

## Prerequisites

- Mac with Xcode installed.
- Apple ID added to Xcode (Xcode → Settings → Accounts → `+`).
- iPad running iOS 13.0+ (matches the deployment target in
  `ios/Runner.xcodeproj`).
- USB-C / Lightning cable.

## One-time Xcode setup

1. Connect the iPad to the Mac via cable. Tap **Trust** on the iPad
   if prompted.
2. Open `ios/Runner.xcworkspace` in Xcode (NOT `.xcodeproj` — the
   workspace includes the CocoaPods integration).
3. Select the `Runner` target in the navigator.
4. **Signing & Capabilities** tab:
   - Check **Automatically manage signing**.
   - **Team**: pick your Apple ID (Personal Team).
5. If Apple reports `An App ID with Identifier 'day.planyr.app' is
   not available`: someone has already claimed that ID in Apple's
   registry (possibly a prior provisioning attempt of yours).
   Workaround: rename **Bundle Identifier** to something free-tier-
   unique, e.g. `day.planyr.app.<your-initials>`. Cognito doesn't
   care about iOS bundle ID for SRP auth, so this is safe iOS-only
   and invisible to users.

## Build + install

Easiest:
```bash
cd /Users/alastairdrong/wip/AlPHA
flutter devices                    # find iPad id
flutter run --release -d <iPad-id>
```

Alternative: in Xcode, pick the iPad as destination, hit Cmd+R.

## One-time on the iPad

After install, tapping the app icon fails with "untrusted
developer." Fix:
- **Settings → General → VPN & Device Management → Developer App**
- Tap your Apple ID
- **Trust** "Apple Development: <your Apple ID>"
- Tap the planyr icon — should launch.

## Smoke test sequence

Run with a **throwaway test account** (e.g.
`adrong+ipadtest@gmail.com`). Don't dogfood your real account on a
free-signing build that you might wipe and reinstall.

### Sign-up / sign-in

- [ ] Launch app → sign-in screen.
- [ ] Sign up with the throwaway account. Use a 12-char + symbol
      password (verifies #100's policy).
- [ ] Cognito verification email arrives. Enter the code.
- [ ] Lands on the empty planner grid.

### Secure storage (#97)

- [ ] Create one task. Sync indicator should go green within ~5s.
- [ ] Force-quit the app (swipe up from home indicator → swipe app
      away).
- [ ] Re-launch. Should NOT show the sign-in screen — should go
      straight back to the planner. Confirms tokens persisted in
      iOS Keychain (the real Keychain, not the macOS fallback).

### Cross-device sync (the full sync correctness batch)

This is the load-bearing test — exercises #81, #82, #84, #85, #97.

- [ ] Sign in to the same throwaway account on the Android Pixel.
- [ ] Create a task on Pixel.
- [ ] Within ~5s, watch it appear on the iPad.
- [ ] On the iPad, mark a task done. Within ~5s, observe the `x`
      on Pixel.
- [ ] On both devices simultaneously, add tasks to the same week.
      No duplicates should appear after sync settles.
- [ ] Delete a task on one device. Verify it disappears on the
      other (via tombstone sync).

### Report Issue (#77)

- [ ] Open overflow menu (`...` top right) → **Report Issue**.
- [ ] Annotation overlay appears (no black-on-dark text — verifies
      #77's dark-mode fix).
- [ ] Scribble on the screenshot, type a description, submit.
- [ ] iOS Mail.app opens with `bugs@planyr.day` pre-filled in To:,
      subject filled in (`planyr Bug Report — 0.1.0+1`), body with
      device/version/last-sync metadata, screenshot attached.
- [ ] Send → arrives at adrong@gmail.com within 30s.

### Privacy policy link

- [ ] Open `https://planyr.day/privacy` in Safari. Page loads,
      readable.

### Account deletion (#98 slice)

End-of-test path. After this, the iPad is back to a clean state.

- [ ] Settings → Account → **Delete Account** (red-bordered button
      below Sign Out).
- [ ] Confirmation dialog. Tap **Delete Account**.
- [ ] Returns to sign-in screen.
- [ ] From the Mac, verify the Cognito user is gone:
      `aws cognito-idp admin-get-user --user-pool-id <id>
      --username <email>` should return 404.
- [ ] From the Mac, verify cloud rows are soft-deleted via the
      bastion: `SELECT count(*) FROM tasks WHERE user_id =
      '<sub>' AND deleted_at IS NULL;` should be 0.

## Caveats

- **Free-signing certs expire after 7 days.** On day 8 the app
  won't launch from the iPad until you rebuild + reinstall from
  Xcode. `flutter run --release -d <iPad-id>` rebuilds and
  re-signs in one shot.
- **3 free apps installed simultaneously max** under one Apple ID.
  Uninstall older signed apps if you hit the limit.
- **No push notifications, no Sign in with Apple.** Free signing
  doesn't grant those entitlements. Not in use today, but worth
  knowing.

## When this becomes obsolete

The plan above is for free-signing-direct-install. Once TestFlight
is set up (post-Apple Developer Program enrollment, see Day 7
checklist), the install path becomes "tap the email invite from
TestFlight, install via the TestFlight app." Free-signing dance
goes away. This file stays around as the local-dev path for
verifying iOS-specific changes without going through the App Store
Connect upload cycle.
