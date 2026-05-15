# macOS Release Setup

## Prerequisites

- Apple Developer Account ($99/year)
- Developer ID Application certificate

## GitHub Secrets

| Secret | Description |
|--------|-------------|
| MACOS_CERT_BASE64 | Base64-encoded .p12 certificate |
| MACOS_CERT_PASSWORD | Password for .p12 |
| MACOS_TEAM_NAME | Signing identity name |
| APPLE_ID | Your Apple ID email |
| APPLE_TEAM_ID | Developer Team ID |
| APPLE_APP_PASSWORD | App-specific password |

## Usage

```bash
git tag v1.0.0
git push origin v1.0.0
```

Pipeline: Build > Sign > DMG > Notarize > Staple > Release (~12-17 min)
