# Shared compiler flags. Sourced from the project root.
SWIFT_VERSION="$(swiftc --version 2>/dev/null | sed -nE 's/.*Swift version ([0-9]+)\.([0-9]+).*/\1 \2/p' | head -1)"
if [ -z "$SWIFT_VERSION" ] || ! awk -v v="$SWIFT_VERSION" 'BEGIN { split(v, n, " "); exit !(n[1] > 6 || (n[1] == 6 && n[2] >= 2)) }'; then
  echo "Jellyworks needs Swift 6.2 or later. Install the Command Line Tools with xcode-select --install, or update them in Software Update." >&2
  exit 1
fi
FLAGS=(-swift-version 6 -default-isolation MainActor -parse-as-library -target arm64-apple-macosx15.0)
# Some Command Line Tools installs carry a stale usr/include/swift/module.modulemap
# that breaks module builds. The overlay hides it.
STALE="/Library/Developer/CommandLineTools/usr/include/swift"
if [ -f "$STALE/module.modulemap" ] && [ -f "$STALE/bridging.modulemap" ]; then
  : > build/empty.modulemap
  cat > build/overlay.yaml <<EOF
{ "version": 0, "case-sensitive": "false", "roots": [ { "name": "$STALE", "type": "directory", "contents": [ { "name": "module.modulemap", "type": "file", "external-contents": "$PWD/build/empty.modulemap" } ] } ] }
EOF
  FLAGS+=(-vfsoverlay build/overlay.yaml)
fi
