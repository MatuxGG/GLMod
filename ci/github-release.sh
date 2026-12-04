#!/usr/bin/env bash
# Job `release` (tag X.Y.Z, CLAUDE.md §11.3): publishes the GitHub release of the tag as a **pre-release**,
# with the GLMod.dll built and tested by the `test` job of the same pipeline. Promoting it to "latest"
# stays a manual decision (goodloss.fr links releases/latest; older Among Us Ranked clients compare the
# hash of GLMod with checksum_glmod).
#
# Release notes: the message of the annotated tag (git tag -a X.Y.Z), otherwise the commit subjects since
# the previous tag. Variable (masked, protected; tags X.Y.Z are protected): GITHUB_RELEASE_TOKEN,
# fine-grained token of MatuxGG/GLMod with Contents: read and write.
set -euo pipefail

: "${GITHUB_RELEASE_TOKEN:?GITHUB_RELEASE_TOKEN is not set (masked CI variable)}"
REPO="MatuxGG/GLMod"
TAG="$CI_COMMIT_TAG"
DLL="GLMod/bin/Debug/net6.0/GLMod.dll"
gh() { curl -fsS -H "Authorization: Bearer $GITHUB_RELEASE_TOKEN" -H "Accept: application/vnd.github+json" -H "X-GitHub-Api-Version: 2022-11-28" "$@"; }
log() { echo "[release] $*"; }

# The three versions that must match (CLAUDE.md §16)
csproj=$(sed -n 's:.*<Version>\(.*\)</Version>.*:\1:p' GLMod/GLMod.csproj)
code=$(sed -n 's:.*public const string Version = "\(.*\)";.*:\1:p' GLMod/GLMod.cs)
badge=$(sed -n 's:.*badge/GLMod-v\([0-9.]*\)-blue.*:\1:p' README.md)
if [ "$csproj" != "$TAG" ] || [ "$code" != "$TAG" ] || [ "$badge" != "$TAG" ]; then
    log "Tag $TAG but csproj $csproj, GLMod.Version $code, README badge $badge: fix the versions and tag again."
    exit 1
fi
test -f "$DLL" || { log "$DLL missing (artifact of the test job)"; exit 1; }

# GitLab is the reference; its push mirror brings the tag to GitHub, usually within a minute.
for i in $(seq 1 40); do
    if gh "https://api.github.com/repos/$REPO/git/ref/tags/$TAG" >/dev/null 2>&1; then break; fi
    [ "$i" -eq 40 ] && { log "Tag $TAG still not on GitHub after 20 minutes: check the push mirror of GitLab."; exit 1; }
    log "Waiting for the mirror to push $TAG to GitHub ($i/40)"; sleep 30
done

if gh "https://api.github.com/repos/$REPO/releases/tags/$TAG" >/dev/null 2>&1; then
    log "A GitHub release already exists for $TAG: nothing done."
    exit 0
fi

git fetch -q --tags origin 2>/dev/null || true
notes=$(git tag -l --format='%(contents)' "$TAG" | sed '/^-----BEGIN PGP SIGNATURE-----/,$d')
if [ -z "$(echo "$notes" | tr -d '[:space:]')" ] || [ "$(git cat-file -t "$TAG")" != tag ]; then
    previous=$(git describe --tags --abbrev=0 "$TAG^" 2>/dev/null || true)
    notes="## Changes"$'\n\n'"$(git log --no-merges --format='- %s' ${previous:+$previous..}"$TAG")"
fi

release=$(jq -n --arg tag "$TAG" --arg body "$notes" \
    '{tag_name: $tag, name: $tag, body: $body, draft: false, prerelease: true}' \
    | gh -X POST "https://api.github.com/repos/$REPO/releases" --data @-)
id=$(echo "$release" | jq -r '.id')
url=$(echo "$release" | jq -r '.html_url')

gh -X POST -H "Content-Type: application/octet-stream" --data-binary @"$DLL" \
    "https://uploads.github.com/repos/$REPO/releases/$id/assets?name=GLMod.dll" | jq -r '"Asset: " + .browser_download_url'
log "Pre-release published: $url (promote it to latest on GitHub when ready)."
