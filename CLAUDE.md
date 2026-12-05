# Rules for Claude

## Git
- Commit with the git identity that is configured. No Co-Authored-By or Claude-Session lines in commits, and no attribution lines in pull requests.
- Work on `test`. Don't create pull requests unless asked; the owner merges them.
- After `test` → `main` is merged: fast-forward `test` to `main`.

## GitHub
- Don't post comments on GitHub (issues, pull requests, reviews).
- Use `gh api` (REST).

## Releases
- Stable versions are tagged from `main` only, betas from `test` only, through the Tag a release workflow (RELEASING.md).
- Release a beta only when CI is green.
- Stable releases stay drafts until the owner publishes them.

## The app
- Logins are never synced.
- The private signing key never goes into the repository or the chat.
- No model names or IDs in code, commits or documents.
