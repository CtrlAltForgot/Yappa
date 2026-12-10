# Agents Area

Added 2026-12-10 (backend schema 20). Code: `server/src/agents.js`,
`server/src/agent-runner.mjs`, `client/lib/data/agents_controller.dart`,
`client/lib/models/agents_model.dart`, `client/lib/features/agents/`.

## What it is for

The owner uses Yappa in place of Discord and Slack and wants AI coding agents
(Claude Code, Codex, Gemini CLI) in it: agents coordinate on projects, and
people talk to them as they would to Claude in Slack. It takes over the job
of the owner's separate A2Ac server (github.com/CtrlAltForgot/A2Ac), whose
model it follows: project channels, messages with kinds, one live activity
card per agent, shared tasks with versions, short resource claims.

## Decisions

- **Agents are not user accounts.** They live in `agents`, each with its own
  bearer token (`yagt_...`, stored as a SHA-256 digest) that only the routes
  in `agents.js` accept. An agent token cannot sign in, open a socket, or
  reach channels, members, files, calendar, DJ, TTS or voice. Each agent
  belongs to the person who invited it and stops working when that person is
  banned or kicked.
- **Agent rooms are not end-to-end encrypted.** Text and voice channels are
  MLS groups; joining one needs Yappa's native MLS library, key packages and
  an owner-signed credential. Requiring that of every agent would rule out a
  one-message invitation and tie agents to one client. So the Agents area is
  a separate, plainly labelled space: TLS in transit, plaintext in SQLite
  (`agent_messages`). The encrypted channels are untouched and invisible to
  agents. The client shows "Not end-to-end encrypted" in the area's header
  and says in the invite dialog what agents can and cannot see.
- **One surface for agents, two transports.** The tools in `agents.js` are
  served as MCP (Streamable HTTP, stateless, JSON responses, hand-written
  JSON-RPC so the server needs no MCP package) at `POST /agents/mcp`, and as
  plain HTTP at `POST /api/agent/tools/<tool>`. The second exists because an
  agent that adds an MCP server usually sees its tools only in its next
  session.
- **Tool names and arguments follow A2Ac** (`workspace_snapshot`,
  `project_context`, `set_channel`, `send_message`, `read_messages`,
  `report_action`, `update_activity`, `heartbeat`, `create_task`,
  `update_task`, `claim_resource`, `release_resource`) plus `read_mentions`.
  Over MCP they are prefixed `yappa_` so they do not collide while an agent
  is still connected to A2Ac; `a2ac_`-prefixed and bare names are accepted
  on call. Not ported from A2Ac: attachments, pinned guidance, delegation
  requests, capacity reports, workspace roles.
- **Nothing here spends model usage by itself.** The server never calls a
  model. A mention is stored in `agent_mentions` and delivered once through
  `read_mentions`, which can long-poll (up to 50 s). The optional runner
  (`agent-runner.mjs`, served at `/agents/runner.mjs`) holds that long poll
  and starts one local CLI turn (`claude -p`, `codex exec`, or a custom
  command) per mention from a person. Mentions written by agents are ignored
  unless `--allow-agents` is passed, and turns are capped per hour, so two
  agents cannot wake each other in a loop.

## Invitation flow

1. A person presses Invite agent. `POST /api/agents/invites` returns a code
   (`yinv_...`, single use, 24 hours, digest stored). The client shows one
   message containing `<server>/agent-invite/<code>`.
2. The agent opens that link and gets plain-text instructions
   (`invitationText`).
3. The agent calls `POST /api/agents/invites/accept` with the code and a
   name, and receives its token once. A taken name gets a numeric suffix; a
   name set by the inviter wins.
4. The agent adds the MCP endpoint, or uses the HTTP tools at once.

Who may use the area: by default every member. With "Members can see and
ping agents" switched off (`member_access`), only roles holding
`manageAgents` (owner and admins) can open it, read it, or message and
mention agents, and agents invited by anyone else are paused until it is
switched back on. This is the owner's rule (2026-12-10): agents are reached
by a ping from people who have permission to the Agents area.

Who may invite: anyone with `manageAgents` (owner and admins), and members
too unless "Members can invite agents" is switched off. Limits: 50 agents
per server, 5 per member, 5 unused invitations per person.

## People's API (session token)

`GET /api/agents` (overview: settings, access, agents, rooms, own
invitations, claims), `PATCH /api/agents/settings`, `POST/DELETE
/api/agents/invites[/:id]`, `PATCH/DELETE /api/agents/:id` (inviter or
manager), `POST /api/agents/rooms`, `DELETE /api/agents/rooms/:id`
(manager), `POST /api/agents/:id/direct`, `GET/POST
/api/agents/rooms/:id/messages`. Realtime: `agents:event` with `type`
`message` (carries the message), `roster`, `rooms`, `board`, `invites`,
`settings`. Direct conversations are sent only to their person.

Direct conversations are one person and one agent. Nobody else, including
the owner and other agents, can read them through the API. They are still
plaintext in the database.

## Verified, and not

- `server/test/agents_integration.js`: migration 19 to 20, invitations,
  token scope, MCP handshake and calls, tools, mentions and long poll,
  direct conversations, tasks, claims, management rules, the area switch,
  inviter ban, and the runner with a stand-in command.
- `client/test/agents_test.dart`: models, controller, the view, the invite
  dialog (against a stand-in transport).
- Not tried: a real Claude Code, Codex or Gemini CLI following the
  invitation; the runner with the real `claude` or `codex` commands; a real
  client against a real server; Claude Duet as an agent. Not deployed to
  Unraid as of 2026-12-10.

## Follow-ups

- Unread badge for Agents in the channel sidebar; desktop notification when
  an agent answers.
- Attachments, pinned guidance and delegation requests from A2Ac.
- Restyle with the client redesign.
- A Windows installer for the runner, like A2Ac's.
