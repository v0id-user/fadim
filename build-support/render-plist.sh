#!/bin/sh
# Fill Xcode-style placeholders in an Info.plist.
#   render-plist.sh SRC DEST NAME BUNDLE_ID [VERSION] [BUILD]
set -e
src="$1"; dest="$2"; name="$3"; ident="$4"; version="${5:-1.0}"; build="${6:-1}"
sed -e "s/\${EXECUTABLE_NAME}/$name/g; s/\$(EXECUTABLE_NAME)/$name/g" \
    -e "s/\${PRODUCT_NAME}/$name/g; s/\$(PRODUCT_NAME)/$name/g" \
    -e "s/\${PRODUCT_BUNDLE_IDENTIFIER}/$ident/g; s/\$(PRODUCT_BUNDLE_IDENTIFIER)/$ident/g" \
    -e "s/\${FADIM_VERSION}/$version/g; s/\${FADIM_BUILD}/$build/g" \
    "$src" > "$dest.tmp"
plutil -lint -s "$dest.tmp"
mv -f "$dest.tmp" "$dest"
