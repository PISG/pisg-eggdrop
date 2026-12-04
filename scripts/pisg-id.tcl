# pisg-id.tcl - guided profile signup for #pisg, queued for ops approval.
#
#   !pisg   (in #pisg)         -> greeting + command list, posted in the channel
#   !id     (in #pisg)         -> starts a private, step-by-step Q&A (nickname, aliases,
#                                  avatar URL, sex, link). Answers become a pisg <user ...>
#                                  line, queued for the ops to approve.
#   !confirm <nick> / !deny <nick>   (ops channel only, ops/owner only) -> approve or drop
#                                  a queued request. Approved lines are appended to
#                                  /srv/pisg/profiles.cfg, which the main pisg.cfg includes.
#
# The ops-approval channel's name is never sent to a user in any reply - only "the ops".
#
# Load from eggdrop.conf, after pisg-service.tcl:  source scripts/pisg-id.tcl

namespace eval pisgid {
    variable svc
    array set svc {
        pubchan    "#pisg"
        opschan    "#pisg.ops"
        profiles   "/srv/pisg/profiles.cfg"
        timeout    600
        sweepmins  2
    }

    # ---- conversation + queue state --------------------------------------------------------
    # convo(lowercased-nick) = dict: step name uhost account nick aliases pic sex link last
    variable convo
    array set convo {}
    # pending(lowercased-claimed-name) = dict: line requester uhost account ts
    variable pending
    array set pending {}

    # bind pub - !pisg    pisgid::pub_pisg  (now answered by pisg-service.tcl)
    bind pub - !id      pisgid::pub_id
    bind pub - !confirm pisgid::pub_confirm
    bind pub - !deny    pisgid::pub_deny
    bind msgm - *       pisgid::msg_reply

    # ---- small validators (same style as the other pisg bot scripts) -----
    proc valid_nick {n} { return [regexp {^[A-Za-z_\[\]\\`^{|}][A-Za-z0-9_\-\[\]\\`^{|}]{0,29}$} $n] }
    proc valid_url {u} {
        if {[string length $u] > 300} { return 0 }
        if {![regexp {^https?://([A-Za-z0-9.-]+)(:[0-9]+)?(/[^\s"'<>\\]*)?$} $u -> host]} { return 0 }
        return [regexp {^([A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?\.)+[A-Za-z]{2,}$} $host]
    }
    proc valid_image {u} {
        return [expr {[valid_url $u] && [regexp -nocase {^[^?#]*\.(png|jpe?g|gif|webp)([?#].*)?$} $u]}]
    }
    proc skippable {s} { return [expr {[string equal -nocase $s "none"] || [string equal -nocase $s "skip"]}] }
    proc clean {s} { regsub -all {[\x00-\x1f\x7f]} $s " " s; return [string trim $s] }

    # The services account behind nick/uhost, or "" if not identified.
    proc account {nick uhost} {
        if {[llength [info commands getaccount]] && ![catch {getaccount $nick} a]} {
            if {$a ne "" && $a ne "*"} { return [string tolower $a] }
        }
        if {[regexp {^[^@]*@([^.@]+)\.users\.undernet\.org$} $uhost -> acct]} { return [string tolower $acct] }
        return ""
    }

    proc tell {nick msg} { puthelp "PRIVMSG $nick :$msg" }

    # ---- !pisg / greeting -------------------------------------------------------------------
    proc pub_pisg {nick uhost hand chan text} {
        variable svc
        if {![string equal -nocase $chan $svc(pubchan)]} { return 0 }
        puthelp "PRIVMSG $chan :Hi! I'm the pisg stats bot for this channel. Commands: !id - set up your profile (nickname, avatar, sex, link) for the stats page | !stats - get this channel's stats link"
        return 1
    }

    # ---- !id / start the interview ------------------------------------------------------------
    proc pub_id {nick uhost hand chan text} {
        variable svc
        variable convo
        if {![string equal -nocase $chan $svc(pubchan)]} { return 0 }
        puthelp "PRIVMSG $chan :A private message will be sent to you, please reply."
        set key [string tolower $nick]
        dict set convo($key) step nick
        dict set convo($key) nick $nick
        dict set convo($key) uhost $uhost
        dict set convo($key) account [account $nick $uhost]
        dict set convo($key) aliases ""
        dict set convo($key) pic ""
        dict set convo($key) sex ""
        dict set convo($key) link ""
        dict set convo($key) last [clock seconds]
        tell $nick "Let's set up your profile. What's your usual nickname (the one people know you by)?"
        return 1
    }

    # ---- the interview steps ------------------------------------------------------------------
    # Each returns nothing; they either advance convo($key) to the next step and ask the next
    # question, or re-ask the current one with a hint on what was wrong.
    proc step_nick {key nick text} {
        variable convo
        set n [clean $text]
        if {![valid_nick $n]} {
            tell $nick "That doesn't look like a valid IRC nickname. Try again - what's your usual nickname?"
            return
        }
        dict set convo($key) pending_nick $n
        dict set convo($key) step nick_confirm
        tell $nick "You said your nickname is: $n - confirm? (yes/no)"
    }

    proc step_nick_confirm {key nick text} {
        variable convo
        set a [string tolower [clean $text]]
        if {[lsearch -exact {yes y yeah yep confirm correct} $a] >= 0} {
            dict set convo($key) name [dict get $convo($key) pending_nick]
            dict set convo($key) step aliases
            tell $nick "Do you have other nicknames? This includes alt nicks like Bob- or Bob_ - this is important, it links your accounts together in the stats. (space separated, or say \"none\")"
        } elseif {[lsearch -exact {no n nope} $a] >= 0} {
            dict set convo($key) step nick
            tell $nick "OK, what's your usual nickname?"
        } else {
            tell $nick "Please reply with yes or no - is your nickname [dict get $convo($key) pending_nick]?"
        }
    }

    proc step_aliases {key nick text} {
        variable convo
        set a [clean $text]
        if {[skippable $a]} { set a "" }
        dict set convo($key) aliases $a
        dict set convo($key) step avatar
        tell $nick "Do you have a picture? Give me a URL that points directly to an image (ending in .png/.jpg/.gif/.webp), or say \"none\"."
    }

    proc step_avatar {key nick text} {
        variable convo
        set u [clean $text]
        if {[skippable $u]} {
            dict set convo($key) pic ""
        } elseif {![valid_image $u]} {
            tell $nick "That doesn't look like a direct link to an image (needs to start with http(s):// and end in .png/.jpg/.gif/.webp). Try again, or say \"none\"."
            return
        } else {
            dict set convo($key) pic $u
        }
        dict set convo($key) step sex
        tell $nick "Are you male or female? Reply with just m or f."
    }

    proc step_sex {key nick text} {
        variable convo
        set s [string tolower [clean $text]]
        if {$s ne "m" && $s ne "f"} {
            tell $nick "Please reply with just m or f."
            return
        }
        dict set convo($key) sex $s
        dict set convo($key) step link
        tell $nick "Last one: a link for your profile (a website, social profile, etc.), or say \"none\"."
    }

    proc step_link {key nick text} {
        variable convo
        set u [clean $text]
        if {[skippable $u]} {
            dict set convo($key) link ""
        } elseif {![valid_url $u]} {
            tell $nick "That doesn't look like a valid link (needs to start with http:// or https://). Try again, or say \"none\"."
            return
        } else {
            dict set convo($key) link $u
        }
        finish $key $nick
    }

    # ---- wrap-up: build the <user> line, queue it, tell the requester and the ops -------------
    proc buildline {info} {
        set l "<user nick=\"[dict get $info name]\""
        if {[dict get $info aliases] ne ""} { append l " alias=\"[dict get $info aliases]\"" }
        if {[dict get $info pic]     ne ""} { append l " pic=\"[dict get $info pic]\"" }
        append l " sex=\"[dict get $info sex]\""
        if {[dict get $info link]    ne ""} { append l " link=\"[dict get $info link]\"" }
        if {[dict get $info account] ne ""} { append l " owner=\"[dict get $info account]\"" }
        append l ">"
        return $l
    }

    proc finish {key nick} {
        variable convo
        variable pending
        variable svc
        set info $convo($key)
        set line [buildline $info]
        set namekey [string tolower [dict get $info name]]
        set pending($namekey) [dict create line $line requester [dict get $info nick] \
            uhost [dict get $info uhost] account [dict get $info account] ts [clock seconds]]
        unset convo($key)

        tell $nick "Got everything, thanks! This has been sent to the ops for approval."

        set who [dict get $info account]
        if {$who eq ""} { set who "not identified" } else { set who "account: $who" }
        puthelp "PRIVMSG $svc(opschan) :New profile request from [dict get $info nick] ($who)."
        puthelp "PRIVMSG $svc(opschan) :$line"
        puthelp "PRIVMSG $svc(opschan) :!confirm [dict get $info name] or !deny [dict get $info name]"
    }

    # ---- routes an incoming private message to whichever step is waiting on this nick --------
    proc msg_reply {nick uhost hand text} {
        variable convo
        set key [string tolower $nick]
        if {![info exists convo($key)]} { return 0 }
        dict set convo($key) last [clock seconds]
        switch -exact -- [dict get $convo($key) step] {
            nick         { step_nick         $key $nick $text }
            nick_confirm { step_nick_confirm $key $nick $text }
            aliases      { step_aliases      $key $nick $text }
            avatar       { step_avatar       $key $nick $text }
            sex          { step_sex          $key $nick $text }
            link         { step_link         $key $nick $text }
        }
        return 1
    }

    # ---- ops approval -------------------------------------------------------------------------
    proc isops {nick hand chan} {
        if {$hand ne "*" && [matchattr $hand n]} { return 1 }
        if {[validchan $chan] && [onchan $nick $chan] && [isop $nick $chan]} { return 1 }
        return 0
    }

    # Merge one <user ...> line into profiles.cfg, replacing any existing entry for the same
    # nick (case-insensitive) so re-approving an updated profile doesn't duplicate it.
    proc store_profile {name line} {
        variable svc
        set data ""
        if {[file exists $svc(profiles)]} {
            set f [open $svc(profiles) r]; fconfigure $f -encoding utf-8
            set data [read $f]; close $f
        }
        set kept {}
        foreach l [split $data "\n"] {
            set t [string trim $l]
            if {$t eq "" || [string match "#*" $t]} { continue }
            if {[regexp {nick="([^"]*)"} $t -> n] && [string equal -nocase $n $name]} { continue }
            lappend kept $t
        }
        lappend kept $line
        set out "# pisg profiles approved via #pisg !id - managed by pisg-id.tcl, do not edit by hand.\n"
        append out [join $kept "\n"] "\n"
        set tmp "$svc(profiles).tmp[pid]"
        set f [open $tmp w 0664]; fconfigure $f -encoding utf-8
        puts -nonewline $f $out; close $f
        catch {file attributes $tmp -permissions 0664}
        file rename -force -- $tmp $svc(profiles)
    }

    proc pub_confirm {nick uhost hand chan text} {
        variable svc
        variable pending
        if {![string equal -nocase $chan $svc(opschan)]} { return 0 }
        if {![isops $nick $hand $chan]} {
            puthelp "NOTICE $nick :Only an op here (or the bot owner) can do that."
            return 1
        }
        set target [string trim $text]
        set key [string tolower $target]
        if {$target eq "" || ![info exists pending($key)]} {
            puthelp "PRIVMSG $chan :No pending request for \"$target\"."
            return 1
        }
        set p $pending($key)
        store_profile $target [dict get $p line]
        unset pending($key)
        puthelp "PRIVMSG $chan :$nick approved $target's profile - added, will show up in the next stats update."
        catch { tell [dict get $p requester] "Good news - your pisg profile was approved by the ops!" }
        return 1
    }

    proc pub_deny {nick uhost hand chan text} {
        variable svc
        variable pending
        if {![string equal -nocase $chan $svc(opschan)]} { return 0 }
        if {![isops $nick $hand $chan]} {
            puthelp "NOTICE $nick :Only an op here (or the bot owner) can do that."
            return 1
        }
        set target [string trim $text]
        set key [string tolower $target]
        if {$target eq "" || ![info exists pending($key)]} {
            puthelp "PRIVMSG $chan :No pending request for \"$target\"."
            return 1
        }
        set p $pending($key)
        unset pending($key)
        puthelp "PRIVMSG $chan :$nick denied $target's profile request."
        catch { tell [dict get $p requester] "Your pisg profile request wasn't approved. You're welcome to try !id again in #pisg." }
        return 1
    }

    # ---- idle cleanup, so an abandoned conversation doesn't sit forever -----------------------
    proc sweep {} {
        variable svc
        variable convo
        set now [clock seconds]
        foreach key [array names convo] {
            if {($now - [dict get $convo($key) last]) > $svc(timeout)} {
                catch { tell [dict get $convo($key) nick] "Your !id session timed out. Type !id in $svc(pubchan) again when you're ready." }
                unset convo($key)
            }
        }
        timer $svc(sweepmins) pisgid::sweep
    }
    timer $svc(sweepmins) pisgid::sweep

    putlog "pisgid: loaded"
}
