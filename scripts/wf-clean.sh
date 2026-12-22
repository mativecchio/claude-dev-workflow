#!/bin/bash
#
# The worktrees tickets left behind, and which of them are merged. Usage, rules
# and output: wf-clean.py.
exec python3 -I -B "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/wf-clean.py" "$@"
