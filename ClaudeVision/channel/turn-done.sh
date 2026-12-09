#!/bin/bash
# Stop hook: tells the channel server which phone message the turn that just ended was answering.
# Claude Code passes hook details as JSON on stdin; the message id is read from the transcript.
transcript=$(sed -n 's/.*"transcript_path": *"\([^"]*\)".*/\1/p')
[ -f "$transcript" ] || exit 0
# The last few megabytes are enough: one turn holds at most one camera frame
id=$(tail -c 3000000 "$transcript" | grep -o 'message_id=\\"[^\\]*' | tail -1 | cut -d'"' -f2)
[ -n "$id" ] || exit 0
curl -s -m 2 -X POST "http://127.0.0.1:${VISIONCLAUDE_PORT:-18790}/turn-done?id=$id" >/dev/null 2>&1
exit 0
