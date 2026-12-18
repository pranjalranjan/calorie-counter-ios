# Security & Secret Hygiene

This is a **public** repository for a personal iOS app. Zero API keys, credentials, signing certificates, or personal location/health records may ever be committed here.

## Defense-in-Depth Protections

1. **iOS Keychain-Only API Keys**:
   - Your Gemini API key and optional USDA FoodData Central key are never placed in source files, `Info.plist`, `.xcconfig`, or `.env` files.
   - They are entered directly inside the app's **Profile → API Keys** screen on your iPhone and stored exclusively in the **iOS Keychain** (`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`).
2. **Strict `.gitignore`**:
   - Ignores `.env*`, `*.xcconfig` (except `Config/Local.xcconfig.example`), `Secrets.swift`, `*.p12`, `*.mobileprovision`, `*.pem`, `*.key`, personal SQLite databases (`*.user.sqlite*`), `personal_places.json`, and meal photos (`*.heic`, `meal_photos/`).
3. **Local Pre-Commit Hook (`.githooks/pre-commit`)**:
   - Installed via `./scripts/install-hooks.sh`.
   - Blocks commits containing forbidden filenames, Google/Gemini API keys (`AIza...`), hardcoded key assignments, private keys, or hardcoded Apple Team IDs — and chains `gitleaks git --staged` when Gitleaks is installed locally.
4. **GitHub Actions Secret Scan (`.github/workflows/secret-scan.yml`)**:
   - Runs **Gitleaks** (`.gitleaks.toml`) and a forbidden-file audit on every pull request and push to `main`.
5. **GitHub Secret Scanning & Push Protection**:
   - Enabled at the repository level on GitHub to reject pushes containing known provider keys (including Google API keys) before they ever land on the remote.

## If a Key Is Ever Accidentally Exposed

1. **Revoke and regenerate immediately** in [Google AI Studio](https://aistudio.google.com/apikey) (or the relevant provider dashboard).
2. Never rely solely on a follow-up commit to delete a secret — rewrite git history (`git filter-repo`) if it was pushed, and always treat any previously pushed key as permanently compromised.
