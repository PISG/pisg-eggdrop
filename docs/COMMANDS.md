# Commands

Replies to people are `NOTICE`s to that person. Only the short hello and goodbye lines go to a channel.

## Everyone

| Command | Where | What happens |
| --- | --- | --- |
| `/msg pisg !request #chan` | private message | Queues the request and tells the ops. Answers `Got it. Requests are approved by hand…`. Refuses with a reason when the channel is already waiting, the name is reserved, you already have 2 requests waiting, the queue is full, or the bot is full. One request per hostmask every `cooldown` seconds. |
| `!stats`, `!pisg` | any channel the bot is in | Sends the caller a NOTICE with that channel's statistics link, plus a link to their personal page if they have one (once per nick and channel every `statscd` seconds). |

## Channel ops and the owner

| Command | Where | What happens |
| --- | --- | --- |
| `!remove` | in the channel | The bot leaves and statistics stop. Logs are kept. Not allowed on protected channels. |
| `/msg pisg !remove #chan` | private message | Same, from outside the channel. The sender must be op in `#chan` (or the bot owner). |

## Ops (in the ops channel only)

| Command | What happens |
| --- | --- |
| `!pending` | Lists waiting requests with who asked and when. |
| `!approve #chan` | Removes the request from the queue, adds the channel, joins, checks X registration. Tells the requester. If the bot is full the request stays in the queue. |
| `!decline #chan [reason]` | Removes the request and sends the reason (if any) to the requester. |

"Op" means: owner flag `n` on the bot, or `@` in the ops channel. Anyone else gets a notice.
The ops channel name is never sent to ordinary users.

## Profiles (`pisg-id.tcl`)

| Command | Where | What happens |
| --- | --- | --- |
| `!pisg` | `#pisg` | Replaced: now answered by `pisg-service.tcl` in every channel (see `!stats`). |
| `!id` | `#pisg` | Starts a private Q&A: nick, other nicks, avatar URL, sex, link. The answers become a pisg `<user …>` line and wait for approval. A session that is silent for 10 minutes ends. |
| `!confirm <nick>` | ops channel | Adds the profile to `profiles.cfg`. The requester is told. |
| `!deny <nick>` | ops channel | Drops it. The requester is told. |

## Owner

| Command | What happens |
| --- | --- |
| `/msg pisg !rebuild` | Rewrites `channels.auto.cfg` from `channels.txt`, for example after dropping a history log in `history/`. |

## Automatic housekeeping

Every `sweep_mins` minutes the bot leaves any non-protected channel where it has been alone for `empty_grace`
sweeps in a row or nobody has spoken for `idle_days` days. It says one line in the channel
(`Leaving due to inactivity. /msg pisg !request #chan again…`) and the channel can be requested again.

## Profiles (`pisg-profile.tcl`)

Everything is a private message to the bot (`/msg pisg pisginfo …`), or `!pisginfo …` in a channel. The person must be logged in to
X with `+x`: a profile belongs to the **account**, so changing nick is fine and nobody can edit somebody else's.

| Command | What it does |
| --- | --- |
| `pisginfo <nick> [male\|female] [avatar-url] [link]` | Creates or changes your profile. Any part can be given later, alone. The avatar must be an `https` address ending in `.png .jpg .gif .webp`; the link an `https` address or an e-mail. |
| `pisgbio <text>` | A short line about you (160 characters, quotes, `< > =` and backticks removed). `pisgbio off` removes it. |
| `pisgmerge <name>` | From each of your other nicks: counts that nick as `<name>`. |
| `pisgname <nick>` | Chooses which of your merged nicks the statistics display. The old name stays counted as yours. |
| `pisgunmerge <nick>` | Stops counting `<nick>` as yours. |
| `pisgshow [name]` | Shows a profile (yours without a name). |
| `pisgdel` | Deletes your profile. |
| `pisgdeluser <name>` | Bot owners only: deletes anybody's profile. |
| `pisghelp [command]` | What each command does. |
| `!pisgstats` | In a channel: the address of its statistics page. |

Profiles are written to `usersfile` (`/srv/pisg/users.cfg` in the examples) as `<user nick="…" alias="…" sex="…" pic="…" link="…" bio="…" owner="account">`
lines, which pisg reads through an `<include>`. Changing more than 30 times an hour, or twice within 2 seconds, is refused.

**Which name is shown?** People who never choose are shown under the nick of their profile. For people merged automatically by
`scripts/pisg-autoalias.py` (nicks that share an X account) the name is the **busiest nick** of the group.
