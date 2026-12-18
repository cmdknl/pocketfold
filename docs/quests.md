# Quests (idea agreed 2026-11-15; backend and app built 2026-11-16)

Start a small team of Claude sessions for one goal from Pocket, and steer it as one unit. Planned
for the round after the iPad overview (`docs/design.md` section 14). A mock comes first.

## The idea

1. In Party (or from "+ New session") the user taps **NEW QUEST** and picks a project from the
   allowlist.
2. They describe the goal ("build feature X") and form the party: roles such as strategist,
   builder or reviewer. Each member is a Claude session with a role prompt.
3. The **leader** (usually the strategist) starts first and works out the brief with the user in
   its chat: plan, open questions, the user's OK.
4. With the brief agreed, the leader starts the other members with it. The quest is underway.

This is what the iOS session did by hand on 2026-11-15: write a brief, start a builder in a second
herdr pane, relay the user's OK.

## In the app

- **Grouped, never loose.** A quest is one box on home: the goal as title, an overall state mark,
  and its members as indented rows named by **role** (STRATEGIST, BUILDER, REVIEWER), not by session
  title, each with its own state.
- **You steer the leader only.** Tapping the quest opens the leader's chat with the normal
  composer. The leader is the controller and passes instructions to the members.
- **Members are read-only by default.** Their chat and LOG can be followed, with no composer and a
  "message the leader instead" hint. A deliberate "talk to this member directly" action stays as an
  escape hatch, behind a confirmation.
- **Permission prompts still come to the user.** A member's prompt shows red inside the quest box
  as "BUILDER wants Bash", and ANSWER NEXT goes there. The leader never answers prompts on the
  user's behalf.
- **Party:** a quest is one party card with its goal, its members as small portraits (role letters
  with state marks) and a progress line from the leader ("brief agreed → building → reviewing").
- Closing a quest closes all its members, behind one confirmation.

## What the backend would need (for the backend session, later)

- Start several sessions as one quest: project from the allowlist, goal, roles with role prompts,
  which one leads. Probably in one herdr tab, one pane per member.
- A way for the leader to prompt and read its members (as `herdr agent prompt` / `agent read` do),
  limited to its own quest.
- On `/v0/agents`: an optional `quest` (id, goal) and `role` per session, so the app can group them;
  optionally the leader's progress line.
- Close a quest: all members at once.
- Same safety rules: only allowlisted projects, sessions start in manual mode, the phone never
  approves on its own, starting is a deliberate action.

## Decided (2026-11-15)

- **Roles:** a default set (for example strategist, builder, reviewer), each shown with a one-line
  summary of what it does. When forming the party, the user can keep, rename, remove or add roles
  and edit the summary.
- **The leader starts the members** (through the backend) once the brief is agreed, as the iOS
  session did with its builder.
- **No worktree or branch by default.** Only when the quest needs one, and then as a proposal the
  user agrees to, as in the process followed so far.

## Open

- The iPhone design: to be drawn in the quest mock, next to the iPad.
