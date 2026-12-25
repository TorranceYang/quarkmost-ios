#!/bin/zsh
# Archive and upload to TestFlight, using the next build number.
# CURRENT_PROJECT_VERSION in the project is the last build uploaded. It goes up by one after each
# successful upload and never resets, even when the version changes; commit the change afterwards.
set -e
cd "$(dirname "$0")/.."
project=Quarkmost.xcodeproj/project.pbxproj
last=$(sed -nE 's/.*CURRENT_PROJECT_VERSION = ([0-9]+);.*/\1/p' $project | sort -n | tail -1)
next=$((last + 1))
archive=build/Quarkmost-$next.xcarchive
mkdir -p build
cat > build/ExportOptions.plist <<'P'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>method</key><string>app-store-connect</string>
<key>destination</key><string>upload</string>
<key>signingStyle</key><string>automatic</string>
<key>manageAppVersionAndBuildNumber</key><false/>
</dict></plist>
P
echo "Archiving build $next (log: build/archive.log)"
xcodebuild -project Quarkmost.xcodeproj -scheme Quarkmost -configuration Release \
  -destination generic/platform=iOS -archivePath $archive -allowProvisioningUpdates \
  CURRENT_PROJECT_VERSION=$next archive > build/archive.log 2>&1 \
  || { grep -E "error:" build/archive.log | sort -u | head -20; echo "Archive failed."; exit 1; }
echo "Uploading build $next (log: build/export.log)"
xcodebuild -exportArchive -archivePath $archive -exportOptionsPlist build/ExportOptions.plist \
  -exportPath build/export -allowProvisioningUpdates > build/export.log 2>&1 \
  || { grep -iE "error" build/export.log | sort -u | head -20; echo "Upload failed."; exit 1; }
sed -i '' -E "s/CURRENT_PROJECT_VERSION = [0-9]+;/CURRENT_PROJECT_VERSION = $next;/" $project
echo "Uploaded build $next. Commit the new build number."
