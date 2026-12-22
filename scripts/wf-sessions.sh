#!/bin/bash
#
# Claude Code sessions by project, and the way back after closing them all at
# once (a reboot). Usage, rules and environment: wf-sessions.py.
exec python3 -I -B "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/wf-sessions.py" "$@"
