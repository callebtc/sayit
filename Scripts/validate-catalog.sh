#!/bin/sh
set -eu

project_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
catalog="$project_root/Sources/SayItCore/Resources/ModelCatalog.json"

plutil -lint "$project_root/Config/Info.plist"
plutil -lint "$project_root/Config/SayIt.entitlements"
plutil -lint "$project_root/Config/SayItAgent.entitlements"
plutil -lint "$project_root/Config/SayItAgent-Info.plist"
# Without this text macOS refuses system audio access without prompting. It
# reads the app's copy because the agent is embedded in the app.
for info_plist in Info.plist SayItAgent-Info.plist; do
    plutil -extract NSAudioCaptureUsageDescription raw \
        "$project_root/Config/$info_plist" >/dev/null
done
python3 -m json.tool "$catalog" >/dev/null
echo "Catalog and bundle metadata are valid."
