# pisg-service.tcl - "bot-in-channel" stats service for eggdrop 1.10
#
# /msg pisg !request #chan   -> the request is QUEUED (nothing joins yet) and the ops are told in
#                               the ops channel. An op (or the bot owner) answers there:
#                                 !approve #chan | !decline #chan [reason] | !pending
#                               On approval the bot joins #chan, checks the channel is registered
#                               with X (channel mode +R), then notices the requester and says hello
#                               in the channel; the stats page appears on the next pisg run.
#                               If the channel is NOT registered with X, the bot says so, parts
#                               again and tells the requester to register it first.
#                               Queue: /srv/pisg/pending.txt (<#chan> <requester> <unixtime>),
#                               max pend_max entries, pend_each per person, dropped after pend_days.
# Replies to people are NOTICEs to that person (never a channel message that pings everyone),
# except the 1-2 line hello/goodbye that happens in the channel itself.
# /msg pisg !remove #chan    -> (channel op or bot owner) bot parts, stats stop updating (logs are kept)
# /msg pisg !stats [#chan]   -> shows the stats URL
# !stats and !pisg work in every channel the bot is in: NOTICE to the caller with the channel link
# and, if they have a personal page, their /u/ link.
# !remove works inside the channel (or by msg with a channel name). #pisg is protected.
# /msg pisg !rebuild         -> (bot owner) regenerate channels.auto.cfg, e.g. after adding a history log
#
# Adding an old log for a channel: put an eggdrop-format log (timestamps inside, any size) at
#   /srv/pisg/history/<name>.log     (<name> = the channel without "#", lowercase)
# then /msg pisg !rebuild. PISG reads the history file first, then the live logs/<name>.log.
#
# Housekeeping, so the free service doesn't accumulate dead channels:
#  - A freshly requested channel is checked for the X "registered" mode (+R) right after joining
#    (an explicit MODE query, handled in raw_modeis). Unregistered -> rejected, channel removed.
#    Channels added by hand (.+chan, not through !request) are never checked this way - only the
#    self-service !request path is gated.
#  - Every svc(sweep_mins) minutes, sweep_health parts (and un-registers) any non-protected
#    channel that's either had nobody but the bot in it for svc(empty_grace) sweeps in a row, or
#    has had no channel chatter for svc(idle_days) days. Both cases leave the same one-line
#    "leaving due to inactivity, !request me again" message in the channel.
#
# Needs: /srv/pisg (group pisg, setgid, group writable) with logs/ inside.
# Load from eggdrop.conf:   source scripts/pisg-service.tcl
#
# Files it manages (all inside /srv/pisg):
#   channels.txt       one line per channel: <#chan> <requester> <unixtime> <announced 0|1>
#   channels.auto.cfg  generated pisg <channel> blocks, included from the main pisg.cfg
#   logs/<name>.log    one eggdrop log per channel (eggdrop.conf: keep-all-logs 1, logfile-suffix ".log";
#                      the script registers the base name without ".log", eggdrop appends the suffix)
#   (pisg, running as the web user, writes <outdir>/<name>.html, served at <baseurl>/<name>)

namespace eval pisgsvc {
    variable svc
    array set svc {
        dir        "/srv/pisg"
        logdir     "/srv/pisg/logs"
        outdir     "/var/www/pisg"
        list       "/srv/pisg/channels.txt"
        cfg        "/srv/pisg/channels.auto.cfg"
        network    "Undernet"
        baseurl    "https://stats.example.org/pisg"
        reserved   {index themes readme recache dark-style index-cache channels privacy fr u pisg}
        max        40
        cooldown   30
        logflags   "jpk"
        always     {}
        static     {}
        protected  {#pisg}
        histdir    "/srv/pisg/history"
        statscd    10
        regmode    "R"
        regwait    20
        idle_days  14
        sweep_mins 15
        empty_grace 2
        opschan    "#pisg.ops"
        pendfile   "/srv/pisg/pending.txt"
        pend_max   25
        pend_each  2
        pend_days  7
    }
    variable last
    array set last {}
    # channels this script has already registered a logfile for (reset on every load/rehash,
    # because eggdrop drops its logfiles on rehash)
    variable logged
    array unset logged
    variable statslast
    array unset statslast
    # channels whose registration (mode +R) we're waiting to hear back about, set only for
    # channels going through !request - never for channels added by hand
    variable checking
    array unset checking
    # last time (unix seconds) anyone said anything in a channel we're tracking
    variable activity
    array unset activity
    # consecutive sweep_health ticks a channel has had nobody in it but the bot
    variable emptystreak
    array unset emptystreak

    bind msg - !request pisgsvc::msg_request
    # Requests wait for a human: ops/owner answer in the ops channel only.
    bind pub - !approve pisgsvc::pub_approve
    bind pub - !decline pisgsvc::pub_decline
    bind pub - !pending pisgsvc::pub_pending
    bind msg - !remove  pisgsvc::msg_remove
    bind pub - !remove  pisgsvc::pub_remove
    bind pub - !stats   pisgsvc::pub_stats
    bind pub - !pisg    pisgsvc::pub_stats
    bind msg n !rebuild pisgsvc::msg_rebuild
    # Whatever channel the bot joins (requested, or added by hand with .+chan) gets logged.
    bind join - *       pisgsvc::selfjoin
    # Reply to our own explicit MODE query, to learn whether a just-joined channel has +R.
    bind raw  - 324     pisgsvc::raw_modeis
    # Tracks channel chatter, for the inactivity sweep.
    bind pubm - *       pisgsvc::track_activity

    # ---- helpers -------------------------------------------------------------------------------

    # Channel names we accept. Whitelist keeps Tcl/list metacharacters and quotes out of the config.
    proc okname {chan} {
        return [regexp {^#[A-Za-z0-9_.~^|=+!-]{1,49}$} $chan]
    }

    # Filename-safe version of a channel name: lowercase a-z 0-9 _ - kept, everything else ~hex
    # (so "." is never literal and "#.." can never become a path traversal). "~" rather than "%"
    # because Apache decodes %xx in URLs before the rewrite rules see them.
    proc safename {chan} {
        set out ""
        foreach c [split [string tolower [string range $chan 1 end]] ""] {
            if {[regexp {[a-z0-9_-]} $c]} {
                append out $c
            } else {
                append out [format ~%02x [scan $c %c]]
            }
        }
        return $out
    }

    proc atomic_write {path data} {
        set tmp "$path.tmp"
        set fh [open $tmp w]
        puts -nonewline $fh $data
        close $fh
        catch {file attributes $tmp -permissions 0664}
        file rename -force -- $tmp $path
    }

    proc readlist {} {
        variable svc
        set res {}
        if {![file exists $svc(list)]} { return $res }
        set fh [open $svc(list) r]
        while {[gets $fh line] >= 0} {
            set line [string trim $line]
            if {$line eq ""} { continue }
            lappend res [split $line " "]
        }
        close $fh
        return $res
    }

    proc writelist {entries} {
        variable svc
        set data ""
        foreach e $entries { append data [join $e " "] "\n" }
        atomic_write $svc(list) $data
    }

    proc listed {chan} {
        foreach e [readlist] {
            if {[string equal -nocase [lindex $e 0] $chan]} { return 1 }
        }
        return 0
    }

    # Who asked for this channel, or "" if it's not in the list (e.g. added by hand).
    proc requester_of {chan} {
        foreach e [readlist] {
            if {[string equal -nocase [lindex $e 0] $chan]} { return [lindex $e 1] }
        }
        return ""
    }

    proc statsurl {chan} {
        variable svc
        return "$svc(baseurl)/[safename $chan]"
    }

    # Does this channel have a stats page? (requested channels, plus ones set up by hand in pisg.cfg)
    proc hasstats {chan} {
        variable svc
        if {[listed $chan]} { return 1 }
        foreach c $svc(static) {
            if {[string equal -nocase $c $chan]} { return 1 }
        }
        return 0
    }

    proc isprotected {chan} {
        variable svc
        foreach c $svc(protected) {
            if {[string equal -nocase $c $chan]} { return 1 }
        }
        return 0
    }

    # Regenerate the pisg config fragment from channels.txt
    proc writecfg {} {
        variable svc
        set out "# Generated by pisg-service.tcl - do not edit by hand.\n"
        foreach e [readlist] {
            set chan [lindex $e 0]
            set s [safename $chan]
            append out "\n<channel=\"$chan\">\n"
            set hist "$svc(histdir)/$s.log"
            if {[file exists $hist]} { append out "  Logfile=\"$hist\"\n" }
            append out "  Logfile=\"$svc(logdir)/$s.log\"\n"
            append out "  Format=\"eggdrop\"\n"
            append out "  Network=\"$svc(network)\"\n"
            append out "  OutputFile=\"$svc(outdir)/$s.html\"\n"
            append out "</channel>\n"
        }
        atomic_write $svc(cfg) $out
    }

    # Start logging $chan unless it already logs to another file, so nothing is ever written twice.
    # The base name has no ".log": eggdrop appends logfile-suffix (".log") itself.
    # Safe to call repeatedly. Our own logfile is re-declared even when [logfile] still lists it:
    # on a rehash eggdrop marks every logfile as expiring and closes the ones not declared again
    # while the config loads (chanprog.c), and they are still listed at that point.
    proc ensurelog {chan} {
        variable svc
        variable logged
        set key [string tolower $chan]
        if {[info exists logged($key)]} { return }
        set path "$svc(logdir)/[safename $chan]"
        set other 0
        catch {
            foreach l [logfile] {
                if {[string equal -nocase [lindex $l 1] $chan] && [lindex $l 2] ne $path} { set other 1; break }
            }
        }
        if {!$other} {
            file mkdir $svc(logdir)
            logfile $svc(logflags) $chan $path
        }
        set logged($key) 1
    }

    # Make sure the bot is in the channel and logging it. Safe to call repeatedly (rehash/restart).
    proc enable {chan} {
        ensurelog $chan
        if {![validchan $chan]} { channel add $chan }
    }

    proc selfjoin {nick uhost hand chan} {
        variable checking
        variable svc
        if {[isbotnick $nick]} {
            set key [string tolower $chan]
            if {[info exists checking($key)]} {
                # Fresh !request join: hold off on logging/announcing until we hear back
                # whether the channel is registered with X (raw_modeis / modecheck_timeout).
                putquick "MODE $chan"
                utimer $svc(regwait) [list pisgsvc::modecheck_timeout $chan]
            } else {
                if {[catch {ensurelog $chan} err]} { putlog "pisgsvc: cannot log $chan: $err" }
                if {[catch {announce $chan} err]} { putlog "pisgsvc: announce $chan failed: $err" }
            }
        }
        return 0
    }

    # Reply to our own "MODE #chan" query. text is "<ournick> <chan> <modestring> [modeargs...]".
    proc raw_modeis {from keyword text} {
        variable checking
        variable svc
        set parts [split [string trim $text]]
        set chan [lindex $parts 1]
        set modes [lindex $parts 2]
        set key [string tolower $chan]
        if {![info exists checking($key)]} { return 0 }
        unset checking($key)
        if {[string first $svc(regmode) $modes] < 0} {
            reject $chan
        } else {
            if {[catch {ensurelog $chan} err]} { putlog "pisgsvc: cannot log $chan: $err" }
            if {[catch {announce $chan} err]} { putlog "pisgsvc: announce $chan failed: $err" }
        }
        return 0
    }

    # We asked for the modes and never heard back in time - fail closed (reject) rather than
    # silently logging a channel we were never able to confirm is registered.
    proc modecheck_timeout {chan} {
        variable checking
        set key [string tolower $chan]
        if {[info exists checking($key)]} {
            unset checking($key)
            reject $chan
        }
    }

    # Channel isn't registered with X: say so, drop it, tell whoever asked for it.
    proc reject {chan} {
        variable svc
        set requester [requester_of $chan]
        if {[validchan $chan]} {
            puthelp "PRIVMSG $chan :This channel isn't registered with X yet, so I can't collect stats here. Get it registered with X, then ask again with !request $chan."
        }
        if {$requester ne ""} {
            puthelp "NOTICE $requester :$chan isn't registered with X yet (no +$svc(regmode) channel mode). Register it with X, then /msg [set ::botnick] !request $chan again."
        }
        putlog "pisgsvc: rejected $chan (not +$svc(regmode))"
        utimer 2 [list pisgsvc::do_remove $chan]
    }

    # First time the bot is in a newly requested channel: say hello there (once, even across restarts).
    proc announce {chan} {
        variable activity
        set new {}
        set hit 0
        foreach e [readlist] {
            if {[string equal -nocase [lindex $e 0] $chan] && [lindex $e 3] eq "0"} {
                set e [list [lindex $e 0] [lindex $e 1] [lindex $e 2] 1]
                set hit 1
            }
            lappend new $e
        }
        set activity([string tolower $chan]) [clock seconds]
        if {!$hit} { return }
        writelist $new
        puthelp "PRIVMSG $chan :Hi! I'll be collecting stats for $chan from now on. New stats appear every 3 hours: [statsurl $chan]"
        puthelp "PRIVMSG $chan :Channel ops can stop this any time with !remove. Type !stats to see the link again."
    }

    proc canremove {nick hand chan} {
        if {$hand ne "*" && [matchattr $hand n]} { return 1 }
        if {[isprotected $chan]} { return 0 }
        if {[validchan $chan] && [onchan $nick $chan] && [isop $nick $chan]} { return 1 }
        return 0
    }

    proc do_remove {chan} {
        variable activity
        variable emptystreak
        set new {}
        foreach e [readlist] {
            if {![string equal -nocase [lindex $e 0] $chan]} { lappend new $e }
        }
        writelist $new
        writecfg
        if {[validchan $chan]} { channel remove $chan }
        set key [string tolower $chan]
        unset -nocomplain activity($key)
        unset -nocomplain emptystreak($key)
        savechannels
    }

    proc checkjoin {nick chan} {
        if {[validchan $chan] && ![botonchan $chan]} {
            puthelp "NOTICE $nick :I still can't get into $chan (banned, +i, +k or full?). I'll keep trying; use !remove $chan to cancel."
        }
    }

    # ---- commands ------------------------------------------------------------------------------

    proc msg_request {nick uhost hand text} {
        variable svc
        variable last
        variable checking
        global botnick
        set chan [string tolower [lindex [split [string trim $text]] 0]]

        if {![okname $chan]} {
            puthelp "NOTICE $nick :Usage: /msg $botnick !request #channel"
            return 1
        }
        if {[lsearch -exact $svc(reserved) [safename $chan]] >= 0} {
            puthelp "NOTICE $nick :Sorry, that channel name is reserved."
            return 1
        }
        set key [string tolower $uhost]
        set now [clock seconds]
        if {[info exists last($key)] && ($now - $last($key)) < $svc(cooldown)} {
            puthelp "NOTICE $nick :Slow down, try again in a bit."
            return 1
        }
        set last($key) $now

        if {[listed $chan]} {
            puthelp "NOTICE $nick :I'm already in $chan. Stats: [statsurl $chan]"
            return 1
        }
        if {[llength [readlist]] >= $svc(max)} {
            puthelp "NOTICE $nick :Sorry, I'm full right now."
            return 1
        }
        if {[validchan $chan]} {
            puthelp "NOTICE $nick :I'm already in $chan for another reason. Ask the bot owner."
            return 1
        }

        # Nothing joins yet: the request is queued and the ops are told.
        set queue [readpend]
        foreach e $queue {
            if {[string equal -nocase [lindex $e 0] $chan]} {
                puthelp "NOTICE $nick :$chan is already waiting for approval."
                return 1
            }
        }
        set mine 0
        foreach e $queue {
            if {[string equal -nocase [lindex $e 1] $nick]} { incr mine }
        }
        if {$mine >= $svc(pend_each) || [llength $queue] >= $svc(pend_max)} {
            puthelp "NOTICE $nick :Too many requests are waiting right now. Try again later."
            return 1
        }
        lappend queue [list $chan $nick $now]
        writepend $queue
        set acct ""
        if {[llength [info commands getaccount]] && ![catch {getaccount $nick} a] && $a ne "" && $a ne "*" && $a ne "0"} { set acct $a }
        set who [expr {$acct ne "" ? "$nick (account: $acct)" : "$nick (not identified)"}]
        puthelp "PRIVMSG $svc(opschan) :Channel request: $chan from $who. !approve $chan or !decline $chan \[reason\]"
        puthelp "NOTICE $nick :Got it. Requests are approved by hand: I'll message you when $chan is approved or declined."
        putlog "pisgsvc: request $chan queued from $nick"
        return 1
    }

    # ---- approval queue (/srv/pisg/pending.txt: <#chan> <requester> <unixtime>) ----------------

    proc readpend {} {
        variable svc
        set res {}
        if {![file exists $svc(pendfile)]} { return $res }
        set fh [open $svc(pendfile) r]
        while {[gets $fh line] >= 0} {
            set line [string trim $line]
            if {$line ne ""} { lappend res [split $line " "] }
        }
        close $fh
        return $res
    }

    proc writepend {entries} {
        variable svc
        set data ""
        foreach e $entries { append data [join $e " "] "\n" }
        atomic_write $svc(pendfile) $data
        catch {file attributes $svc(pendfile) -permissions 0660}
    }

    proc isops {nick hand} {
        variable svc
        if {$hand ne "*" && [matchattr $hand n]} { return 1 }
        set chan $svc(opschan)
        if {[validchan $chan] && [onchan $nick $chan] && [isop $nick $chan]} { return 1 }
        return 0
    }

    # Take $chan out of the queue; returns its entry, or {} when it was not there.
    proc takepend {chan} {
        set found {}
        set keep {}
        foreach e [readpend] {
            if {[string equal -nocase [lindex $e 0] $chan]} { set found $e } else { lappend keep $e }
        }
        if {$found ne ""} { writepend $keep }
        return $found
    }

    proc opscheck {nick chan} {
        variable svc
        if {![string equal -nocase $chan $svc(opschan)]} { return 0 }
        if {![isops $nick [nick2hand $nick]]} {
            puthelp "NOTICE $nick :Only an op here (or the bot owner) can do that."
            return 0
        }
        return 1
    }

    proc pub_pending {nick uhost hand chan text} {
        variable svc
        if {![string equal -nocase $chan $svc(opschan)]} { return 0 }
        set queue [readpend]
        if {![llength $queue]} {
            puthelp "PRIVMSG $chan :No request is waiting."
            return 1
        }
        foreach e $queue {
            puthelp "PRIVMSG $chan :[lindex $e 0] - [lindex $e 1], [clock format [lindex $e 2] -format {%Y-%m-%d %H:%M}]"
        }
        return 1
    }

    proc pub_approve {nick uhost hand chan text} {
        variable svc
        variable checking
        if {![string equal -nocase $chan $svc(opschan)]} { return 0 }
        if {![opscheck $nick $chan]} { return 1 }
        set target [string tolower [lindex [split [string trim $text]] 0]]
        set e {}
        if {[okname $target]} { set e [takepend $target] }
        if {$e eq ""} {
            puthelp "PRIVMSG $chan :No pending request for \"$target\". !pending lists them."
            return 1
        }
        set chan2 [lindex $e 0]
        set requester [lindex $e 1]
        if {[llength [readlist]] >= $svc(max)} {
            writepend [linsert [readpend] 0 $e]
            puthelp "PRIVMSG $chan :I'm full ($svc(max) channels), $chan2 stays in the queue."
            return 1
        }
        if {[listed $chan2] || [validchan $chan2]} {
            puthelp "PRIVMSG $chan :I'm already in $chan2."
            return 1
        }
        set entries [readlist]
        lappend entries [list $chan2 $requester [clock seconds] 0]
        writelist $entries
        writecfg
        set checking([string tolower $chan2]) 1
        if {[catch {enable $chan2} err]} {
            putlog "pisgsvc: enable $chan2 failed: $err"
            unset -nocomplain checking([string tolower $chan2])
            do_remove $chan2
            puthelp "PRIVMSG $chan :Couldn't add $chan2: $err"
            return 1
        }
        savechannels
        # The hello in the channel (stats URL + !remove hint) is sent by announce() once the
        # JOIN lands and the channel is confirmed registered with X (see raw_modeis / reject).
        puthelp "PRIVMSG $chan :$nick approved $chan2 - joining."
        puthelp "NOTICE $requester :$chan2 was approved. I'm joining it now."
        putlog "pisgsvc: $nick approved $chan2 (requested by $requester)"
        utimer 30 [list pisgsvc::checkjoin $requester $chan2]
        return 1
    }

    proc pub_decline {nick uhost hand chan text} {
        variable svc
        if {![string equal -nocase $chan $svc(opschan)]} { return 0 }
        if {![opscheck $nick $chan]} { return 1 }
        set parts [split [string trim $text]]
        set target [string tolower [lindex $parts 0]]
        set why [string trim [join [lrange $parts 1 end] " "]]
        set e {}
        if {[okname $target]} { set e [takepend $target] }
        if {$e eq ""} {
            puthelp "PRIVMSG $chan :No pending request for \"$target\". !pending lists them."
            return 1
        }
        puthelp "PRIVMSG $chan :$nick declined [lindex $e 0]."
        puthelp "NOTICE [lindex $e 1] :[lindex $e 0] was not approved.[expr {$why ne "" ? " Reason: $why" : ""}]"
        putlog "pisgsvc: $nick declined [lindex $e 0]"
        return 1
    }

    # Requests nobody answered in pend_days days are dropped (and the requester told).
    proc expire_pending {} {
        variable svc
        set limit [expr {[clock seconds] - $svc(pend_days) * 86400}]
        set keep {}
        foreach e [readpend] {
            if {[lindex $e 2] < $limit} {
                puthelp "NOTICE [lindex $e 1] :Your request for [lindex $e 0] expired without an answer. You can ask again."
            } else {
                lappend keep $e
            }
        }
        if {[llength $keep] != [llength [readpend]]} { writepend $keep }
    }

    proc msg_remove {nick uhost hand text} {
        set chan [string tolower [lindex [split [string trim $text]] 0]]
        if {![okname $chan] || ![listed $chan]} {
            puthelp "NOTICE $nick :Usage: /msg [set ::botnick] !remove #channel  (I'm not in that channel for stats?)"
            return 1
        }
        if {![canremove $nick $hand $chan]} {
            puthelp "NOTICE $nick :Only a channel op in $chan (or my owner) can do that.[expr {[isprotected $chan] ? " This channel is protected." : ""}]"
            return 1
        }
        do_remove $chan
        puthelp "NOTICE $nick :Removed $chan. Existing logs are kept."
        return 1
    }

    proc pub_remove {nick uhost hand chan text} {
        set chan [string tolower $chan]
        if {![listed $chan]} { return 0 }
        if {![canremove $nick $hand $chan]} {
            puthelp "NOTICE $nick :Only a channel op (or my owner) can do that.[expr {[isprotected $chan] ? " This channel is protected." : ""}]"
            return 1
        }
        # do_remove parts the channel, so answer first
        puthelp "NOTICE $nick :Okay, no longer collecting stats for $chan. Logs are kept."
        do_remove $chan
        return 1
    }

    proc msg_stats {nick uhost hand text} {
        set chan [string tolower [lindex [split [string trim $text]] 0]]
        if {$chan eq "" || ![okname $chan]} {
            puthelp "NOTICE $nick :Usage: /msg [set ::botnick] !stats #channel"
        } elseif {[hasstats $chan]} {
            puthelp "NOTICE $nick :[statsurl $chan]"
        } else {
            puthelp "NOTICE $nick :I'm not collecting stats for $chan. To add it: /msg [set ::botnick] !request $chan"
        }
        return 1
    }

    # !stats / !pisg in any channel the bot is in -> NOTICE to the caller with the channel's link
    # and, when they have a personal page (/u/<nick>), a second link (rate limited per nick+channel)
    proc pub_stats {nick uhost hand chan text} {
        variable svc
        variable statslast
        set chan [string tolower $chan]
        set key "[string tolower $nick] $chan"
        set now [clock seconds]
        if {[info exists statslast($key)] && ($now - $statslast($key)) < $svc(statscd)} { return 1 }
        set statslast($key) $now
        if {[hasstats $chan]} {
            puthelp "NOTICE $nick :Stats for $chan: [statsurl $chan]"
        } else {
            puthelp "NOTICE $nick :I'm not collecting stats for $chan. To add it: /msg [set ::botnick] !request $chan"
        }
        set page [userpage $nick]
        if {$page ne ""} {
            puthelp "NOTICE $nick :Your stats, $nick: $svc(baseurl)/u/$page"
        }
        return 1
    }

    # safe page name of a nick (same rule as pisg-users.py) if its personal page exists, else ""
    proc userpage {nick} {
        variable svc
        set out ""
        foreach c [split [encoding convertto utf-8 [string tolower $nick]] ""] {
            if {[regexp {[a-z0-9_-]} $c]} { append out $c } else { append out [format ~%02x [scan $c %c]] }
        }
        if {$out ne "" && [file exists "$svc(outdir)/u/$out.html"]} { return $out }
        return ""
    }

    proc msg_rebuild {nick uhost hand text} {
        if {[catch {writecfg} err]} {
            puthelp "NOTICE $nick :Rebuild failed: $err"
        } else {
            puthelp "NOTICE $nick :Rebuilt channels.auto.cfg ([llength [readlist]] channels). Stats update on the next run."
        }
        return 1
    }

    # ---- health sweep: auto-leave empty or dead channels ---------------------------------------

    proc track_activity {nick uhost hand chan text} {
        variable activity
        set activity([string tolower $chan]) [clock seconds]
        return 0
    }

    proc auto_leave {chan why} {
        if {[validchan $chan]} {
            puthelp "PRIVMSG $chan :Leaving due to inactivity. /msg [set ::botnick] !request $chan again if you'd like stats collected here."
        }
        putlog "pisgsvc: auto-leaving $chan ($why)"
        utimer 2 [list pisgsvc::do_remove $chan]
    }

    proc sweep_health {} {
        variable svc
        variable activity
        variable emptystreak
        set now [clock seconds]
        catch {expire_pending}
        foreach e [readlist] {
            set chan [lindex $e 0]
            if {[isprotected $chan]} { continue }
            if {![validchan $chan] || ![botonchan $chan]} { continue }
            set key [string tolower $chan]
            set humans [expr {[llength [chanlist $chan]] - 1}]
            if {$humans <= 0} {
                incr emptystreak($key)
                if {$emptystreak($key) >= $svc(empty_grace)} {
                    auto_leave $chan "empty"
                    continue
                }
            } else {
                set emptystreak($key) 0
            }
            if {![info exists activity($key)]} { set activity($key) $now }
            if {($now - $activity($key)) > ($svc(idle_days) * 86400)} {
                auto_leave $chan "no activity for $svc(idle_days) days"
            }
        }
        utimer [expr {$svc(sweep_mins) * 60}] pisgsvc::sweep_health
    }

    # ---- startup -------------------------------------------------------------------------------

    proc init {} {
        variable svc
        variable activity
        file mkdir $svc(logdir)
        foreach chan $svc(always) {
            if {[catch {ensurelog $chan} err]} { putlog "pisgsvc: cannot log $chan: $err" }
        }
        # After a rehash eggdrop forgets its logfiles: log every channel the bot is in again.
        # Also seed "last active" as right now, so a fresh restart doesn't look idle and get
        # swept before anyone's had a chance to say anything.
        foreach chan [channels] {
            if {[catch {ensurelog $chan} err]} { putlog "pisgsvc: cannot log $chan: $err" }
            set activity([string tolower $chan]) [clock seconds]
        }
        foreach e [readlist] {
            set chan [lindex $e 0]
            if {[catch {enable $chan} err]} { putlog "pisgsvc: enable $chan failed: $err" }
        }
        catch {writecfg}
        utimer [expr {$svc(sweep_mins) * 60}] pisgsvc::sweep_health
        putlog "pisgsvc: loaded, [llength [readlist]] channel(s)"
    }
    init
}
