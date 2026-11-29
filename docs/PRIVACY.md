# Privacy notes

These scripts log conversations and publish statistics. If you run them for other people, you are responsible for what
you keep and show. Nothing here is legal advice. The notes below describe what the scripts do, so you can describe it
truthfully in your own policy (see the [pisg.online](https://github.com/PISG/pisg.online) repository for a complete,
Quebec Law 25 flavoured example).

## What is stored

| Where | What | Who can read |
| --- | --- | --- |
| `logs/<name>.log` | Everything Eggdrop logs for the channel with `logflags`: messages, actions, joins and parts **with `ident@host`**, kicks, modes, topics | group `pisg` only (keep it that way) |
| `channels.txt`, `pending.txt` | channel, nick of the requester, time | group `pisg` |
| `profiles.cfg` | the lines people chose to publish with `!id` | group `pisg`, and the public page |
| memory only | `!id` answers until approved, the hostmask used for the request cooldown | nobody |

## What is published

pisg shows nicks, counts, hours, quotes, topics and kicks. It does **not** print hostmasks. Scripts in this repository
never write a hostmask to a file other than the log itself.

## Choices you should make

* **Retention.** Logs are cumulative and nothing deletes them. Decide how long you keep raw logs, and say it. Dropping
  `ident@host` from old logs (for example after 30 days) removes most of the sensitive part without hurting the
  statistics, which only need the nick.
* **Opt-out.** pisg supports `<user nick="Nick" alias="Nick_ Nick-" ignore="Y">`. Keep those lines in a file of their
  own (`optout.cfg`) and include it from `pisg.cfg`. The person disappears from the pages at the next run.
* **Notice at collection.** Tell people the channel is logged where they will see it: the bot's away message, the
  channel topic, or the join notice.
* **Third parties.** Avatars set with `!id` are loaded from the address the person gave. Say so, or host copies
  yourself.
* **Who answers requests.** The approval step is also a privacy step: a channel is only logged after a human said yes.
