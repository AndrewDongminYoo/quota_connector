#!/usr/bin/env bash
set -euo pipefail

if [ "$#" -ne 2 ] || [[ ! "$1" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "Usage: bash tool/generate_codex_schemas.sh VERSION OUTPUT_DIR" >&2
  exit 2
fi

version=$1
output_dir=$2
generator=${CODEX_SCHEMA_BIN:-codex}
scratch=$(mktemp -d)
trap 'rm -r "$scratch"' EXIT
export CODEX_HOME="$scratch/home"
mkdir "$CODEX_HOME"

if [ "$("$generator" --version)" != "codex-cli $version" ]; then
  echo "Expected codex-cli $version" >&2
  exit 1
fi

"$generator" app-server generate-json-schema --out "$scratch/stable"
"$generator" app-server generate-json-schema --experimental --out "$scratch/experimental"

for mode in stable experimental; do
  for schema in GetAccountRateLimitsResponse GetAccountResponse; do
    file="$scratch/$mode/v2/$schema.json"
    test -s "$file"
    if grep -Eq '(/Users/|/home/|/Volumes/|/private/var/|/tmp/|[A-Za-z]:\\\\Users\\\\)' "$file"; then
      echo "$mode/$schema.json contains a machine-specific path" >&2
      exit 1
    fi
  done
done

for mode in stable experimental; do
  mkdir -p "$output_dir/$mode"
  for schema in GetAccountRateLimitsResponse GetAccountResponse; do
    cp "$scratch/$mode/v2/$schema.json" "$output_dir/$mode/$schema.json"
  done
done
printf '%s\n' "$version" > "$output_dir/version.txt"
