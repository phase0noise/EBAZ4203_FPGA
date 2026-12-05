# xsdb: leave the Zynq CPUs as if no debugger had ever been attached.
# hw_server arms "reset vector catch" (DBGVCR bit 0) on both Cortex-A9 cores while it is connected. That
# setting lives in the debug domain and survives every reset except power-on, so if hw_server is not
# shut down cleanly the NEXT board reset freezes CPU0 at address 0 (a silent, dead-looking board).
# This clears DBGVCR on both cores and resumes any core that is already caught.
connect -xvc-url TCP:127.0.0.1:2542
after 4000
proc clear_catch {} {
    targets -set -filter {name =~ "APU*"}
    foreach base {0xF8890000 0xF8892000} {
        mwr -force [expr {$base + 0xFB0}] 0xC5ACCE55     ;# unlock memory-mapped debug registers
        mwr -force [expr {$base + 0x1C}] 0               ;# DBGVCR: no vector catch
    }
}
proc resume_caught {} {
    foreach core {"*#0" "*#1"} {
        if {[catch {targets -set -filter "name =~ \"$core\""} err]} continue
        if {[string match "*Stopped*" [state]]} { con; puts "XSDB resumed [lindex [split [state] :] 0] core $core" }
    }
}
clear_catch
if {[info exists ::argv] && [lindex $::argv 0] eq "reset"} {
    targets -set -filter {name =~ "APU*"}
    rst -system
    after 1000
    clear_catch
    puts "XSDB system reset issued"
}
resume_caught
targets -set -filter {name =~ "APU*"}
foreach {cpu base} {0 0xF8890000 1 0xF8892000} {
    mwr -force [expr {$base + 0xFB0}] 0xC5ACCE55
    puts "XSDB cpu$cpu DBGVCR = [mrd -force -value [expr {$base + 0x1C}]]"
}
disconnect
