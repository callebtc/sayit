#!/bin/sh
set -eu

project_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
catalog="$project_root/Sources/SayItCore/Resources/ModelCatalog.json"

plutil -lint "$project_root/Config/Info.plist"
plutil -lint "$project_root/Config/SayIt.entitlements"
plutil -lint "$project_root/Config/SayItAgent.entitlements"
plutil -lint "$project_root/Config/SayItAgent-Info.plist"
# Without this text macOS cannot explain the permission for lowering other audio.
plutil -extract NSAudioCaptureUsageDescription raw \
    "$project_root/Config/SayItAgent-Info.plist" >/dev/null
python3 -m json.tool "$catalog" >/dev/null
echo "Catalog and bundle metadata are valid."
