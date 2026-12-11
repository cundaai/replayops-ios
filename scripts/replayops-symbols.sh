#!/usr/bin/env bash
# Makes ReplayOps symbol files from a dSYM, so crash stacks of a release build
# (which is stripped) show your function names.
#
#   mobile/ios/scripts/replayops-symbols.sh path/to/MyApp.app.dSYM [out-dir]
#
# Writes one <uuid>.symbols file per binary and architecture in the dSYM
# (a few hundred KB each). Upload them on the dashboard's Sourcemaps page;
# a crash finds its file by the binary's UUID, so the release field there
# is only a label.
#
# To upload from a build or CI step instead, set these and the files are
# sent as they are made:
#   REPLAYOPS_API=https://replayops.ai  REPLAYOPS_TOKEN=<API token with admin rights>
#   REPLAYOPS_ORG=<organization id>  REPLAYOPS_PROJECT=<project id>  REPLAYOPS_RELEASE=<version>
#
# Needs Xcode's command line tools (dwarfdump, nm, otool) and python3 for the
# upload. Only function names and addresses leave the machine, no source.
set -euo pipefail

dsym="${1:?usage: replayops-symbols.sh path/to/MyApp.app.dSYM [out-dir]}"
out="${2:-.}"
[ -d "$dsym/Contents/Resources/DWARF" ] || { echo "not a dSYM: $dsym" >&2; exit 1; }
mkdir -p "$out"

made=0
for bin in "$dsym"/Contents/Resources/DWARF/*; do
  image=$(basename "$bin")
  # "UUID: 4C4C4402-5555-3144-A1B1-1234567890AB (arm64) path"
  while read -r _ uuid arch _; do
    arch="${arch#(}"; arch="${arch%)}"
    id=$(printf '%s' "$uuid" | tr -d '-' | tr 'A-F' 'a-f')
    # Where __TEXT is linked: nm prints addresses in that space, a crash gives
    # offsets from where the binary was loaded.
    vmaddr=$(xcrun otool -arch "$arch" -l "$bin" | awk '$1=="segname" && $2=="__TEXT" {t=1; next} t && $1=="vmaddr" {print $2; exit}')
    file="$out/$id.symbols"
    {
      echo "# replayops-symbols 1"
      echo "# uuid $id"
      echo "# arch $arch"
      echo "# vmaddr ${vmaddr:-0x0}"
      echo "# image $image"
      # Functions only (t/T), C names without their leading underscore (which
      # is how the device names them too).
      xcrun nm -arch "$arch" -n --defined-only "$bin" | awk '$2=="t" || $2=="T" { name=$3; for (i=4;i<=NF;i++) name=name" "$i; sub(/^_/, "", name); print $1, name }'
    } > "$file"
    echo "$file ($image, $arch)"
    made=$((made + 1))

    if [ -n "${REPLAYOPS_TOKEN:-}" ]; then
      : "${REPLAYOPS_API:?}" "${REPLAYOPS_ORG:?}" "${REPLAYOPS_PROJECT:?}" "${REPLAYOPS_RELEASE:?}"
      python3 -c 'import json,sys; print(json.dumps({"releaseVersion": sys.argv[1], "fileName": sys.argv[2], "kind": "dsym", "map": open(sys.argv[3]).read()}))' \
        "$REPLAYOPS_RELEASE" "$id.symbols" "$file" |
        curl -fsS -X POST "$REPLAYOPS_API/v1/orgs/$REPLAYOPS_ORG/projects/$REPLAYOPS_PROJECT/sourcemaps" \
          -H "authorization: Bearer $REPLAYOPS_TOKEN" -H 'content-type: application/json' --data-binary @- > /dev/null
      echo "  uploaded"
    fi
  done < <(xcrun dwarfdump --uuid "$bin")
done
[ "$made" -gt 0 ] || { echo "no binaries in $dsym" >&2; exit 1; }
