#!/bin/sh
# Copy the application's resources into Fadim.app/Contents/Resources.
#
# Resources/ is copied as it is. Every plugin directory under Plugins/ also
# carries resources (nibs, plists, images) next to its sources, or in a
# Resources folder of its own; those land in the same Resources folder, as
# Xcode's resources phase flattened them.
# Nib bundles keep only the compiled keyedobjects.nib that AppKit loads.
set -e
dest="$1"
mkdir -p "$dest"

excludes="--exclude designable.nib --exclude classes.nib --exclude info.nib --exclude *.xib --exclude .DS_Store"

# shellcheck disable=SC2086
rsync -a $excludes --exclude /Info.plist --exclude /Fadim.entitlements Resources/ "$dest"/

for plugin in Plugins/*/; do
	# shellcheck disable=SC2086
	rsync -a $excludes --exclude '*.h' --exclude '*.m' --exclude '*.pch' --exclude /Resources/ "$plugin" "$dest"/
	if [ -d "${plugin}Resources" ]; then
		# shellcheck disable=SC2086
		rsync -a $excludes "${plugin}Resources/" "$dest"/
	fi
done

