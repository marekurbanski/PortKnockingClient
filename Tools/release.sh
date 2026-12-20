#!/bin/bash
# Publishes a new version: tags the current commit and creates a GitHub release with the notes
# from CHANGELOG.md. The apps find new versions through GitHub releases.
#
# Before: change VERSION, describe the version in CHANGELOG.md ("## x.y - date"), commit and push.
# Run Windows/build.sh too, so Windows/Compiled has the new version.
# Needs the GitHub command line tool (brew install gh), logged in.
# Usage: ./Tools/release.sh              -> shows what will be published and asks
set -euo pipefail
cd "$(dirname "$0")/.."

die() { echo "ERROR: $*" >&2; exit 1; }
VERSION=$(tr -d ' \t\r\n' < VERSION)
[[ $VERSION =~ ^[0-9]+(\.[0-9]+)+$ ]] || die "invalid VERSION: '$VERSION'"
TAG="v$VERSION"

NOTES=$(awk -v v="$VERSION" '/^## /{ on = ($2 == v); next } on' CHANGELOG.md)
[[ -n ${NOTES//[[:space:]]/} ]] || die "CHANGELOG.md has no section for $VERSION"
[[ -z $(git status --porcelain) ]] || die "there are uncommitted changes"
git fetch -q --tags
[[ $(git rev-parse HEAD) == $(git rev-parse '@{u}') ]] || die "push your commits first (git push)"
if git rev-parse -q --verify "refs/tags/$TAG" >/dev/null && [[ $(git rev-parse "$TAG^{commit}") != $(git rev-parse HEAD) ]]; then
  die "tag $TAG already exists on another commit - increase VERSION"
fi
# The Windows app updates itself from Windows/Compiled, so the exe must be this version.
python3 - "$VERSION" <<'PY' || die "Windows/Compiled/PortKnocker.exe is another version - run Windows/build.sh"
import sys
sys.exit((sys.argv[1] + ".0.0").encode("utf-16-le") not in open("Windows/Compiled/PortKnocker.exe", "rb").read())
PY
echo "PortKnocker $VERSION ($(git log -1 --format='%h %s'))"
echo "$NOTES"
read -r -p "Publish $TAG on GitHub? [y/N] " answer
[[ $answer == [yY] ]] || exit 1

git tag "$TAG" 2>/dev/null || true
git push -q origin "$TAG"
gh release create "$TAG" --verify-tag --latest --title "PortKnocker $VERSION" --notes "$NOTES"
