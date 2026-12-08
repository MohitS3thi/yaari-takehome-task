#!/usr/bin/env bash
# Runs every test: SQL files (each in its own rolled-back transaction) and shell
# tests (concurrency, real COMMIT). Prints each PASS; exits 1 if anything failed.
# Usage: docker compose exec db bash /tests/run.sh
set -u
export PGUSER=postgres PGDATABASE=yaari
passed=0
failed_files=()

for f in /tests/[0-9]*.sql /tests/[0-9]*.sh; do
  echo "== $(basename "$f")"
  if [[ $f == *.sql ]]; then
    out=$(psql -X -q -v ON_ERROR_STOP=1 -f "$f" 2>&1); rc=$?
  else
    out=$(bash "$f" 2>&1); rc=$?
  fi
  echo "$out" | grep -o 'PASS: .*' | sed 's/^/   /'
  passed=$((passed + $(echo "$out" | grep -c 'PASS: ')))
  if [ $rc -ne 0 ]; then
    failed_files+=("$(basename "$f")")
    echo "   FAILED:"
    echo "$out" | grep -E 'ERROR|FAIL' | sed 's/^/   /'
  fi
done

echo
echo "$passed checks passed."
if [ ${#failed_files[@]} -gt 0 ]; then
  echo "FAILED files: ${failed_files[*]}"
  exit 1
fi
echo "All test files passed."
