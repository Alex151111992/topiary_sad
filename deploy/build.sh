#!/usr/bin/env bash
# Builds the deployable artifact from site/.
#   deploy/build.sh <revision> <out-dir>
# Output: <out-dir>/topiary-site-<rev7>.tar.gz containing
#   site/       files to publish (cache-busting ?v= set to the revision)
#   MANIFEST    relative paths of every file under site/, one per line
#   SHA256SUMS  checksums for MANIFEST entries (relative to site/)
#   REVISION    full git revision
set -euo pipefail

rev=${1:?usage: build.sh <revision> <out-dir>}
out=${2:?usage: build.sh <revision> <out-dir>}
[[ $rev =~ ^[0-9a-f]{7,40}$ ]] || { echo "revision must be a git sha" >&2; exit 2; }
short=${rev:0:7}
mkdir -p "$out"
out=$(cd "$out" && pwd)   # absolute: the script changes directory below

root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

cp -R "$root/site" "$work/site"

# Every local .css/.js link gets ?v=<rev7>, replacing any hand-written version.
# shellcheck disable=SC2016  # $1/$2 are perl captures
find "$work/site" -maxdepth 1 -name '*.html' -print0 |
  xargs -0 perl -pi -e 's{\b(href|src)="((?!https?:|//)[^"?#]+\.(?:css|js))(?:\?v=[^"]*)?"}{$1="$2?v='"$short"'"}g'

cd "$work/site"
# File names end up in shell loops on the server: reject anything surprising.
bad=$(find . -type f \( -name '*[[:cntrl:]]*' -o -name '-*' \) -print)
[[ -z $bad ]] || { echo "unsupported file names:" >&2; echo "$bad" >&2; exit 1; }
if [[ -n $(find . ! -type f ! -type d) ]]; then
  echo "site/ must contain only regular files and directories" >&2; exit 1
fi
find . -type d -exec chmod 755 {} +
find . -type f -exec chmod 644 {} +

LC_ALL=C find . -type f | sed 's|^\./||' | LC_ALL=C sort > ../MANIFEST
tr '\n' '\0' < ../MANIFEST | xargs -0 sha256sum > ../SHA256SUMS
echo "$rev" > ../REVISION

tarball="$out/topiary-site-$short.tar.gz"
tar -C "$work" --owner=0 --group=0 --numeric-owner -czf "$tarball" site MANIFEST SHA256SUMS REVISION
echo "built $tarball ($(wc -l < ../MANIFEST) files)"
