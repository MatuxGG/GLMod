Among Us was updated. You are running unattended in the GitLab CI of GLMod (daily game update job, `ci/game-update.sh`): nobody will answer questions, and your final answer becomes the description of the merge request.

## Situation

- `GameVersion` in `Directory.Build.props` was just bumped from `{{OLD_VERSION}}` to `{{NEW_VERSION}}`: the game libraries now come from the `AmongUs.GameLibs.Steam` `{{NEW_VERSION}}` NuGet package (CLAUDE.md §1.4).
- The GLMod version was bumped to `{{GLMOD_VERSION}}` in every place that must stay in sync. Do not change it, nor `Directory.Build.props`, `.gitlab-ci.yml` or `ci/`.
- Build and unit tests on the new version before you: **{{BEFORE_STATUS}}**. Full log: `{{BEFORE_LOG}}`.
- Assemblies of the game (the generated interop GLMod compiles against, or the dummy assemblies of the NuGet package if the interop was not found): old version in `{{OLD_INTEROP}}`, new version in `{{NEW_INTEROP}}`. `ilspycmd` may be installed to decompile them (`ilspycmd -t <Type> <dll>`); otherwise reflect on them with a small `dotnet` program if needed.

## Goal

Make GLMod work on Among Us `{{NEW_VERSION}}` with the smallest correct changes:

1. `dotnet build GLMod.sln -c Debug` succeeds and `dotnet test GLMod.Tests/GLMod.Tests.csproj -c Debug` passes. `GameCompatibilityTests` checks what only breaks at runtime: every Harmony patch target exists and is unambiguous, the parameters of the patch methods match the original, every vanilla role has a `role.<Name>` text.
2. For each API the game removed or changed, find what replaced it in the new interop and adapt GLMod so it **records the same data as before** (votes, kills, tasks, roles, positions…, CLAUDE.md §14). Do not just delete a feature to make it compile; if something cannot be kept, say so clearly in your answer.
3. New vanilla roles: add `role.<Name>` with the official English name to `GLMod/Resources/Translations/en.json`, and to `fr.json` only when you know the official French name (§3.12). If a role needs specific recording (team, actions, like the existing roles in `VanillaEvents.cs`), add it when the pattern is clear, otherwise list it under the risks.
4. Look for other changes of the game in the types GLMod patches or calls (`GLMod/EventPatch/`, `GLMod/Class/VanillaEvents.cs`, `BackgroundEvents.cs`, `PositionRecorder.cs`, the harness `GLMod.TestHarness/`): changed signatures, new overloads, behaviour visible in the decompiled code. The end-to-end test harness must keep building too.
5. `README.md` is published with the release (CLAUDE.md §11.3): if what a player must install changes (BepInEx build or version, 32 / 64-bit, dependencies), update its Installation section and say so in your answer. The job already bumped its version badge and the Among Us version of its Downloads table.

## Rules

- Follow `CLAUDE.md` (it is loaded): English only, project structure, update `CLAUDE.md` for anything it documents that you change (§16).
- Never weaken, skip or delete a test to make it pass. Fix the code; add a test when you add pure logic.
- Do not commit, push or call any API: the job does it after you, and builds and tests again itself.
- Stop when the build and the tests pass, or when you are sure a remaining failure needs a human.

## Final answer

In English, Markdown, no title, these sections:

- **Game changes** — what changed in the game for GLMod (removed / renamed APIs, new roles…).
- **GLMod changes** — what you changed and why, file by file.
- **Risks** — what could still be wrong in game and the end-to-end test should check (e.g. a vote now read from another field), and anything you could not fix.
