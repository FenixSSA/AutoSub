#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export TMPDIR="$PWD/build/tmp"
mkdir -p "$TMPDIR" build/fixtures/speakers
speak() {
    local output="build/fixtures/speakers/$1.aiff"
    say -v "$2" -o "$output" "$3"
    afinfo "$output" | awk '/audio bytes:/ { if ($3 < 1000) exit 1; found=1 } END { if (!found) exit 1 }'
}
a='Daniel (Английский (Британия))'
b=Samantha
c=Karen
speak turn1 "$a" 'The station is just over the bridge, and our train leaves in twenty minutes.'
speak turn2 "$b" 'I already bought the tickets for all three of us. Can you see the entrance?'
speak turn3 "$a" 'Look to your left. There is a small green sign next to the coffee shop.'
speak turn4 "$c" 'Our train is delayed by half an hour. We have plenty of time to get some coffee.'
speak turn5 "$b" 'That sounds wonderful. Would you like a cup of tea instead?'
speak turn6 "$c" 'Thank you, but I would rather have a glass of cold water and a sandwich.'
speak turn7 "$a" 'Which one?'
speak turn8 "$b" 'The red one.'
speak turn9 "$c" 'Wait a second.'
speak turn10 "$a" 'Are you sure?'
speak turn11 "$c" 'Almost.'
speak turn12 "$b" 'Yes, let’s go.'
