# Distribution

## Local build

```bash
./scripts/build-release.sh
```

Output: `dist/DesktopBuddy-<version>.zip`, signed to run on this Mac only (ad-hoc).

## Signing for other Macs

You need an Apple Developer account and a **Developer ID Application** certificate in your keychain.

```bash
DEVELOPER_ID="Developer ID Application: Your Name (TEAMID)" ./scripts/build-release.sh
```

This signs with the hardened runtime and a secure timestamp.

## Notarizing

```bash
xcrun notarytool submit dist/DesktopBuddy-1.0.0.zip \
  --apple-id you@example.com --team-id TEAMID --password <app-specific-password> --wait
```

Then staple the ticket to the app and re-zip it:

```bash
xcrun stapler staple "build/release/Build/Products/Release/Desktop Buddy.app"
ditto -c -k --keepParent "build/release/Build/Products/Release/Desktop Buddy.app" dist/DesktopBuddy-1.0.0.zip
```

## Versioning

Set `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` in `project.yml`.

## App icon

The icon is rendered from the robot model itself:

```bash
./scripts/make-icon.sh
```

## Notes

- The app is not sandboxed, so it cannot ship on the Mac App Store as-is.
  Everything it uses also works in the sandbox, so enabling it later is mostly a matter of entitlements and testing.
- "Open at login" uses `SMAppService` and works best when the app is in `/Applications`.
