#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")"
codesign_identity="$(./script/find-code-signing-identity.sh)"

# Generation changes tracked sources. Restore their original contents, including
# local edits, on both success and failure rather than resetting them to Git HEAD.
generated_sources=(
  Sources/Common/versionGenerated.swift
  Sources/Common/gitHashGenerated.swift
  Sources/Cli/subcommandDescriptionsGenerated.swift
)
metadata_backup="$(mktemp -d)"
if ! cp "${generated_sources[@]}" "$metadata_backup/"; then
  rm -rf "$metadata_backup"
  exit 1
fi
restore_generated_sources() {
  for source in "${generated_sources[@]}"; do
    cp "$metadata_backup/${source##*/}" "$source" || return
  done
  rm -rf "$metadata_backup"
}
trap restore_generated_sources EXIT

echo "Stamping build version and Git commit..."
./generate.sh --generate-git-hash --mark-dirty --ignore-xcodeproj --ignore-cmd-help --ignore-shell-parser

echo "Building with stable code-signing identity $codesign_identity..."
xcodebuild -project Airlock.xcodeproj -scheme Airlock -configuration Release build \
  MARKETING_VERSION="$(cat VERSION)" CURRENT_PROJECT_VERSION="$(cat VERSION)" \
  CODE_SIGN_IDENTITY="$codesign_identity" CODE_SIGNING_REQUIRED=YES \
  -derivedDataPath .xcode-build \
  -quiet

echo "Running tests..."
swift test --quiet

echo "Building CLI..."
swift build --product airlock -c release --quiet

echo "Signing..."
./script/bundle-app.sh --app .xcode-build/Build/Products/Release/Airlock.app \
  --cli "$(swift build --product airlock -c release --show-bin-path)/airlock" \
  --codesign-identity "$codesign_identity"

restore_generated_sources
trap - EXIT

# Stop the running app only after everything above succeeded, so a failed build or test leaves it running.
echo "Killing Airlock..."
# Match the process name exactly. `-f Airlock` also matched this script's own shell when its path contained Airlock.
# Wait for the old app to exit: `open` fails with error -600 while it is still shutting down.
wait_for_exit() {
  for _ in $(seq 1 "$1"); do
    pgrep -x Airlock > /dev/null || return 0
    sleep 0.2
  done
  return 1
}
pkill -x Airlock || true
if ! wait_for_exit 50; then
  echo "Airlock didn't quit within 10 seconds. Force quitting..."
  pkill -KILL -x Airlock || true
  if ! wait_for_exit 25; then
    echo "Airlock is still running. Quit it and run deploy.sh again" > /dev/stderr
    exit 1
  fi
fi

echo "Deploying to /Applications..."
rm -rf /Applications/Airlock.app
ditto .xcode-build/Build/Products/Release/Airlock.app /Applications/Airlock.app
codesign --verify --deep --strict /Applications/Airlock.app

echo "Installing CLI..."
mkdir -p ~/.local/bin
# A link, so that an in-app update also updates the command-line tool
ln -sf /Applications/Airlock.app/Contents/Helpers/airlock ~/.local/bin/airlock

echo "Launching..."
open /Applications/Airlock.app

echo "Done."
