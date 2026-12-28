#!/bin/sh
# Builds the Android SDK (AAR) and the demo app. Needs swiftc 6.4 or later,
# ANDROID_NDK_HOME, the Android SDK and Gradle. No Swift SDK for Android is
# needed: the engine is Embedded Swift and has no Swift runtime. Downloads the
# hand model for the demo; the AAR does not contain it.
set -eu
cd "$(dirname "$0")/.."
scripts/build_native.sh android-arm64 android/sdk/src/main/jniLibs/arm64-v8a
scripts/build_native.sh android-x86_64 android/sdk/src/main/jniLibs/x86_64
mkdir -p android/demo/src/main/assets
cp assets/marker/baekar.png android/demo/src/main/assets/marker.png
scripts/fetch_hand_model.sh android/demo/src/main/assets/hand.baekarnet
gradle -p android --no-daemon :sdk:assembleRelease :demo:assembleDebug :demo:assembleRelease
ls -l android/sdk/build/outputs/aar/*.aar android/demo/build/outputs/apk/*/*.apk
