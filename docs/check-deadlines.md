# check-deadlines reference

The `check-deadlines` action and `bin/check-deadlines`. Inputs, outputs and the opt-in workflow are
in the [README](../README.md#check-deadlines).

The action installs nothing: the script needs only `python3`, `gh` and `curl`, which GitHub-hosted
runners carry.

## Selection

The script reads every open issue of the repository (pull requests are not issues there), 100 per
GraphQL page, with each issue's assignees and its issue field values. The date and priority fields
are organization-level issue fields, read from the issue itself; project fields are not read. It
lists:

- an issue whose `Target date` (done by) is in the past or within `days` days, assigned or not;
- an issue whose `Start date` (not before) is today or earlier and that has no assignee.

An issue matching both is one row with both dates. Rows sort by their earliest listed date, so
overdue rows come first. Today is the UTC date; days left is the date minus today, negative when
overdue. The field names are inputs (`target-field`, `start-field`, `priority-field`).

## Report

The job summary (and stdout) gets a table with Date, Days left, Kind (`Target` or `Start`), Issue
(`repo#N`, linked), Title, Priority and Assignees, or the line `Nothing due in the next N days.`.
The outputs are `due`, the rows, and `overdue`, the rows whose `Target date` is past.

## Message

One `chat.postMessage` to `slack-channel` per run, in Slack `mrkdwn`, with link unfurling off. A
week with rows posts:

```text
*Deadlines — example-org/my-app*: 3 due within 14 days, 1 overdue
• *2027-03-05* · overdue 5 d · Start, unassigned · *2027-03-20* · in 10 d · Target · <…/issues/8|my-app#8 Both dates> · Low · <@U0000000001> bob
• *2027-03-10* · today · Start, unassigned · <…/issues/5|my-app#5 Start the migration> · <@U0000000001> bob
• *2027-03-12* · in 2 d · Target · <…/issues/9|my-app#9 Renew the certificate> · Medium · carol
```

Each line carries its date or dates, each with how far off it is (`overdue N d`, `today`, `in N d`)
and its kind, then the issue link, the Priority when set, and the mentions. `&`, `<` and `>` in a
title are escaped. A quiet week posts `*Deadlines — example-org/my-app*: nothing due in the next 14
days.`, so a missing post means the check did not run.

## Mentions

An issue with assignees mentions them; one without mentions the `slack-fallback` logins. Each login
is looked up in `slack-users` (`login=SlackMemberID`, one per line, logins matched
case-insensitively) and becomes `<@ID>`, a notification; a login missing from the map is printed as
plain text and notifies nobody.

The map belongs in an Actions variable (`vars.SLACK_USER_MAP`), at the organization level when
several repositories run the check, or in each repository: it pairs people's accounts across two
services, so it is kept out of this public repository and out of the callers' code, and adding a
person is one variable edit rather than a change to every caller.

## Tokens and permissions

`token` (default: the job's `GITHUB_TOKEN`) reaches `gh` as `GH_TOKEN` and needs `issues: read` on
the repository, nothing else. `slack-token` is a Slack bot token with `chat:write`, the bot a member
of the channel; it reaches the script as `SLACK_BOT_TOKEN` and curl as a config read from a pipe,
so it is never on a command line, and it is never printed. Keeping it in a GitHub Environment
restricted to `main` stops a branch's workflow from posting with it.

Slack's `channel_not_found` or `not_in_channel` means the bot cannot post there: invite it, or pass
the channel ID.

## Running it locally

From a checkout of this repository, with `gh` logged in or `GH_TOKEN` set, and to post,
`SLACK_BOT_TOKEN` in the environment:

```sh
bin/check-deadlines --repo OWNER/REPO --dry-run
bin/check-deadlines --repo OWNER/REPO --today 2027-03-10 --days 7 --dry-run
bin/check-deadlines --repo OWNER/REPO --slack-channel '#team-alerts' \
  --slack-users "$(cat users.txt)" --slack-fallback 'alice bob'
```

| exit | meaning |
|---|---|
| 0 | reported, and posted when a channel was given without `--dry-run` |
| 1 | the GitHub read failed (a `gh` error or a GraphQL `errors` response; never an empty list), or the Slack post did (a non-200 status or `ok` not `true`, Slack's `error` printed) |
| 2 | usage, including a channel without `SLACK_BOT_TOKEN` |
