# Real Claude agents

How Jellyworks lets real agents work on real repositories. Two rules came first, and the rest follows
from them: agents only open pull requests and never merge, and an agent knows what Claude knows in the
terminal. `Sources/Core/Project.swift`, `Runner.swift` and `Model.swift` hold the shared types.

## A ticket's life

1. The user writes a ticket. Start, a drag to Working, or autopilot gives it to a worker.
2. `Workshop.prepare` makes the worktree `.jellyworks/worktrees/<key>` and a branch
   `jellyworks/<key>-<title>` from the newest remote base. The worker runs in it.
3. The worker finishes. The app commits what it left (the agent never commits), runs the project's
   check command if there is one, and the card goes to In review. A failed check goes back to the
   worker with the output. No change at all: the ticket waits for the user with the agent's words.
4. A reviewer agent reads the diff, and the worker's text for the pull request. Changes requested goes back to the same session. After three
   rounds the ticket waits for the user.
5. Approved: the app pushes the branch and opens the pull request, or updates the one that is
   there. This needs no question, with two exceptions: the change touches files that start something on
   the server (`StartsOnServer`, asked again when they change), or the project has workflows that could
   write to a base nobody protects (`OpenBase`, asked once for the project, taken back in its settings).
   Protected means that GitHub asks for a pull request or limits who may push. Only forbidding forced pushes does not count,
   but GitHub tells the details to administrators only, so for others a protected branch is taken at its word. The app pushes exactly the
   commit that was saved and checked. The card then says it is ready and needs the user.
6. Merged only when the user says yes in the merge dialog, or when somebody merges the pull
   request on GitHub, which the app notices. Only then does the lead carry the card to Merged.
7. The user can send a ticket back with notes at any time. It carries on in the same session.

8. When the rounds are used up, or there is no reviewer, the user can approve the work
   (`Factory.approve`, shown when `canApprove`). That opens the pull request. It never merges.
9. When the pull request conflicts with the base, the app brings the branch up to date once by
   itself and the worker resolves what is left. The files that conflict are saved with the ticket until
   they are committed, so whoever builds next is told, whatever the user does with the card meanwhile.
   Nothing is committed before that. The user can ask for it too
   (`Factory.bringUpToDate`, shown when `canBringUpToDate`). It uses the user's plan, so the card
   and the log say so.

## The merge rule

- One call can merge: `Workshop.merge(with: MergePermit)`. Only the button in the merge dialog
  makes a permit. Drag to Merged, Approve and merge and Command Shift M open that dialog and do
  nothing else. Autopilot, the lead, reviews, restarts and polling never merge. Tests prove it,
  one of them by searching the sources for `userSaidYes`.
- `gh pr merge <n> --squash|--merge|--rebase --match-head-commit <sha>`. Never `--admin`, never
  `--auto`. If the head differs from what the dialog showed, ask again.
- The app pushes only `jellyworks/...` branches, by full ref, never with force, never the base.
- Without a GitHub remote there is no pull request. The same dialog merges the branch into the
  base on this Mac. If the base is checked out with unsaved changes, it refuses and says why.

## The fence around an agent

It limits writing and the network. Reading is open except for logins and key files, see the README.

The user's GitHub login can usually write to every repository they have, and `gh` finds it by itself. So
the agent's shell runs in the CLI's own sandbox, and it is on for every run, workers and reviewers:

- `sandbox`: `enabled`, `failIfUnavailable`, `autoAllowBashIfSandboxed`, `allowUnsandboxedCommands`
  false. Network only to package registries, with GitHub, GitLab and Bitbucket hosts denied.
  Writing only in the worktree and temporary folders. Reading keys and tokens denied.
- `permissions.deny` for `git push`, `gh`, and edits of `.git`, `.claude` and the memory folders.
  Deny wins over the user's own allow rules.
- `--strict-mcp-config` with no servers. A connector could merge or post, and it runs outside the
  sandbox. `--tools` names only what is needed, so no tool that starts sessions, schedules or
  sends messages.
- `--permission-mode acceptEdits` for workers, always given, because the user's own default may allow more.
  Reviewers can read and run commands but have no editing tools.
- Language servers of the user's plugins are switched off for the run (`PluginServers`). The CLI starts one
  as soon as a file of its language is edited, outside the sandbox, and it can load code from
  `node_modules`. `enabledPlugins` in `--settings` wins over the user's settings, tested on 2026-12-30 with
  CLI 2.1.332.
- Files that look like they hold keys (`KeyFiles`) in the main checkout are closed. While there is a login
  in the repository's git settings, such as `https://name:token@host`, neither an agent nor the check starts.
- Agents can reach servers on this Mac, also those of the user, and no question holds that back. The
  sandbox cannot tell them from the agent's own test servers. `Project.allowsLocalServers = false` closes
  them for one project, for the check command too, and then an agent cannot start one either.
- What the CLI asks through `can_use_tool` goes to `PermissionPolicy`: yes for harmless reading,
  no with a reason for pushing, GitHub, or writing outside the worktree, and everything else is
  shown on the card with Allow and Don't allow. `Project.approvesCommands`, off by default, says yes to
  a worker's commands, because the sandbox holds after a yes as well, and only if the CLI has said that no command
  runs outside it. A push that can be read is refused before that, and the sandbox stops one that is hidden. Sites
  still ask. The editing tools ask about files that can start programs, a command that writes one does not. The CLI runs a command in the
  sandbox without asking only if it can read all of it, so it asked about every `echo "exit=$?"`.
  The policy says yes to those by itself. Commands with `$(...)` or variables still ask.

Files an agent wrote must not run with the user's rights: the app's own git calls use
`-c core.hooksPath=/dev/null -c core.fsmonitor=false`. The ones that open a worktree can start filter and
merge programs from the user's git settings, and an agent can have written those. They run fenced, and the
repository's own folder is closed for them except the store of objects and the worktree's own part, so they
cannot move a branch. The app moves branches itself, outside the fence, where nothing of the project runs.
Only the merge on this Mac, after the user's yes, opens the base for git. The check command runs through
`/usr/bin/sandbox-exec` with no network but localhost, writing only to the worktree, temporary
folders and package caches, with tokens taken out of its environment.

After a check the ticket's folder goes back to how it was. What changed is kept in git under
`refs/jellyworks/leftovers/<ticket>` until four weeks after the last copy, once the ticket's branch is gone.
Files that git cannot take stay where they are and are left out of the ticket. When a check fails and the
change touches package files (`PackageFiles`), it is not tried without the change, because the installed
packages belong to the change. The setup command may not change tracked files: they are put back after it.

## Memory

Tested on 2026-12-29 with CLI 2.1.332. In a worktree inside the repository Claude loads by itself:
the global CLAUDE.md, CLAUDE.md or AGENTS.md of the worktree and of every folder above, and the
repository's own memory (`~/.claude/projects/<path of the main checkout>/memory`). It does not load
memory saved for a folder above the repository, for example `~/Projects`, although much of it can be there. So the app:

- never uses `--safe-mode` or `--bare`, so the user's rules and skills apply as in the terminal. Hooks do
  not: every run has `disableAllHooks`, for workers and reviewers. The CLI runs hooks outside the sandbox
  with the user's rights, and many start programs of the project, such as a formatter in `node_modules`,
  where an agent can put anything. So hooks that guard, format or show a status do not run for agents.
  When a repository's own settings could run something outside the sandbox
  (hooks, environment variables, plugins), those are left out with `--setting-sources user`. The app
  then hands over the repository's instruction files itself and says so in the ticket's log.
- finds the memory folders of every parent folder up to the home folder, adds their `MEMORY.md` with
  `--append-system-prompt-file`, and allows reading the notes in them (`Read(//<folder>/**)`), not
  writing. The text says it is background about the user, that it may name other projects, and that
  none of it belongs in code, commits or pull requests.
- shows in the project's settings what is loaded, with the number of notes.

A folder name becomes a path in `~/.claude/projects` by turning every character that is not a
letter or a digit into "-".

## The CLI, as tested

`claude -p --input-format stream-json --output-format stream-json --verbose
--permission-prompt-tool stdio --strict-mcp-config --model M [--effort E] [--resume ID]`, in the
worktree, one process per run, all `CLAUDE*` variables taken out of the environment.

- Input lines: `{"type":"user","message":{"role":"user","content":"..."}}` and
  `{"type":"control_request","request_id":"x","request":{"subtype":...}}`. First `initialize`.
- `set_model` {model}, `apply_flag_settings` {settings:{effortLevel}}, `get_context_usage`,
  `interrupt`. Compact is the user message `/compact`. It answers with `compact_boundary`
  (`compact_metadata.pre_tokens`, `post_tokens`).
- It asks with `control_request` / `can_use_tool` {tool_name, input, decision_reason, tool_use_id}.
  Answer: `{"type":"control_response","response":{"subtype":"success","request_id":ID,"response":
  {"behavior":"allow","updatedInput":INPUT}}}` or `{"behavior":"deny","message":"..."}`.
- `AskUserQuestion` comes the same way. Allow it with `updatedInput` = its input plus `answers`,
  {question text: chosen label or free text}.
- The sandbox asks for a site as tool `SandboxNetworkAccess` {host}.
- `system/init` has session_id, model, memory_paths and sandbox_enabled. `result` ends a turn and has
  the text, `is_error` and `modelUsage.<model>.contextWindow`. `rate_limit_event` has
  `rate_limit_info.status` and `resetsAt`. Unknown lines are ignored.

## Choices made

- **Folder.** Any folder inside a repository opens that repository. A worktree opens its main
  checkout. A folder with repositories in it lists them. A folder without git can be set up with
  git after a question that says what will be committed.
- **Main checkout.** The app never changes its branch or its files, except in a merge on this Mac. `.jellyworks/` is kept out of git
  through `.git/info/exclude`.
- **Autopilot** is off and "at once" is 2 in a new project, because runs now use the user's plan.
- **Pause** hands out nothing new. Agents at work finish their ticket. There is no speed any more.
- **Quitting** asks if agents are at work, ends them, and they carry on in the same session next time.
- **Plan limit.** The card says when it lifts, and work carries on then.
- **CLIs.** Only Claude can be chosen. Codex and Cursor come back when they work.
- **The sample board** and the scripted agents are in `Sources/Dev/`, which only `check.sh` compiles, for
  tests, pictures and the animation trace. The app has neither.
