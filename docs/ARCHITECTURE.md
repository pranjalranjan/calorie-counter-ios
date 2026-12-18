# Architecture Overview — Calorie Counter iOS

A **Native iOS (SwiftUI), 100% on-device** personal AI calorie counter designed for grounded nutrition estimates, strict dietary guardrails, continuous visual personalization, location-aware meal context, weight tracking, and WoW/MoM calorie deficit analytics — at $0/month server cost.

## Core Design Principles

1. **100% On-Device Personal Storage**:
   - All personal logs, photos, weights, saved places, staples, correction rules, and embeddings live in local SQLite on the iPhone.
   - API keys live exclusively in the iOS Keychain.
2. **Gemini Reasons; Deterministic Code & Databases Calculate**:
   - `gemini-4-hydrogen` handles multimodal visual decomposition, packaging OCR, scale estimation, and tool orchestration.
   - All calories, macros, and micronutrients are calculated deterministically from verified per-100g / per-unit nutrition data.
3. **Cascading Grounded Nutrition Lookup**:
   - **Tier 0**: Personal Staples & Confirmed Meals
   - **Tier 1**: Open Food Facts API (region-filtered for packaged goods)
   - **Tier 2**: Pre-bundled local SQLite FTS5 databases — Indian Nutrient Databank (INDB / ICMR-NIN) + Swiss Food Composition Database (FSVO) — plus USDA FoodData Central fallback
   - **Tier 3**: Dedicated Gemini Google Search Grounding lookup (cached locally with source citations)
4. **Continuous Personalization & Visual Memory**:
   - Configurable dietary guardrails (e.g., ovo-lacto vegetarian: allows dairy & eggs in baked goods, strictly blocks meat/poultry/fish/seafood at both prompt and post-analysis validation layers).
   - Multimodal meal memory via `gemini-embedding-2` (768-dim Float32 vectors searched on-device with Apple `Accelerate`/`vDSP`), scoped by location context so repeated home dishes and office cafeteria dishes are recognized consistently.
   - Edit-diff Correction Learner tracks repeated user swaps and portion tweaks.
5. **Automatic Location & Context Inference**:
   - Checks photo EXIF GPS first (`ImageIO`), falling back to live `CoreLocation`.
   - Matches on-device Home & Office geofences (`Home-cooked`, `Office Cafeteria`), or uses native Apple `MapKit` / `CLGeocoder` for nearby `Restaurant / Café` & country detection — always 1-tap overridable.
6. **3-Tier Energy Burn & Step Ingestion ($0-Friendly)**:
   - **Tier 1**: Built-in `CoreMotion` (`CMPedometer`) steps & distance (works on any free Apple ID).
   - **Tier 2**: Native `AppIntents` hook so a 3-step Apple Shortcuts automation syncs Apple Health Resting Energy, Active Energy, Steps, and Weight automatically at $0/year.
   - **Tier 3**: Optional direct `HealthKit` integration gated behind `#if HEALTHKIT_ENABLED` for paid Apple Developer Program builds.

## Planned Repository Layout

```text
calorie-counter-ios/
├── App/                      # SwiftUI app entry point, AppIntents, navigation tabs
├── Features/                 # Today, Capture & Review Sheet, Reports & History, Profile & Memory
├── Core/
│   ├── AI/                   # Gemini REST client, tool orchestrator, embeddings client
│   ├── Nutrition/            # Cascading resolver, guardrails, deterministic macro/micro calculator
│   ├── Location/             # CoreLocation, EXIF GPS parser, MapKit POI & geofence matcher
│   ├── Energy/               # BMR, CoreMotion CMPedometer, AppIntents sync, optional HealthKit
│   ├── Storage/              # SQLite schema, migrations, vector search, Keychain wrapper
│   └── Models/               # Domain models & Zod-equivalent Codable schemas
├── Resources/                # Pre-built nutrition_reference.sqlite (INDB + Swiss FSVO)
├── Config/                   # Local.xcconfig.example (Local.xcconfig is gitignored)
├── scripts/                  # Git hook installer & reference DB builder scripts
├── docs/                     # Architecture & setup documentation
├── .githooks/                # Local pre-commit secret scanner
└── .github/workflows/        # CI secret scanning (Gitleaks v3 + forbidden file checks)
```
