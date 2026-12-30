# Jellyworks

A small software factory on your Mac. Tickets sit on a board with four lanes: To do,
Working, In review and Merged. Jellies, each one a coding agent, pick them up, carry
them across, work on them, review each other and open pull requests. You merge.

![The board with jellies at work](docs/images/board.gif)

It is a native app in Swift, SwiftUI and Core Animation. There is no web view, no
server and no package to install. The agents are your own `claude` command line tool.

**This is an early version.** It has been tried with real agents on small test projects and with a
stand-in for GitHub, not yet on many real repositories. Read
[what agents may do](#what-agents-may-do) and [what the fence does not cover](#what-the-fence-does-not-cover),
and begin with a repository that does not matter much.

## Build and open

There is no download yet. You build it yourself, which takes a few minutes and is quiet meanwhile. You need:

- an Apple silicon Mac with macOS 15 or later
- the Command Line Tools with Swift 6.2 or later. `xcode-select --install` gets them, and Software Update
  brings older ones up to date
- [Claude Code](https://code.claude.com), version 2.1.332 or later, installed and logged in
- [`gh`](https://cli.github.com), logged in, if your project is on GitHub

```
git clone https://github.com/SamsShow/jellyworks.git
cd jellyworks
scripts/build-app.sh
open build/Jellyworks.app
```

## Your first ticket

1. Choose the folder of a project. If its tests need installed packages, fill in "Get a new copy ready",
   for example with `npm ci`, because every ticket gets a fresh copy.
2. Press Command N and write what you want, as you would tell a colleague.
3. Drag the card to Working. A worker picks it up. If it has a question, the card turns yellow.
4. A reviewer, who is an agent too, reads the change and sends it back or says yes.
5. The card says "Ready to merge". Read the change, then merge it yourself.

The crew has one lead, who hands out tickets and carries merged ones over, workers who write code, and
reviewers who only read.

## Choosing a project

Choose a folder on the first screen, drop one on the window, or press Command O.

- A repository opens after a short look at its name, the branch that work starts from, the
  command that checks the work, GitHub and the memory that agents get. Any folder inside a
  repository opens that repository.
- A folder with several repositories in it lists them.
- A folder without git can be set up. You see how many files the first commit would have, and
  which of them look like they hold secrets.

Every project has a board of its own. The menu at the top of the sidebar goes from one to
another. Agents only work in the open project, so leaving one with agents at work asks first.
They carry on in the same conversation when you come back.

## What agents may do

- Every ticket gets its own branch and its own copy of the project, in
  `.jellyworks/worktrees`. Your own files and the branch you have open are not changed, except when you
  merge on this Mac.
- Agents run in the sandbox of the Claude tool. They can write in their copy, and cannot push
  or use GitHub. Commands run without a question, also ones that install packages or run code. Only a
  command that the Claude tool cannot fully read, such as one with variables in it, is shown on the card.
  Package registries are open. Other websites ask.
- "Approve commands by itself" in the project's settings says yes to those commands too, so nobody
  looks at them and only the sandbox is left. It is off until you turn it on.
- The app commits the work and runs your check command on it. After a reviewer's yes, or yours,
  it pushes the branch and opens the pull request. **The reviewer is an agent.** So code and text that no
  person has read can appear on GitHub under your name, and in a public repository everybody sees them.
- **Only you merge.** Dragging a card to Merged, Approve and merge, and Command Shift M all
  open the same dialog. Nothing is merged before you click its button. No keyboard shortcut presses that
  button (VoiceOver can), and it takes no click in the first moment after it appears or changes. If
  somebody merges the pull request on GitHub, the board notices.
- A project on GitHub is only merged through its pull request, so it needs `gh`. Any other project, also
  one on GitLab, is merged on this Mac after your yes, and you push it yourself.

Runs use whatever your `claude` tool is signed in with. When a plan's limit is reached, the cards say when
work goes on. If your plan allows paid extra usage, or the tool uses an API key, agents go on and you pay
for it. The top bar shows extra usage.

## What the fence does not cover

- **Agents can read most files on your Mac.** The fence limits writing and the network. Commands can read
  your documents and your other projects, including their `.env` files, without asking, and what an agent
  reads goes to Anthropic. Closed are the usual places for logins in your home folder, and files in this
  project whose names look like keys.
- It is a sandbox around a tool that runs code, not a guarantee. **Protect your main branch on GitHub** as
  a second lock. With others, require a pull request with an approval. Alone, you cannot approve your own,
  so require a pull request without one and give workflows only the right to read.
- The app asks once per project before it pushes, if it finds GitHub workflows that may write and nothing
  that keeps pushes away from the main branch. It cannot always tell, and it does not know other CI services. It
  also asks when a change touches files that start something on the server.
- Agents can reach servers that run on your Mac, such as a database, because many tests need one. A switch
  in the project's settings closes that.
- The setup command of a project runs with your rights and your logins, outside the sandbox.
- Off for agents: your Claude hooks, because the tool runs them outside the sandbox, your connectors and MCP
  servers, plugins that bring a language server, and a project's own Claude settings if they could start
  programs.

If you find a way past it, please report it privately, see [SECURITY.md](SECURITY.md).

## Memory

Agents start with what Claude knows in the terminal: your own CLAUDE.md, the ones of the
project and the folders above it, and the project's saved memory. The app adds the memory
saved for the folders above the project. They can read those notes and not change them.
Project settings list what is loaded.

Those notes can name other projects, clients or people. Agents are told to keep them out of code and pull
requests, but nothing enforces that, and it cannot be switched off yet. Think of it in a public repository.

## Who works on what

- Autopilot is off in a new project. When it is on, it hands out To do tickets and keeps as
  many workers busy as "at once" says, which is 2 at first. Tickets you start yourself run on top of
  that, as soon as a worker is free.
- A ticket you stop or drag back to To do keeps its branch, its changes and the agent you
  chose. Autopilot leaves it alone until you start it again.
- A ticket that needs you has a yellow edge. The button in the top bar and Command U lead to it.
- Send a ticket back with notes, or tell a running agent something, from the open ticket.
- Pausing hands out nothing new. Agents at work finish their ticket.

## Choosing model, thinking and compacting

- The default is in the top bar and in Settings. It is the same for all projects.
- An agent can have its own model and thinking. Click a jelly's name when it is idle.
- A ticket can override both. Open it and look under Claude.
- The closest choice wins: ticket, then agent, then default. A change also reaches a
  run that is under way.
- Compact now is in the open ticket. Settings has the mark at which it happens by itself.

## Shortcuts

| Keys | What they do |
|---|---|
| Space | Pause or resume the floor |
| Command O | Choose a folder |
| Command N | New ticket |
| Command Shift N | New agent |
| Command K | Jump to a ticket or an agent |
| Command F | Search the board |
| Command 1, Command 2 | Board, Activity |
| Arrows, Return | Walk over the cards, open one |
| Command arrows | Move the card up, down or to the next lane |
| Command R, Command . | Start or stop the agent, on the open ticket or else the focused card |
| Command U | Next ticket that needs you |
| Command Shift K | Compact now |
| Command Shift M | Approve and merge, opens the dialog |
| Command Shift A | Autopilot on or off |
| Command Delete | Delete the ticket, after a question |
| Control Command S | Names in the sidebar |
| Escape | Close what is open |

You can also drag a card to another lane. That stops the run it was in.

## Your data

The boards are in `~/Library/Application Support/Jellyworks`:

- `projects.json`: the projects you opened
- `projects/<id>/`: the board of each one
- `choices.json`: model, thinking and compacting, and how each project was merged last

A board holds the commands agents ran and the ends of outputs, so it can hold private things. Inside a
project the app keeps `.jellyworks`, branches named `jellyworks/...` and refs under `refs/jellyworks`.
Downloaded packages are in `~/Library/Caches/Jellyworks`. The conversations are kept by the `claude` tool.
Forgetting a project keeps all of this. Choose the folder again to go on.

The app itself talks to your project's git remote and to GitHub, and to nobody else. There is no tracking.
Agents are Claude, so what they read goes to Anthropic, as it does in the terminal.

## Working on it

```
scripts/check.sh types                  # type check everything, with and without the sample
scripts/check.sh test                   # run the engine, git and flight tests
scripts/check.sh preview build/preview  # build a debug binary for the two lines below
build/preview --snapshot build/board.png --view board --size 1440x900 --after 5
build/preview --trace build/trace.txt --seconds 40 --pace 4 --shots build/pictures
```

The debug binary has agents that only play and a sample board, and it cannot open a real one. The app
itself has neither. Both options use a new temporary data folder unless you give one with `--data`, and
never show a window, run an agent or ask GitHub. The views of settings and of a new project ask `claude`
for its version and show your own memory folders. `--trace` runs the board, checks many times a second that every
jelly is drawn in exactly one place, and exits with an error if one is not. `--pace` makes the
agents work faster and leaves the animation as it is. The names for `--view` are in `scene(_:)` in
`Sources/Dev/Screens/Snapshot.swift`.

[docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) explains how the parts fit together, and
[docs/REAL-AGENTS.md](docs/REAL-AGENTS.md) how agents are kept in and what was learned about the Claude tool.
Issues and pull requests are welcome.

## Credits and licence

The idea of small characters that carry tickets over a board comes from a
[video of Zoes](https://x.com/mingo_labs/status/2137396642634719717). No code or art is taken from it.

Jellyworks is not made, endorsed or supported by Anthropic or GitHub. It starts the `claude` and `gh` tools
you installed and does not change them. It does not open the places where they keep their logins. Which use of a Claude plan is allowed is up to
[Anthropic's terms](https://code.claude.com/docs/en/legal-and-compliance).

[MIT](LICENSE)
