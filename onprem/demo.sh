#!/usr/bin/env bash
# onprem/demo.sh - the live demo, one numbered step at a time. Run without arguments for the list.
exec python3 "$(dirname "$0")/demo/demo.py" "$@"
