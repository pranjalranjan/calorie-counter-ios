# Calorie Counter iOS

A personal, 100% on-device **SwiftUI iOS** AI calorie, macro, and micronutrient tracker powered by **Gemini**, grounded regional nutrition databases (**Open Food Facts**, **Indian Nutrient Databank / INDB**, **Swiss FSVO**, **USDA FDC**, and **Google Search Grounding**), automatic **Home / Office Cafeteria / Restaurant** context detection, and continuous visual meal memory.

## Key Features

- **Photo + Text Meal Analysis**: Describe a meal, snap a photo, or combine both. Every nutrient calculation is grounded in verified nutrition databases or cited web lookups — never fabricated.
- **Continuous Personalization**: Strict dietary guardrails (e.g., ovo-lacto vegetarian with zero meat/fish), context-aware multimodal meal memory (`gemini-embedding-2`), automatic correction learning, and Personal Staples.
- **Location & Cuisine Context**: Automatically detects `Home-cooked`, `Office Cafeteria`, `Restaurant`, or `Packaged` using photo EXIF GPS + `CoreLocation` + `MapKit`, plus country-aware adjustments (e.g., Switzerland vs. India).
- **Interactive Review & Full Editing**: Tap disambiguation chips, adjust quantities/units with instant recalculation, swap/add/delete components, or refine via a natural-language quick fix before saving.
- **Weight, Energy Balance & Reports**: Daily weight tracking (7-day EMA), 3-tier activity/energy offset (`CoreMotion` pedometer + `AppIntents` Apple Health Shortcuts bridge + optional `HealthKit`), and **WoW / MoM calorie deficit reports** with Swift Charts.

## Cost & API Setup

- **Backend / Hosting**: **$0/month** (100% on-device SQLite + direct HTTPS API calls).
- **Gemini API**: Designed to run on `gemini-4-hydrogen` + `gemini-embedding-2` using the **$10/month Gemini API credits** included with a Google AI Pro subscription (claimable in [Google AI Studio](https://aistudio.google.com/learn/claim-google-ai-plan-credits-in-ai-studio)), which also includes 5,000 free Google Search Grounding queries/month.

## Quick Start on Mac (Xcode + iPhone)

1. **Clone and bootstrap the Xcode project** (installs pre-commit secret hooks, copies gitignored `Config/Local.xcconfig`, generates `CalorieCounter.xcodeproj`, and opens Xcode):
   ```bash
   git clone https://github.com/pranjalranjan/calorie-counter-ios.git
   cd calorie-counter-ios
   ./scripts/mac-setup.sh
   ```
2. **Sign & Run in Xcode**: Select `CalorieCounter` target → **Signing & Capabilities** → pick your Apple ID (**Personal Team**) → plug in your iPhone → press **Run (Cmd+R)**.
3. **Add Your Gemini API Key In-App**: Open the **Profile** tab → **Gemini API Key (iOS Keychain Only)** → paste your AI Studio key → tap **Save to Keychain** and **Test Gemini Connection**.

## Security & Zero-Leak Setup

Because this repository is **public**, multiple safeguards prevent API keys or personal data from ever entering git. See [SECURITY.md](SECURITY.md) for full details.

- **Local hooks**: Installed automatically by `./scripts/mac-setup.sh` (or `./scripts/install-hooks.sh`).
- **Never put API keys in files**: Your Gemini API key is entered inside the iOS app's Profile screen and stored exclusively in the **iOS Keychain**.

## Documentation

- [Architecture Overview](docs/ARCHITECTURE.md)
- [Security & Secret Hygiene](SECURITY.md)
