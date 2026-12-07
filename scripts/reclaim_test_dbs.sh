#!/usr/bin/env bash
# Report (default) or drop (--drop) the per-worktree test databases whose
# worktree is gone. Only databases whose COMMENT mark names a worktree of THIS
# clone are in scope. Liveness is `git worktree list --porcelain` minus
# prunable entries, never a directory test.
set -euo pipefail

mode=report
[ "${1:-}" = "--drop" ] && mode=drop

export PGUSER="${PGUSER:-postgres}" PGHOST="${PGHOST:-localhost}" PGPASSWORD="${PGPASSWORD:-postgres}"

clone=$(git rev-parse --path-format=absolute --git-common-dir) || { echo "reclaim: not in a git repo, refusing" >&2; exit 1; }

# 1. Enumerate resources first...
dbs=$(psql -d postgres -AtF $'\t' -c "
  select datname, shobj_description(oid, 'pg_database')
  from pg_database
  where shobj_description(oid, 'pg_database') like 'pipeline-worktree;%'")

# 2. ...then the live set.
live=$(git worktree list --porcelain | awk '
  /^worktree / { if (path != "" && !prunable) print path; path = substr($0, 10); prunable = 0 }
  /^prunable/  { prunable = 1 }
  END          { if (path != "" && !prunable) print path }')
[ -n "$live" ] || { echo "reclaim: empty live worktree set, refusing" >&2; exit 1; }

considered=0 in_scope=0 alive=0 dead=0 dead_names=()
while IFS=$'\t' read -r name mark; do
  [ -n "$name" ] || continue
  considered=$((considered + 1))
  mark_clone=${mark#*;clone=}; mark_clone=${mark_clone%%;path=*}
  mark_path=${mark#*;path=}
  [ "$mark_clone" = "$clone" ] || continue
  in_scope=$((in_scope + 1))
  if printf '%s\n' "$live" | grep -Fxq -- "$mark_path"; then
    alive=$((alive + 1)); echo "live  $name  $mark_path"
  else
    dead=$((dead + 1)); dead_names+=("$name"); echo "dead  $name  $mark_path"
  fi
done <<< "$dbs"

echo "considered=$considered in_scope=$in_scope live=$alive dead=$dead"

if [ "$mode" = drop ]; then
  for name in "${dead_names[@]+"${dead_names[@]}"}"; do
    psql -d postgres -qc "drop database if exists \"$name\" with (force)" && echo "dropped $name"
  done
fi
