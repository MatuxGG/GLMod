#!/usr/bin/env bash
# Daily job of the scheduled pipeline (CLAUDE.md §11.6): when the BepInEx feed has a newer
# AmongUs.GameLibs.Steam than GameVersion, prepares GLMod for it on a branch auto/among-us-<version>:
#   1. bumps GameVersion and the GLMod minor version (every place that must stay in sync);
#   2. lets Claude Code fix the code until the build and the unit tests pass (ci/game-update-prompt.md);
#   3. builds and tests again (the real gate, whatever Claude says), commits, pushes, opens a merge request
#      (draft when the build or the tests still fail). The push pipeline of the branch runs the
#      end-to-end test on the PC runner.
# Nothing is merged nor released: the merge and the tag stay manual.
#
# Variables (masked, protected): ANTHROPIC_API_KEY, GITLAB_BOT_TOKEN (project access token, api +
# write_repository, Maintainer: auto/among-us-* branches are protected).
# Optional: GAME_UPDATE_FORCE_VERSION (test the job on a given version), CLAUDE_MODEL,
# CLAUDE_MAX_TURNS, CLAUDE_MAX_BUDGET_USD.
set -euo pipefail

: "${ANTHROPIC_API_KEY:?ANTHROPIC_API_KEY is not set (masked CI variable)}"
: "${GITLAB_BOT_TOKEN:?GITLAB_BOT_TOKEN is not set (masked CI variable)}"

FEED="https://nuget.bepinex.dev/v3/package/amongus.gamelibs.steam/index.json"
API="$CI_API_V4_URL/projects/$CI_PROJECT_ID"
WORK="$CI_PROJECT_DIR/.game-update"
mkdir -p "$WORK"

log() { echo "[game-update] $*"; }

# --- 1. Is there a newer game version? ------------------------------------------------------------
current=$(sed -n 's:.*<GameVersion>\(.*\)</GameVersion>.*:\1:p' Directory.Build.props)
latest=${GAME_UPDATE_FORCE_VERSION:-$(curl -fsS "$FEED" | jq -r '.versions[]' | grep -E '^[0-9]+\.[0-9]+\.[0-9]+$' | sort -V | tail -1)}
log "GameVersion $current, latest AmongUs.GameLibs.Steam $latest"

if [ -z "${GAME_UPDATE_FORCE_VERSION:-}" ] && [ "$(printf '%s\n%s\n' "$current" "$latest" | sort -V | tail -1)" = "$current" ]; then
    log "Up to date, nothing to do."
    exit 0
fi

branch="auto/among-us-$latest"
remote="https://bot:${GITLAB_BOT_TOKEN}@${CI_SERVER_HOST}/${CI_PROJECT_PATH}.git"
if git ls-remote --exit-code --heads "$remote" "$branch" >/dev/null 2>&1; then
    log "Branch $branch already exists: this version was already proposed (delete the branch to start again)."
    exit 0
fi

# Interop of the current version, for Claude to compare with the new one (fast: cached).
dotnet build GLMod/GLMod.csproj -c Debug >/dev/null 2>&1 || true
old_interop="$XDG_CONFIG_HOME/.bepinex/game-libs/AmongUs.GameLibs.Steam/$current/interop"

# --- 2. Version bumps ------------------------------------------------------------------------------
git config user.name "GLMod game update"
git config user.email "glmod-bot@noreply.gitlab.goodloss.fr"
git checkout -q -B "$branch"

old_mod=$(sed -n 's:.*<Version>\(.*\)</Version>.*:\1:p' GLMod/GLMod.csproj)
IFS=. read -r major minor _ <<<"$old_mod"
new_mod="$major.$((minor + 1)).0"
today=$(date -u +%Y-%m-%d)
log "GLMod $old_mod -> $new_mod"

sed -i "s|<GameVersion>$current</GameVersion>|<GameVersion>$latest</GameVersion>|" Directory.Build.props
sed -i "s|<Version>$old_mod</Version>|<Version>$new_mod</Version>|" GLMod/GLMod.csproj
sed -i "s|public const string Version = \"$old_mod\";|public const string Version = \"$new_mod\";|" GLMod/GLMod.cs
sed -i -e "s|badge/GLMod-v$old_mod-blue|badge/GLMod-v$new_mod-blue|" -e "s/^| $current\( *\)|/| $latest\1|/" README.md
sed -i -e "s|(currently \`$current\`|(currently \`$latest\`|" \
       -e "s|\*\*Current version\*\*: \`$old_mod\`|**Current version**: \`$new_mod\`|" \
       -e "s|^\*Last updated: .* — GLMod version .*\*$|*Last updated: $today — GLMod version $new_mod.*|" CLAUDE.md

grep -q "<GameVersion>$latest<" Directory.Build.props && grep -q "<Version>$new_mod<" GLMod/GLMod.csproj \
    && grep -q "Version = \"$new_mod\"" GLMod/GLMod.cs && grep -q "GLMod-v$new_mod-blue" README.md \
    || { log "A version bump did not apply (format of a file changed?)"; git diff; exit 1; }

# --- 3. Build and tests before Claude --------------------------------------------------------------
build_and_test() {
    local out="$1"
    if dotnet build GLMod.sln -c Debug >"$out" 2>&1 && dotnet test GLMod.Tests/GLMod.Tests.csproj -c Debug --no-build >>"$out" 2>&1; then
        echo pass
    else
        echo fail
    fi
}
before=$(build_and_test "$WORK/before.log")
log "Build and tests on $latest before Claude: $before"

# --- 4. Claude Code ----------------------------------------------------------------------------------
new_interop="$XDG_CONFIG_HOME/.bepinex/game-libs/AmongUs.GameLibs.Steam/$latest/interop"
sed -e "s|{{OLD_VERSION}}|$current|g" -e "s|{{NEW_VERSION}}|$latest|g" -e "s|{{GLMOD_VERSION}}|$new_mod|g" \
    -e "s|{{OLD_INTEROP}}|$old_interop|g" -e "s|{{NEW_INTEROP}}|$new_interop|g" \
    -e "s|{{BEFORE_STATUS}}|$before|g" -e "s|{{BEFORE_LOG}}|$WORK/before.log|g" \
    ci/game-update-prompt.md >"$WORK/prompt.md"

# Claude only gets what it needs. On main (protected) the job also receives the protected variables of
# the good-loss group (SSH_PRIVATE_KEY of the deployments, bastion...): Claude runs with an empty
# environment plus a whitelist, and the files of file-type variables are deleted first.
while IFS='=' read -r name value; do
    case "$name" in CI_*|GITLAB_*|FF_*) continue ;; esac
    case "$value" in "${CI_PROJECT_DIR}.tmp/"*|"${CI_BUILDS_DIR:-/builds}/"*.tmp/*) [ -f "$value" ] && rm -f "$value" && log "Removed the file of variable $name for Claude" ;; esac
done < <(env)

env -i PATH="$PATH" HOME="$HOME" LANG=C.UTF-8 TERM=dumb \
    ANTHROPIC_API_KEY="$ANTHROPIC_API_KEY" NUGET_PACKAGES="$NUGET_PACKAGES" XDG_CONFIG_HOME="$XDG_CONFIG_HOME" \
    DOTNET_CLI_TELEMETRY_OPTOUT=1 DOTNET_NOLOGO=1 CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1 DISABLE_AUTOUPDATER=1 \
    claude -p "$(cat "$WORK/prompt.md")" \
    --model "${CLAUDE_MODEL:-opus}" \
    --permission-mode acceptEdits \
    --permission-prompts none \
    --allowedTools "Read Edit Write Glob Grep Bash(dotnet *) Bash(ilspycmd *) Bash(git diff *) Bash(git status *) Bash(git log *) Bash(ls *) Bash(find *) Bash(grep *)" \
    --max-turns "${CLAUDE_MAX_TURNS:-150}" \
    --max-budget-usd "${CLAUDE_MAX_BUDGET_USD:-20}" \
    --output-format json >"$WORK/claude.json" || log "Claude Code exited with an error (see claude.json)"

claude_result=$(jq -r '.result // "(no result)"' "$WORK/claude.json" 2>/dev/null || echo "(unreadable claude.json)")
claude_cost=$(jq -r '.total_cost_usd // empty' "$WORK/claude.json" 2>/dev/null || true)

# Claude must not change what this script owns.
git checkout -q HEAD -- .gitlab-ci.yml ci/ 2>/dev/null || true

# --- 5. The real gate --------------------------------------------------------------------------------
after=$(build_and_test "$WORK/after.log")
log "Build and tests after Claude: $after"
summary=$(grep -E "Passed!|Failed!| error " "$WORK/after.log" | sed 's/\[\/builds.*//' | sort -u | head -30 || true)

# --- 6. Commit, push, merge request ----------------------------------------------------------------
git add -A -- . ':!.game-update' ':!.cache'
git commit -q -F - <<EOF
feat: Among Us $latest (GameVersion $current -> $latest); bump to $new_mod

Prepared by the daily game update job (ci/game-update.sh) with Claude Code.
Build and unit tests: $after.
EOF
git push -q "$remote" "HEAD:refs/heads/$branch"

title="Among Us $latest: GLMod $new_mod"
[ "$after" = pass ] || title="Draft: $title"
{
    echo "Automatic update for **Among Us $latest** (\`GameVersion\` $current → $latest), GLMod $old_mod → **$new_mod**."
    echo
    echo "| | Result |"
    echo "|---|---|"
    echo "| Build + unit tests before Claude | $before |"
    echo "| Build + unit tests after Claude | **$after** |"
    echo "| Claude Code cost | ${claude_cost:+\$$claude_cost} |"
    echo
    echo "## Claude Code"
    echo
    echo "$claude_result"
    echo
    echo "## Build and tests"
    echo
    echo '```'
    echo "$summary"
    echo '```'
    echo
    echo "## Before merging"
    echo
    echo "- [ ] End-to-end test: job \`e2e\` of the branch pipeline (PC runner), or \`GLMod.TestHarness/run-e2e.ps1\` by hand."
    echo "- [ ] Changes reviewed (CLAUDE.md updated where needed)."
    echo "- [ ] BepInEx: does this game version need a new BepInEx (Unity version, 32/64-bit)? Manual case, CLAUDE.md §11.6."
    echo
    echo "After the merge: tag \`$new_mod\` on main, the \`release\` job publishes the GitHub pre-release."
} >"$WORK/mr.md"

jq -n --arg source "$branch" --arg target "$CI_DEFAULT_BRANCH" --arg title "$title" --rawfile description "$WORK/mr.md" \
    '{source_branch: $source, target_branch: $target, title: $title, description: $description, remove_source_branch: true}' \
    | curl -fsS -X POST -H "PRIVATE-TOKEN: $GITLAB_BOT_TOKEN" -H "Content-Type: application/json" --data @- "$API/merge_requests" \
    | jq -r '"Merge request: " + .web_url'
