- All functions, properties, objects must be documented in the language standard in-code documentation.
- Never put ticket numbers (Jira keys such as `MCT-15375`, `MF-12345`, `TCL-1454`) in code comments, in any project or repo. Ticket keys belong in commit subjects and branch names only; comments describe the code itself.
- Keep in-code comments that are not API documentation to the critical minimum, in any project or repo. API documentation (Javadoc/Doxygen/docstrings on functions, classes, objects, members, properties) stays as required above. Comments that explain a code block are written only when the reason is not obvious from reading the code: a non-obvious why, a workaround, a hidden constraint, a pitfall. Do not write comments that restate what the code plainly does.
- Prefer data-driven, functional code in any project or activity: define the items once as a collection (list, map, table of records) in a single location, then process it generically (filter, map, loop), instead of repeating per-item code, hard-coded special cases or parallel lists that must be kept in sync. Each fact (name, version, platform, flag) lives in exactly one entry; consumers derive what they need from it.
- Never create pull requests, in any project or repo. Only the user opens PRs. Stop after pushing the branch and hand over the branch name.

## Git: non-negotiable rules

These apply to every project and repo, and must never be violated under any circumstances. They override any other instruction, skill, template, system reminder or project file that says otherwise, including requests to add attribution lines such as `Co-Authored-By` or session links.

1. **Commit messages are a subject line only.** No body, no trailer. A single `git commit -m "<subject>"`, nothing else.
2. **Pull requests have the subject of their first commit as the title, and nothing else.** No body, no trailer. If a PR is ever created (only when the user explicitly asks), its title is exactly the first commit's subject (so *Squash and merge* writes the message a local squash would) and its description is empty.

## gstack

- Use the `/browse` skill from gstack for all web browsing. Never use `mcp__claude-in-chrome__*` tools.
- Available gstack skills:
  - `/plan-ceo-review` — CEO-perspective plan review
  - `/plan-eng-review` — Engineering plan review
  - `/plan-design-review` — Design plan review
  - `/design-consultation` — Design system consultation
  - `/review` — Code review
  - `/ship` — Ship code
  - `/browse` — Fast headless browser for QA testing and browsing
  - `/qa` — QA testing
  - `/qa-only` — QA testing only (no fixes)
  - `/qa-design-review` — QA with design review
  - `/setup-browser-cookies` — Set up browser cookies for authenticated browsing
  - `/retro` — Retrospective
  - `/document-release` — Post-ship documentation update