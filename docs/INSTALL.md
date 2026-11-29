# Installation

This guide sets up the request service on a Linux server where Eggdrop and pisg run as two different users, which is
the safest layout. If both run as the same user, skip step 1 and use any folder you like for `dir`.

## 1. A shared folder

The bot writes logs and the pisg config; pisg reads them. A group and a setgid folder let each side keep its own
account:

```sh
sudo groupadd pisg
sudo usermod -aG pisg eggdrop        # the user that runs the bot
sudo usermod -aG pisg pisguser       # the user that runs pisg (cron)

sudo mkdir -p /srv/pisg/logs /srv/pisg/history
sudo chown -R root:pisg /srv/pisg
sudo chmod -R 2770 /srv/pisg         # setgid: new files keep the group
```

Log in again (or restart the bot) so the new group applies.

> The logs are the people's conversations. Do not make `/srv/pisg` readable by "others".

## 2. Eggdrop

Copy the scripts next to your other scripts and load them from `eggdrop.conf`:

```tcl
# one log file per channel, named <channel>.log
set keep-all-logs 1
set logfile-suffix ".log"

source scripts/pisg-service.tcl     ;# !request / !approve / !remove / !stats
source scripts/pisg-id.tcl          ;# !id profiles (optional)
source scripts/pisg-github.tcl      ;# patch notes from GitHub (optional)
```

Make sure the bot sits in the ops channel (default `#pisg.ops`): in Eggdrop, `.+chan #pisg.ops`.

Give the people who may answer requests op status in that channel, or the owner flag `n` on the bot.
Anyone else gets "Only an op here (or the bot owner) can do that."

Edit the `svc` array at the top of `pisg-service.tcl`: at least `outdir`, `baseurl`, `opschan`, `max` and `protected`.

## 3. pisg

Add two includes to your `pisg.cfg`:

```ini
<include="/srv/pisg/channels.auto.cfg">
<include="/srv/pisg/profiles.cfg">
```

`channels.auto.cfg` is rewritten by the bot, `profiles.cfg` by `!id`. Neither exists on day one; create empty files
(`touch`) if pisg complains.

Run pisg from cron, for example every three hours:

```cron
5 */3 * * * cd /home/pisguser/pisg && ./pisg >> pisg_cron.log 2>&1
```

## 4. Try it

1. From another nick: `/msg pisg !request #test`. You get "Requests are approved by hand".
2. In the ops channel the bot says `Channel request: #test from <nick> …`. Answer `!approve #test`.
3. The bot joins `#test`. If the channel is registered with X it says hello there; if not it leaves and tells you.
4. At the next pisg run the page `<baseurl>/test` exists.

If nothing happens, look at the partyline log for lines starting with `pisgsvc:`.

## 5. Patch notes in the channel (optional)

`pisg-github.tcl` runs `gh-notify.py` every 5 minutes. It remembers the last commit and release it said, in one JSON
file, and prints one line per new commit:

```
[PISG] some-dev: Fix the lone wolf role https://github.com/PISG/pisg/commit/abc1234
```

The first run prints nothing, it only learns where the repository is. The GitHub API allows 60 unauthenticated
requests per hour per IP; two requests every 5 minutes is far below that.

To follow another repository, change `repo`, `branch` and `label` in the `ghnotify` array. The label is the tag at the
start of each line, so a project and a website can announce side by side without being confused.

## Updating

Replace the files, then `.rehash` (or `kill -HUP` the bot). The scripts reload their timers without duplicating them.
