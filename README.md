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

## Security & Zero-Leak Setup

Because this repository is **public**, multiple safeguards prevent API keys or personal data from ever entering git. See [SECURITY.md](SECURITY.md) for full details.

1. **Install local git hooks immediately after cloning**:
   ```bash
   ./scripts/install-hooks.sh
   ```
2. **Configure local Xcode signing (optional, gitignored)**:
   ```bash
   cp Config/Local.xcconfig.example Config/Local.xcconfig
   # Edit Config/Local.xcconfig with your local Apple Team ID / Bundle ID
   ```
3. **Never put API keys in files**: Your Gemini API key is entered inside the iOS app's Settings screen and stored exclusively in the **iOS Keychain**.

## Documentation

- [Architecture Overview](docs/ARCHITECTURE.md)
- [Security & Secret Hygiene](SECURITY.md)
