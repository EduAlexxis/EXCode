#!/bin/sh
# The preview extension's entry point, written by the build because the macro that binds it to the app takes the app's
# identifier only as a literal.
cat > "$SCRIPT_OUTPUT_FILE_0" <<SWIFT
// Written by scripts/write-preview-host.sh. Don't edit.
import ExtensionFoundation
import ExtensionKit

@main
struct PreviewHost: AppExtension {
    @AppExtensionPoint.Bind
    var boundExtensionPoint: AppExtensionPoint {
        AppExtensionPoint.Identifier(host: "$APP_ID", name: "excode-preview")
    }

    var configuration: AppExtensionSceneConfiguration { previewScene }
}
SWIFT
