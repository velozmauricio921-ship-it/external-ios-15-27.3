#!/usr/bin/env bash
# Runtime localization checks against the shipped .lproj tables, one process
# per language (the main bundle picks its language at launch).
set -euo pipefail
cd "$(dirname "$0")/.."
OUT=$(mktemp -d "${TMPDIR:-/tmp}/wq-localization-tests.XXXXXX")
trap 'rm -rf "$OUT"' EXIT
SDK=$(xcrun --sdk macosx --show-sdk-path)
xcrun --sdk macosx clang -fobjc-arc -fmodules -fmodules-cache-path="$OUT/modules" -isysroot "$SDK" \
    -Wall -Wextra -Werror -I. WQLocalization.m tests/WQLocalizationTests.m \
    -framework Foundation -o "$OUT/WQLocalizationTests"
for lproj in ./*.lproj; do
    cp -R "$lproj" "$OUT/"
done
# Every shipped language, taken from the .lproj folders (review DR-52).
for lproj in ./*.lproj; do
    language=$(basename "$lproj" .lproj)
    [ "$language" = Base ] && continue
    "$OUT/WQLocalizationTests" "$language" -AppleLanguages "($language)"
    # Picked in WQ Files while iOS launches the app in another language, as
    # inside LiveContainer (#77): the picked table is used.
    other=tr; [ "$language" = tr ] && other=de
    "$OUT/WQLocalizationTests" "$language" -AppleLanguages "($other)" -WQLanguage "$language"
done
# A pick the app doesn't ship (or a path) falls back to the launch language.
"$OUT/WQLocalizationTests" de -AppleLanguages "(de)" -WQLanguage xx
"$OUT/WQLocalizationTests" de -AppleLanguages "(de)" -WQLanguage ../tr
