#!/usr/bin/env bash
set -euo pipefail

# All platform workflows share one draft release per version. Draft releases can
# temporarily expose an `untagged-*` tag through the API, so resolve them by
# release id and restore the intended tag before uploading.
if (( $# < 2 )); then
  echo "Usage: $0 <x.y.z> <asset> [asset ...]" >&2
  exit 2
fi

version=$1
shift
assets=("$@")
repo=${GITHUB_REPOSITORY:?GITHUB_REPOSITORY is required}
tag="v$version"
title="DwoAgent $version"
notes=$(printf 'DwoAgent %s.\n\nDraft build. Publish only after all Windows, macOS, and Linux assets are present.' "$version")

[[ $repo =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] || {
  echo "Invalid GITHUB_REPOSITORY: $repo" >&2
  exit 1
}
[[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || {
  echo "Invalid version: $version" >&2
  exit 1
}
for asset in "${assets[@]}"; do
  [[ -s $asset ]] || { echo "Missing or empty asset: $asset" >&2; exit 1; }
  name=$(basename "$asset")
  [[ $name =~ ^[A-Za-z0-9._-]+$ ]] || { echo "Unsafe asset name: $name" >&2; exit 1; }
done

find_release() {
  gh api "repos/$repo/releases?per_page=100" \
    --jq "[.[] | select(.tag_name == \"$tag\" or (.draft and .name == \"$title\"))]
     | if length == 0 then empty
       elif length == 1 then .[0].id
       else error(\"multiple matching releases\")
       end"
}

release_id=$(find_release)
if [[ -z $release_id ]]; then
  # The tag does not exist in this workflow repository yet; GitHub creates it at
  # the default branch head, so the release source archive stays workflow-only.
  if ! release_id=$(gh api -X POST "repos/$repo/releases" \
    -f tag_name="$tag" -f name="$title" -f body="$notes" \
    -F draft=true -F prerelease=false --jq .id); then
    sleep 2
    release_id=$(find_release)
  fi
fi
[[ $release_id =~ ^[0-9]+$ ]] || { echo 'Could not resolve the draft release.' >&2; exit 1; }

draft=$(gh api "repos/$repo/releases/$release_id" --jq .draft)
[[ $draft == true ]] || {
  echo "Release $tag is already published; refusing to turn it back into a draft." >&2
  exit 1
}

gh api -X PATCH "repos/$repo/releases/$release_id" \
  -f tag_name="$tag" -f name="$title" -f body="$notes" \
  -F draft=true -F prerelease=false >/dev/null
gh release upload "$tag" "${assets[@]}" --repo "$repo" --clobber

for asset in "${assets[@]}"; do
  name=$(basename "$asset")
  expected_size=$(stat -c '%s' "$asset")
  gh api "repos/$repo/releases/$release_id/assets?per_page=100" \
    --jq "[.[] | select(.name == \"$name\")]
     | if length == 1 and .[0].state == \"uploaded\" and .[0].size == $expected_size
       then .[0].name
       else error(\"asset was not uploaded completely\")
       end"
done

gh api "repos/$repo/releases/$release_id" \
  --jq '"Draft release: \(.html_url) (\(.assets | length) assets)"'
