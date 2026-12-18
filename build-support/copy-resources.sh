#!/bin/sh
# Copy a resource directory into a bundle. Nib bundles keep only the compiled
# keyedobjects.nib that AppKit loads; Interface Builder's designable.nib,
# classes.nib and info.nib are editing sources and stay out of the product.
set -e
src="$1"; dest="$2"
mkdir -p "$dest"
rsync -a --delete-excluded \
	--exclude 'designable.nib' --exclude 'classes.nib' --exclude 'info.nib' \
	--exclude '*.xib' --exclude '.DS_Store' --exclude 'Info.plist' \
	"$src"/ "$dest"/
