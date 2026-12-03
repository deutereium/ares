# Hermes Desktop parity backlog

Saved 2026-12-03. This is a reference plan for later work, not a commitment for the
current release. The active pass only covers chat actions and the Profile Manager.

## Already present in Ares

- Session tabs, retry, dictation, read aloud
- Attachments and OS drag/drop
- Projects, Kanban, bots, pets, app updates
- Signed-in profile-aware chat list

## Deferred parity work

| Area | Desktop behavior | Ares state | Priority |
| --- | --- | --- | --- |
| Command palette | Global action launcher and fuzzy navigation | Missing | High |
| Command Center | Cross-session operations and live task dashboard | Missing | High |
| Messaging hub | Channels, delivery state, conversation routing | Partial through bots | High |
| Webhooks | Create, inspect, and replay gateway webhooks | Missing | Medium |
| Full profile manager | Roster, create/rename/delete, SOUL, description, model, import/export | Read-only scattered per-profile pages | Current pass |
| Session import | Import Claude Code and Codex sessions | Missing | Medium |
| Memory Graph | Graph view and relationship browsing | Flat list only | Medium |
| Subagent tree | Live parent/child agent visualization | Missing | Medium |
| Right sidebar | Context panes beside the chat | Missing | High |
| Split panes | Multiple sessions side by side | Missing | Medium |
| Chat actions | Edit, branch, export, find in chat | Copy and retry only | Current pass |
| Capabilities marketplace | Browse and install capabilities | Skills list only | Medium |
| Scheduled jobs | Rich cron editor and run history | Basic cron support | Low |
| Artifact versioning | History and restore for generated files | Missing | Low |

## Current pass scope

### Chat actions

- Edit a stored user message.
- Branch the conversation from a stored user message.
- Export the conversation as Markdown and share it.
- Find text inside the open conversation.

### Profile Manager

- Replace `More -> Agent` rows for Memory and Skills with one Profile Manager.
- List profiles without a global profile switcher.
- Manage per-profile memory: list, edit, delete.
- Manage per-profile skills: list, enable/disable, edit content.
- Keep profile-level config and model entry points reachable from the manager.
- Avoid changing the app's active profile from the manager. The profile is fixed
  when a chat is created.

## Backend endpoints already available

Profiles:

- `GET /api/profiles`
- `POST /api/profiles`
- `PATCH /api/profiles/{name}`
- `DELETE /api/profiles/{name}`
- `GET|PUT /api/profiles/{name}/soul`
- `PUT /api/profiles/{name}/description`
- `PUT /api/profiles/{name}/model`
- `POST /api/profiles/{name}/export`
- `POST /api/profiles/import`

Skills:

- `GET /api/skills`
- `PUT /api/skills/toggle`
- `GET /api/skills/content`
- `PUT /api/skills/content`
- `POST /api/skills`
- `PUT /api/skills/lock`

Memory:

- `GET /api/learning/graph`
- `GET /api/learning/node`
- `PUT /api/learning/node`
- `DELETE /api/learning/node`

Sessions:

- `session.branch` with `count` for a message-level branch.
- `session.undo` for last-turn rewind. Arbitrary rewind uses
  `session.mutate` with revision and generation fences.
