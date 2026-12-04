# Configuration

Each script keeps its settings in an `array set svc { … }` block right below the header. They are plain Tcl; restart
or rehash the bot after a change.

## `pisg-service.tcl` (`pisgsvc`)

| Key | Default | Meaning |
| --- | --- | --- |
| `dir` | `/srv/pisg` | Shared folder (group `pisg`, setgid). |
| `logdir` | `/srv/pisg/logs` | One `<name>.log` per channel. |
| `histdir` | `/srv/pisg/history` | Optional old logs, `<name>.log`, read by pisg before the live log. |
| `list` | `/srv/pisg/channels.txt` | Approved channels: `<#chan> <requester> <unixtime> <announced 0\|1>`. |
| `cfg` | `/srv/pisg/channels.auto.cfg` | pisg config written by the bot. Do not edit. |
| `pendfile` | `/srv/pisg/pending.txt` | Waiting requests: `<#chan> <requester> <unixtime>`. |
| `outdir` | `/var/www/pisg` | Where pisg writes `<name>.html`. |
| `baseurl` | `https://stats.example.org/pisg` | Public address of the statistics, used in messages. |
| `network` | `Undernet` | `Network=` value in the generated pisg blocks. |
| `opschan` | `#pisg.ops` | Where requests are announced and approved. |
| `max` | `40` | Channels the bot will hold. Keep it under the network's per-connection limit. |
| `pend_max` | `25` | Requests waiting at once, everybody together. |
| `pend_each` | `2` | Requests waiting at once for one nick. |
| `pend_days` | `7` | A request nobody answered is dropped after this many days, and its author told. |
| `cooldown` | `30` | Seconds between two `!request` from the same hostmask. |
| `statscd` | `10` | Seconds between two `!stats` from one nick in one channel. |
| `regmode` | `R` | Channel mode that proves registration. A channel without it is rejected after joining. |
| `regwait` | `20` | Seconds to wait for the mode answer before rejecting. |
| `reserved` | see file | Channel names that can not be requested because their page name would clash with a site page (`index`, `privacy`, `fr`, `u`…). Add every file or folder name your site uses. |
| `protected` | `{#pisg}` | Channels `!remove` and the sweep leave alone. |
| `always` | `{}` | Channels logged even when not in `channels.txt`. |
| `static` | `{}` | Channels that have a hand-written statistics page. |
| `logflags` | `jpk` | Eggdrop log flags written to each channel log (joins, public, kicks). |
| `idle_days` | `14` | No chatter for this long → the bot leaves. |
| `empty_grace` | `2` | Sweeps in a row alone in a channel → the bot leaves. |
| `sweep_mins` | `15` | Minutes between sweeps. |

### Channel names and page names

A channel becomes a file name with `safename`: lowercase, `a-z 0-9 _ -` kept, every other character written as `~hex`
(`#C++` → `c~2b~2b`). That makes path tricks impossible and keeps URLs safe. Nothing else decides where a page goes,
so `reserved` is the only protection against a channel called `#index` overwriting your front page.

## `pisg-id.tcl` (`pisgid`)

| Key | Default | Meaning |
| --- | --- | --- |
| `pubchan` | `#pisg` | The channel where `!pisg` and `!id` work. |
| `opschan` | `#pisg.ops` | Where profiles are approved. |
| `profiles` | `/srv/pisg/profiles.cfg` | pisg `<user …>` lines of approved profiles. |
| `timeout` | `600` | Seconds of silence that end a `!id` session. |
| `sweepmins` | `2` | Minutes between checks for dead sessions. |

## `pisg-github.tcl` (`ghnotify`)

| Key | Default | Meaning |
| --- | --- | --- |
| `chan` | `#pisg` | Where the lines are said. The bot must be in it. |
| `script` | `scripts/gh-notify.py` | Path of the Python helper, from the bot's folder. |
| `state` | `gh-notify.json` | The newest commit and release already announced. Delete it to start again silently. |
| `repo` | `PISG/pisg` | GitHub repository. |
| `branch` | `master` | Branch whose commits are announced. |
| `label` | `PISG` | Tag at the start of every line: `[PISG] …`. |
| `mins` | `5` | Minutes between checks. |

`gh-notify.py` can be run by hand to test:

```sh
python3 scripts/gh-notify.py --repo PISG/pisg --branch master --label PISG --state /tmp/state.json
```

At most 5 lines are printed per run; more commits are summarised in one line with a link.

## Files the scripts write

| File | Written by | Contains |
| --- | --- | --- |
| `channels.txt` | `pisg-service.tcl` | approved channels, who asked, when |
| `pending.txt` | `pisg-service.tcl` | waiting requests |
| `channels.auto.cfg` | `pisg-service.tcl` | pisg `<channel>` blocks |
| `logs/<name>.log` | Eggdrop | the channel conversation |
| `profiles.cfg` | `pisg-id.tcl` | approved profile lines |
| `gh-notify.json` | `gh-notify.py` | last announced commit and release |

## `pisg-netlist.tcl` (`netlist`)

| Key | Default | Meaning |
| --- | --- | --- |
| `network` | `Undernet` | Name written in the file. |
| `out` | `/srv/pisg/network-list.json` | The file the bot writes (atomically). `pisg-users.py` copies it next to the pages. |
| `exclude` | `/srv/pisg/network-exclude.txt` | One channel per line that is never listed. |
| `min` | `40` | `LIST >min`: only channels with more people than this. Keep it high: a low value makes the server send thousands of lines. |
| `top` | `60` | How many channels are kept. |
| `mins` | `60` | Minutes between two `LIST` commands. |
| `maxtopic` | `160` | Characters kept of each topic. |
| `block` | adult and spam words | A channel whose name or topic starts a word of this list is left out. |
