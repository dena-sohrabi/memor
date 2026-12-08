#!/bin/zsh
# Renders the study pal's handwriting into PNGs to look at on the Mac,
# without building the app or using the iPad: English, Persian and mixed
# writing at the sizes she writes, her pen at each size, the Persian fonts
# she could trace from, and how wide her notes come out.
#
# It builds the app's own PalInk.swift and PalGlyphTracer.swift (and the
# few pieces they borrow) for the Mac, with AppKit standing in for UIKit
# (Shims.swift). Nothing in the app, the iPad or anyone's notes is touched.
#
#   Tools/InkRender/render.sh [output folder]   (default /tmp/ink-render)
set -euo pipefail
here=${0:A:h}
repo=${here:h:h}
pal=$repo/StudyNotes/StudyPal
out=${1:-/tmp/ink-render}
build=$(mktemp -d /tmp/ink-render-build.XXXXXX)

# The app's files as they are, with AppKit for UIKit.
sed 's/^import UIKit$/import AppKit/' $pal/PalInk.swift > $build/PalInk.swift
cp $pal/PalGlyphTracer.swift $build/

# The types PalInk borrows from other files, cut out of them whole.
block() {
  awk -v name=$1 '$0 ~ "^(struct|enum|final class) " name "[ :{]" { on = 1 } on { print } on && /^}$/ { on = 0 }' $2
}
{
  print "import AppKit\nimport PencilKit\nimport Synchronization\n"
  for name in PalStrokeKey PalInkGroup PalInkReading PalClearance PalWritingWidth PalFlow; do
    block $name $pal/PalPageSupport.swift
  done
  block PalColor $pal/PalTools.swift
} > $build/Borrowed.swift

cp $here/*.swift $build/
xcrun swiftc -O -swift-version 5 -target arm64-apple-macos15.0 -module-name InkRender \
  -o $build/inkrender $build/*.swift
mkdir -p $out
$build/inkrender $out
rm -rf $build
echo "Wrote $out"
