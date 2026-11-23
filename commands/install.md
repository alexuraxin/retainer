---
description: "Bring this machine up to what retainer runs on — check what is missing, then install what the person allows."
argument-hint: "[recommended|pages|ghostrefs|gitea|keys]"
---

Set up the machine for retainer. Speak to the person in their language; they may be installing developer tools for the first time.

1. Run the check and show its output to the person verbatim, in a code block:

   ```bash
   bash "${CLAUDE_PLUGIN_ROOT}/bin/retainer-install.sh"
   ```

2. If the output ends with lines to run in Terminal (Apple developer tools, Homebrew), do not run them yourself: they ask for the computer's password. Tell the person to open Terminal (⌘+Space, type "Terminal"), paste each line, wait for it to finish, and write "done". Then run the check again. Repeat until the required group is complete (exit 0).

   The AGENT MERGE PATH section is optional and is the person's alone. When it prints lines, show them and say what they give: the agent merges a pull request itself once the merge lock and the gate are green, instead of waiting for the person's button. Do not run the `sudo` lines, do not edit `~/.claude/settings.json` for the allow rule, and do not change the merge setting: the person does all three, or leaves the section as it is.

   The TRACKER section says where the agent takes tasks. A `✓` line means a tracker answers: say its address and offer nothing. When it lists three ways on, say what each gives and ask, with the question tool, which one the person wants:
   - **a local Gitea** on this Mac with its CI runner — the `gitea` group in step 3; it needs no password and prints no secret: the web password and the token go into files, mode 600;
   - **a GitLab they already have** — open `/retainer:settings` and ask them to fill "GitLab address" there and paste the token itself into "GitLab token" under Keys. Never ask for the token in the chat;
   - **no tracker** — nothing to install; issues and merges are by hand, ONBOARDING.md step 4b.

   The KEYS section says which keys are set. A `○` line names a key that is missing: point to `/retainer:settings`, where the person pastes it; never ask for a key in the chat. A `!` line naming a `…_token_path` or `…_key_path` means an old config still names a file a key lives in, and nothing reads that file any more: offer the `keys` group in step 3, which moves the key to its fixed place and drops the line.

3. Ask which optional groups to install, with the question tool (multi-select). Offer only groups that still have missing tools; `recommended` goes first and is marked recommended. `gitea` is offered only when the person chose the local Gitea above; `keys` only when the KEYS section printed a `!` line naming a `…_token_path` or `…_key_path`. If `$ARGUMENTS` names groups, use those and skip the question.

4. Install the chosen groups and show the output:

   ```bash
   bash "${CLAUDE_PLUGIN_ROOT}/bin/retainer-install.sh" --install <groups>
   ```

   A line marked ✗ is a failed step: say which one, and that rerunning `/retainer:install` retries only what is still missing.

5. If the DeepSeek key is missing, say that it enables a second, independent opinion before risky steps and is optional. If the person has a key, open the settings page with `/retainer:settings` and ask them to paste it into the "Second opinion" field there. Never ask for the key in the chat.

6. Finish with a short summary: what is installed, what was skipped, the tracker (its address, and for a new local Gitea that the web login is the user name with the password from `~/.config/retainer/gitea_password`), the agent merge path's state, and the next step — `retainer new <name>` for a new project, or `/retainer:retrofit` to connect an existing one.
