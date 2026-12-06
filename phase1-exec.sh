#!/usr/bin/env bash
set -euo pipefail
DV=/home/agent/.config/term-llm/skills/dv/scripts
purpose=$1
shift
exec "$DV/dv-mini" task --resource container:qsql-topiclist --cpu 1 --ram-gib 1 \
  --purpose "qsql topic list: $purpose" -- \
  docker exec "$@"
