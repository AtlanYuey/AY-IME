#!/usr/bin/env bash
# Puts the packages of release/packages.json into a folder: the ones that were built and tested
# in the runs named there, not new ones. Uses what the folder already has.
#   collect.sh <folder>        needs gh with access to the artifacts (GH_TOKEN, GITHUB_REPOSITORY)
set -euo pipefail
cd "$(dirname "$0")/../.."
out=$(realpath -m "$1"); mkdir -p "$out"
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
good() { [[ -f "$1" ]] && echo "$2  $1" | sha256sum --check --status; }

while IFS=$'\t' read -r name run artifact path sum signature; do
  if good "$out/$name" "$sum"; then echo "$name: there already"; continue; fi
  gh run download "$run" -R "$GITHUB_REPOSITORY" -n "$artifact" -D "$work/$artifact" </dev/null
  if [[ -n "$signature" ]]; then
    python3 tools/release/signature.py apply "$work/$artifact/$path" "$signature" "$out/$name"
  else
    mv "$work/$artifact/$path" "$out/$name"
  fi
  rm -rf "${work:?}/$artifact"
  good "$out/$name" "$sum" || { echo "::error::$name is not the tested file"; exit 1; }
  echo "$name: from run $run"
done < <(jq -r '.files[] | [.name, .run, .artifact, .path, .sha256, .signature // ""] | @tsv' release/packages.json)
