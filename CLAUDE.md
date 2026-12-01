# ShowKit: notes for agents

The Swift package shared by ShowRecorder and Virtual Soundcheck. The spec is issue #1; the plan and decisions are in ShowRecorder #531. Changes here reach the apps only through a ShowKit release and a version bump in each app.

## Rules

- Use American spelling everywhere: code comments, docs, commit messages, PRs and issues.
- Commits carry AI credit: an `Assisted-by: Claude Code:<model>` or `Co-Authored-By: Claude …` trailer.
- Open pull requests with `gh pr merge --auto --squash`. Prefer small PRs that build on each other.
- Never push a release tag unless Eric asks for it in the conversation.
- Never print or commit a secret. This repo is public, and so are its Actions logs.
- CI uses GitHub's standard runners only, which are free on a public repo. Never use larger runners.
- Eric tests on real devices. Say plainly when something was checked only in the Simulator or by tests.

## Agent skills

### Issue tracker

Issues and specs live in this repo's GitHub Issues, through the `gh` CLI. See `docs/agents/issue-tracker.md`.

### Triage labels

The five default labels: needs-triage, needs-info, ready-for-agent, ready-for-human, wontfix. See `docs/agents/triage-labels.md`.

### Domain docs

Single-context: `GLOSSARY.md` at the root (seeded from ShowRecorder's CONTEXT.md) and `docs/adr/`. See `docs/agents/domain.md`.
