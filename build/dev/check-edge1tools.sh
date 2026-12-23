#!/usr/bin/env bash
#
# Offline check of the image's own apps, Edge1 Tools and Edge1 Home: links their
# resources with aapt2 and compiles their Java against the R class that comes out, the
# two steps of the build that fail on a resource mistake (a missing string, a style
# whose parent does not exist).
#
#   usage: build/dev/check-edge1tools.sh <android-all-14.jar> [app...]
#
# The jar stands in for framework-res and framework.jar, hidden APIs included (Edge1
# Tools is built with platform_apis; Edge1 Home with the public SDK, so a hidden API
# in it passes here and not in the build): Robolectric's android-all for Android 14 -
#   https://repo1.maven.org/maven2/org/robolectric/android-all/14-robolectric-10818077/android-all-14-robolectric-10818077.jar
# aapt2 is Debian/Ubuntu's (apt install aapt); javac any JDK 17+.
#
# This is how "Text.Body inherits Text, which does not exist" was reproduced - the
# build's own error, nine times, that the first build of the Material 3 screens
# stopped on at 11%.
set -euo pipefail
JAR="$(realpath "${1:?usage: $0 <android-all-14.jar> [app...]}")"
shift
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
APPS="$HERE/device/khadas/edge/apps"
for t in aapt2 javac; do
    command -v "$t" > /dev/null || { echo "$t not found (aapt2: apt install aapt)" >&2; exit 2; }
done

W="$(mktemp -d)"
trap 'rm -rf "${W:?}"' EXIT

(( $# )) || set -- Edge1Tools Edge1Home
for name in "$@"; do
    APP="$APPS/$name"
    out="$W/$name"
    mkdir -p "$out/classes"
    aapt2 compile --dir "$APP/res" -o "$out/res.zip"
    aapt2 link -I "$JAR" --manifest "$APP/AndroidManifest.xml" -o "$out/app.apk" \
        --java "$out/gen" "$out/res.zip"
    echo "$name: resources link"

    mapfile -t src < <(find "$APP/src" "$out/gen" -name '*.java')
    rc=0
    javac -nowarn -encoding UTF-8 --release 17 -cp "$JAR" -d "$out/classes" "${src[@]}" \
        > "$out/log" 2>&1 || rc=$?
    grep -v '^Note:\|^Picked up JAVA_TOOL_OPTIONS' "$out/log" || true
    (( rc == 0 )) || { echo "$name: javac failed" >&2; exit 1; }
    echo "$name: $(find "$out/classes" -name '*.class' | wc -l) classes"
    # EDGE1_CHECK_OUT=<dir> keeps the linked app and its classes, for running it.
    [[ -z "${EDGE1_CHECK_OUT:-}" ]] || { mkdir -p "$EDGE1_CHECK_OUT"; cp -r "$out" "$EDGE1_CHECK_OUT/"; }
done
