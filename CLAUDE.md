# Rules for Claude

## Git
- Commit as the owner (Andreas Græsmo, the same name and email as his own commits), never as Claude. No trace of Claude
  on GitHub: no Co-Authored-By or Claude-Session lines in commits, no attribution or signature in pull requests,
  issues, tags or release notes, and Claude never shows up as a contributor.
- Work on `test`. Don't create pull requests unless asked; the owner merges them.
- A fix or feature done as a pull request (see Issues) is made on a new branch `issue-<number>/<short-description>`
  (e.g. `issue-63/rail-focus`), not on `test`.
- After `test` → `main` is merged: fast-forward `test` to `main`.

## GitHub
- Don't post comments on GitHub (issues, pull requests, reviews).
- Use `gh api` (REST).

## Issues
- When the owner describes a problem or a new feature, ask whether they want an issue or a pull request.
  - Issue: create it.
  - Pull request: create the issue first, make the fix on `issue-<number>/<short-description>`, and open the pull
    request against `test` with `Closes #<number>` in its description, so the two are linked.
- Write issues in English. Pick the labels that fit: the type (`bug`, `enhancement`, `Feature`, `UX/UI`,
  `accessibility`, ...) and one `status:` label.
- Keep the `status:` label up to date, one at a time: `status: new` (not looked at yet), `status: planned`,
  `status: in progress`, `status: in review` (pull request open), `status: in beta` (released in a beta, waiting
  for the owner to test), `status: blocked`. An issue is closed when its fix is in a stable release or it is dropped.

## Releases
- Before tagging, decide whether the release is a major, minor or patch bump (semantic versioning, major.minor.patch),
  from what changed since the last stable release, and say why:
  - major: something users relied on is removed or works in an incompatible way (playlists, settings or sync data that
    no longer carry over, a platform dropped);
  - minor: new features or screens;
  - patch: only fixes and small polish.
  Betas carry the version they lead up to (e.g. 3.3.0-beta.1). If the betas were numbered for a smaller bump than the
  changes deserve, say so before tagging the stable version.
- Always write release notes before tagging, betas included: `docs/release-notes/<version>.md` on the branch that is
  tagged. The release is made with them (release.yml), and Tag a release refuses a version without them. Written for
  the people using the app: what is new and what is fixed since the last release (for a stable version, since the
  last stable one), in plain words, no commit hashes. Also give them in the chat.
- Stable versions are tagged from `main` only, betas from `test` only, through the Tag a release workflow (RELEASING.md).
- Release a beta only when CI is green.
- Stable releases stay drafts until the owner publishes them.

## The app
- Logins are never synced.
- The private signing key never goes into the repository or the chat.
- No model names or IDs in code, commits or documents.
