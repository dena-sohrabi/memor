#!/bin/zsh
# Offline Swift checks, using the app sources without UIKit, a key or a simulator.
set -euo pipefail
here=${0:A:h}
pal=$here:h:h/StudyNotes/StudyPal
work=$(mktemp -d /tmp/memor-pal-checks.XXXXXX)
trap 'rm -rf "$work"' EXIT
extract_type() {
  awk -v name=$1 '$0 ~ "^(struct|enum) " name "[ :{]" { on = 1 } on { print } on && /^}$/ { exit }' "$2"
}
{
  print 'import Foundation
import CoreGraphics'
  extract_type PalResampler "$pal/PalLocalSpeech.swift"
  extract_type PalStepScanner "$pal/PalLesson.swift"
  extract_type PalSpot "$pal/PalPageSupport.swift"
  extract_type PalMemory "$pal/StudyPalMemory.swift"
} > "$work/Types.swift"
xcrun swiftc -swift-version 6 -O "$work/Types.swift" "$pal"/{PalGPTContext,PalMemorySearch,PalEffortJudge,PalQuestion,PalVoiceTranscript,PalLessonClock,PalMotionPath,PalSpeechStyle}.swift "$here/main.swift" -o "$work/check"
"$work/check"
