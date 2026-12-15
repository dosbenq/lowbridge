#!/bin/zsh
# Runs the checks of the spoken-prompt functions (VoicePrompts.swift) on the Mac.
set -euo pipefail
D=${0:A:h:h}/Lowbridge; T=$(mktemp -d)
cp $D/Lowbridge/VoicePrompts.swift $T/VoicePrompts.swift; cp $D/Tests/voice_prompts_test.swift $T/main.swift
swiftc -o $T/t $T/VoicePrompts.swift $T/main.swift 2>&1 | grep -v warning || true
$T/t
