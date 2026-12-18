#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT=$(git rev-parse --show-toplevel)
cd "$REPO_ROOT"

echo "==> 1. Installing git secret-scanning hooks..."
./scripts/install-hooks.sh

echo "==> 2. Checking Xcode & XcodeGen..."
if ! command -v xcodebuild >/dev/null 2>&1; then
    echo "ERROR: Xcode command line tools not found. Install Xcode from the Mac App Store first."
    exit 1
fi
if ! command -v xcodegen >/dev/null 2>&1; then
    echo "ERROR: xcodegen not found. Install it with: brew install xcodegen"
    exit 1
fi

echo "==> 3. Preparing gitignored Config/Local.xcconfig (if absent)..."
if [ ! -f Config/Local.xcconfig ]; then
    cp Config/Local.xcconfig.example Config/Local.xcconfig
    echo "Created Config/Local.xcconfig (gitignored). You can select your Apple ID Signing Team inside Xcode."
fi

echo "==> 4. Verifying bundled reference nutrition database..."
if [ ! -f Resources/nutrition_reference.sqlite ]; then
    echo "Rebuilding Resources/nutrition_reference.sqlite..."
    python3 scripts/build_nutrition_db.py --fetch
fi

echo "==> 5. Generating CalorieCounter.xcodeproj..."
xcodegen generate

echo "==> Done! Opening CalorieCounter.xcodeproj in Xcode..."
echo "Tip: In Xcode -> Signing & Capabilities, select your Personal Team (Apple ID), plug in your iPhone, and press Run (Cmd+R)."
open CalorieCounter.xcodeproj
