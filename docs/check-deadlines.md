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

The job summary (and stdout) gets a line `N open issues read, M with a date.`, then a table with
Date, Days left, Kind (`Target` or `Start`), Issue (`repo#N`, linked), Title, Priority and
Assignees, or the line `Nothing due in the next N days.`. The outputs are `due`, the rows;
`overdue`, the rows whose `Target date` is past; `issues`, the open issues read; and `dated`, the
issues with a value in the target or the start field.

## Message

One `chat.postMessage` to `slack-channel` per run, in Slack `mrkdwn`, with link unfurling off. A
week with rows posts, for 2027-03-10:

```text
*Deadlines — example-org/my-app*: 4 due within 14 days, 1 overdue (6 open issues, 5 dated)
• *2027-03-05* · since 5 d · Start, unassigned · *2027-03-20* · in 10 d · Target · <https://github.com/example-org/my-app/issues/8|my-app#8 Both dates> · Low · <@U0000000001> bob
• *2027-03-08* · overdue 2 d · Target · <https://github.com/example-org/my-app/issues/1|my-app#1 Renew the certificate> · High · <@U0000000001>
• *2027-03-10* · today · Start, unassigned · <https://github.com/example-org/my-app/issues/5|my-app#5 Start the migration> · <@U0000000001> bob
• *2027-03-12* · in 2 d · Target · <https://github.com/example-org/my-app/issues/9|my-app#9 Move the backups> · Medium · carol
```

Each line carries its date or dates, each with how far off it is and its kind, then the issue link,
the Priority when set, and the mentions. A Target date reads `overdue N d`, `today` or `in N d`; a
Start date reads `today` or `since N d`, never overdue, so the header's overdue count is the rows
with a past Target date. `&`, `<` and `>` in a title are escaped. A quiet week posts
`*Deadlines — example-org/my-app*: nothing due in the next 14 days (6 open issues, 5 dated).`

The post shows the run happened, and the counts show the fields were read: `0 dated` on a
repository that has dated issues means the field names or the token are wrong.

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
| 1 | the GitHub read failed (a `gh` error or a GraphQL `errors` response; never an empty list), or the Slack post did (curl failed or exceeded 30 s, a non-200 status, or `ok` not `true`, Slack's `error` printed) |
| 2 | usage, including a channel without `SLACK_BOT_TOKEN` |
