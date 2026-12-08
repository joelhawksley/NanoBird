#!/bin/sh
set -eu
source_models="$SRCROOT/Resources/Models"
destination="$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH/Models"
/usr/bin/env python3 "$SRCROOT/tools/check_assets.py" "$source_models"
mkdir -p "$destination"
for model in Acoustic Metadata; do
    xcrun coremlcompiler compile "$source_models/$model.mlpackage" "$destination" \
        --platform watchOS --deployment-target "$WATCHOS_DEPLOYMENT_TARGET"
done
for asset in labels.txt frontend.json mel0.bin mel1.bin hann0.bin hann1.bin manifest.json; do
    cp "$source_models/$asset" "$destination/$asset"
done
cp "$SRCROOT/MODEL-NOTICE.md" "$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH/"
cp "$SRCROOT/Resources/CC-BY-NC-SA-4.0.txt" "$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH/"
