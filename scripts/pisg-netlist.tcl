# pisg-netlist.tcl - the most popular channels of the whole IRC network, from the server's LIST.
#
# Once an hour the bot asks the server for the channels that have at least `min` people (`LIST >min`; the
# server never lists secret or private channels), keeps the busiest `top` of them and writes
#
#     { "network": "Undernet", "updated": 1795900000, "channels": [ {"n": "#chan", "u": 46, "t": "topic"}, ... ] }
#
# to `out`. scripts/pisg-users.py (PISG) copies that file next to the statistics pages, where the network page
# shows it: name, number of people, topic, and a button to ask for statistics for that channel.
#
# Care taken, because topics are other people's words:
#   * topics are cut to `maxtopic` characters, stripped of colours and control codes, and shown as plain text;
#   * channels whose name or topic contains a word of `block` (adult, spam...) are left out, and so are the
#     channels listed in the `exclude` file, one per line;
#   * the bot does not keep any of it except the latest file.
#
# Load from eggdrop.conf:   source scripts/pisg-netlist.tcl

namespace eval netlist {
    variable svc
    array set svc {
        network   "Undernet"
        out       "/srv/pisg/network-list.json"
        exclude   "/srv/pisg/network-exclude.txt"
        min       40
        top       60
        mins      60
        maxtopic  160
        block     {sex porn xxx masturb nude nsfw incest pedo kiddie warez crack adult fuck}
    }
    variable rows {}
    variable running 0

    bind raw - 321 netlist::raw321
    bind raw - 322 netlist::raw322
    bind raw - 323 netlist::raw323

    proc strip {t} {
        regsub -all {\003\d{0,2}(,\d{1,2})?} $t "" t
        regsub -all {[\x00-\x1f\x7f]} $t " " t
        regsub -all {\s+} $t " " t
        return [string trim $t]
    }
    proc jstr {t} {
        set out ""
        foreach c [split $t ""] {
            scan $c %c code
            if {$c eq "\""} { append out "\\\"" } elseif {$c eq "\\"} { append out "\\\\" } \
            elseif {$code < 32} { append out " " } elseif {$code > 126} { append out [format "\\u%04x" $code] } \
            else { append out $c }
        }
        return $out
    }

    proc raw321 {from key text} { return 0 }
    proc raw322 {from key text} {
        variable running; variable rows
        if {!$running} { return 0 }
        # "<ournick> #channel 46 :topic"
        if {[regexp {^\S+ (\S+) (\d+) :(.*)$} $text -> chan users topic]} { lappend rows [list $chan $users $topic] }
        return 0
    }
    proc raw323 {from key text} {
        variable running
        if {$running} { set running 0; if {[catch {finish} err]} { putlog "netlist: $err" } }
        return 0
    }

    proc blocked {chan topic} {
        variable svc
        set hay "$chan $topic"
        foreach w $svc(block) { if {[regexp -nocase "\\m[string map {+ \\+} $w]" $hay]} { return 1 } }
        return 0
    }
    proc excluded {} {
        variable svc
        set list {}
        if {[file exists $svc(exclude)]} {
            set f [open $svc(exclude) r]
            foreach l [split [read $f] "\n"] { set l [string tolower [string trim $l]]; if {$l ne "" && ![string match "#*" $l]} { lappend list $l } }
            close $f
        }
        return $list
    }

    proc finish {} {
        variable svc; variable rows
        set skip [excluded]
        set keep {}
        foreach r [lsort -integer -decreasing -index 1 $rows] {
            lassign $r chan users topic
            if {[lsearch -exact $skip [string tolower $chan]] >= 0} { continue }
            set topic [string range [strip $topic] 0 [expr {$svc(maxtopic) - 1}]]
            if {[blocked $chan $topic]} { continue }
            lappend keep [list $chan $users $topic]
            if {[llength $keep] >= $svc(top)} { break }
        }
        set json "\{\"network\":\"[jstr $svc(network)]\",\"updated\":[clock seconds],\"channels\":\["
        set first 1
        foreach r $keep {
            lassign $r chan users topic
            if {!$first} { append json "," }
            set first 0
            append json "\{\"n\":\"[jstr $chan]\",\"u\":$users,\"t\":\"[jstr $topic]\"\}"
        }
        append json "\]\}\n"
        set tmp "$svc(out).tmp"
        set f [open $tmp w 0644]; fconfigure $f -encoding ascii; puts -nonewline $f $json; close $f
        file rename -force -- $tmp $svc(out)
        putlog "netlist: [llength $rows] channels with $svc(min)+ people, [llength $keep] published"
        set rows {}
    }

    proc ask {} {
        variable svc; variable running; variable rows
        if {![info exists ::server] || $::server eq ""} { return }                 ;# not connected: nothing to ask
        if {!$running && [llength [info commands putserv]]} {
            set running 1; set rows {}
            putserv "LIST >$svc(min)"
            utimer 90 [list netlist::giveup]
        }
    }
    proc giveup {} { variable running; if {$running} { set running 0; putlog "netlist: no answer from the server" } }

    proc tick {} {
        variable svc
        catch {ask}
        foreach t [utimers] { if {[lindex $t 1] eq "netlist::tick"} { killutimer [lindex $t 2] } }
        utimer [expr {$svc(mins) * 60}] netlist::tick
    }

    # first run a minute after start, then every `mins` minutes; one timer only, even after a rehash
    foreach t [utimers] { if {[lindex $t 1] eq "netlist::tick"} { killutimer [lindex $t 2] } }
    utimer 60 netlist::tick
    putlog "netlist: loaded, LIST >$svc(min) every $svc(mins) min -> $svc(out)"
}
