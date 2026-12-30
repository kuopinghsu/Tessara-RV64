# All steps of the FPGA flow, for vivado -mode batch; called by the Makefile:
#   flow.tcl step board out mhz jobs macro:value...      step: boot, sim, bit, prog, run, clean
set defs [lassign $argv step board out mhz jobs]
set here [file normalize [file dirname [info script]]]
set root [file dirname $here]
set out  [file normalize $out]
set name [file tail $out]
set defs [string map {: =} [concat $defs LV_RF_LUTRAM:1 LV_MUL_DSP:1]]
foreach d $defs { if {![regexp {^LV_\w+=\d+$} $d]} { error "wrong option $d" } }

foreach f [glob -nocomplain -directory [file dirname $out] ${name}_*.backup.log] { catch {file delete $f} }     ;# Vivado keeps the logs of all runs

proc say {t} { puts "== $t" }
proc files {dir} {                                    ;# the sources listed in files.f, with their folder
  set f [open $dir/files.f]; set l [split [string trim [read $f]] "\n"]; close $f
  return [lmap x $l {file join $dir [string trim $x]}]
}
# a program with its output on the screen; on Windows the tools of Vivado are batch files
proc run {args} { exec {*}[auto_execok [lindex $args 0]] {*}[lrange $args 1 end] >@stdout 2>@stdout }

# Vivado has the compiler of the MicroBlaze V in its own folder, on every system
proc compiler {} {
  global env
  if {[info exists env(CROSS)]} { return $env(CROSS) }
  foreach p [list nt/riscv64-unknown-elf/bin nt/bin lin/riscv64-unknown-elf/bin lin/bin] {
    foreach g [glob -nocomplain $env(XILINX_VIVADO)/gnu/riscv/$p/riscv64-unknown-elf-gcc*] { return [file join [file dirname $g] riscv64-unknown-elf-] }
  }
  error "no RISC-V compiler in $env(XILINX_VIVADO)/gnu/riscv: set the environment variable CROSS to the beginning of its name, such as riscv64-unknown-elf-"
}
proc compile {elf arch abi ld args} {
  global here
  set cc [compiler]
  run ${cc}gcc -march=$arch -mabi=$abi -mcmodel=medany -O2 -ffreestanding -nostdlib -fno-common -Wall -Wextra -Wl,--no-warn-rwx-segments,--build-id=none \
    -T $here/boot/$ld -o $elf {*}$args
  run ${cc}objcopy -O binary $elf [file rootname $elf].bin
}
# a binary as numbers of n bytes each for $readmemh, lowest byte first; returns the number of bytes
proc mem_file {bin mem n} {
  set f [open $bin rb]; set d [read $f]; close $f
  set size [string length $d]
  append d [string repeat \0 [expr {(-$size) % $n}]]
  set f [open $mem w]
  for {set i 0} {$i < [string length $d]} {incr i $n} {
    binary scan [string reverse [string range $d $i [expr {$i + $n - 1}]]] H* h
    puts $f $h
  }
  close $f
  return $size
}
# For the simulator, see below: a check with WIDTH'(x) or with "and" as ordinary code at the clock edge instead of a concurrent assertion
proc plain_checks {l} {
  set at [regexp -all -inline -indices {\m\w+\s*:\s*(?://[^\n]*\n\s*)?assert property\s*\(@\(posedge clk\) disable iff \(!rst_n\)([^;]*);} $l]
  foreach {body all} [lreverse $at] {
    set t [string range $l {*}$body]
    if {![regexp {(\m[A-Za-z_]\w*|\))'\(|\)\s*and\s*\(} $t] || [regexp {\|=>|##} $t]} continue
    if {![regexp {^(.*)\)\s*(else\M.*)$} $t - cond msg]} { set msg ""; regexp {^(.*)\)\s*$} $t - cond }
    if {![regsub {^\s*\((.*?)\|->(.*?)\)\s*and\s*\((.*?)\|->(.*)\)\s*$} $cond {(!(\1) || (\2)) \&\& (!(\3) || (\4))} cond]} {
      regsub {^(.*?)\|->(.*)$} $cond {!(\1) || (\2)} cond
    }
    set l [string replace $l {*}$all "always @(posedge clk) if (rst_n) assert ($cond) $msg;"]
  }
  return $l
}
proc boot {{kb 1024}} {
  global here out
  file mkdir $out
  compile $out/boot.elf rv64imac_zicsr_zifencei lp64 boot.ld $here/boot/crt.S $here/boot/boot.c
  mem_file $out/boot.bin $out/boot.mem 16
  compile $out/selftest.elf rv64gc lp64d ddr.ld -DKB=$kb $here/boot/crt.S $here/boot/selftest.c
  say "boot program: [file size $out/boot.bin] bytes; self test: $out/selftest.elf"
}

# the FPGA on the JTAG cable
proc cable {board} {
  open_hw_manager -quiet
  connect_hw_server -quiet
  if {[llength [get_hw_targets -quiet]] == 0} { error "no JTAG cable found" }
  open_hw_target -quiet
  set dev [lindex [get_hw_devices -quiet ${board}*] 0]
  if {$dev eq ""} { error "no $board on the JTAG cable, only: [get_hw_devices]" }
  current_hw_device $dev
  return $dev
}

switch $step {
  boot { boot }

  sim {
    set work $out/sim
    file mkdir $work
    boot 64                                           ;# less memory to test than on the board
    file copy -force $out/boot.mem $work/boot.mem
    set n [mem_file $out/selftest.bin $work/selftest.mem 1]
    compile $out/debug.elf rv64gc lp64d ddr.ld $here/sim/debug.S
    set n6 [mem_file $out/debug.bin $work/debug.mem 1]
    boot                                              ;# and leave the normal one behind
    cd $work
    # options in files: the batch files of Vivado on Windows would break them at the equals signs
    set f [open compile.f w]
    foreach x [concat $defs TB_MHZ=$mhz] { puts $f "-d $x" }
    # The registers without a reset start with 0 in an FPGA, but with X in the simulator.  So it gets copies of the sources with
    # the type bit, which has no X, in place of logic.
    # And xsim 2024.1 does not cut off the upper bits of WIDTH'(x) in an assign statement if WIDTH is a name; it does in
    # always_comb.  In a concurrent assertion it does not either, so such checks become ordinary code.  Synthesis is right.
    # Concurrent assertions with "and" make it slower and slower: they become ordinary code, too.
    file mkdir rtl
    foreach x [concat [files $root/rtl] $root/rtl/lv_top.sv [files $here/rtl]] {
      set i [open $x]; set l [read $i]; close $i
      regsub -all {\mlogic\M} $l bit l
      regsub -all {\massign(\M[^;]*[\w)]'\([^;]*;)} $l {always_comb\1} l
      set i [open rtl/[file tail $x] w]; puts -nonewline $i [plain_checks $l]; close $i
      puts $f rtl/[file tail $x]
    }
    puts $f $here/sim/tb_soc.sv
    close $f
    say "compile: $defs, $mhz MHz"
    run xvlog -nolog -sv --relax -f compile.f              ;# the core uses some signals before their declaration
    # Vivado 2024.1 on Windows can fail compiling generated C with parallel elaboration.
    set elab_threads [expr {$::tcl_platform(platform) eq "windows" ? "off" : "auto"}]
    run xelab -nolog -timescale 1ns/1ps -O3 --mt $elab_threads -debug off tb_soc -s tb_soc
    say "simulate, the parts of the test at the same time"
    set parts {1 2 3 4 5 6}
    foreach p $parts {                                ;# each in a folder of its own, with a copy of the program xelab has made
      file delete -force part$p
      file mkdir part$p
      lassign [expr {$p == 6 ? "debug.mem $n6" : "selftest.mem $n"}] mem bytes
      file copy xsim.dir boot.mem $mem part$p
      set f [open part$p/run.f w]; puts $f "-testplusarg prog=$mem\n-testplusarg bytes=$bytes\n-testplusarg part=$p"; close $f
      cd part$p
      set ch($p) [open "|[auto_execok xsim] tb_soc -nolog -R -f run.f > sim.log 2>@1" w]
      cd ..
    }
    set bad {}
    foreach p $parts {
      catch {close $ch($p)}
      set f [open part$p/sim.log]; set l [read $f]; close $f
      foreach x [split $l "\n"] { if {[regexp {^(\[\d+\] .|PASS|Fatal|Error|ERROR|Time: )} $x]} { puts $x } }
      if {![regexp -line {^PASS:} $l]} { lappend bad $work/part$p/sim.log }     ;# $fatal does not change the exit code
    }
    if {[llength $bad]} { error "the simulation has failed, see [join $bad {, }]" }
    say "all parts have passed"
  }

  bit { source $here/$board/bit.tcl }

  prog {
    set bit $out/$name.bit
    if {![file exists $bit]} { error "$bit does not exist: make bit first" }
    set dev [cable $board]
    set_property PROGRAM.FILE $bit $dev
    program_hw_devices $dev
    say "[file tail $bit] is in the FPGA"
  }

  run {                                               ;# the program, its address and a1 come in the environment
    source $here/run.tcl
    if {![file exists $env(PROG)]} { boot }
    set dev [cable $board]
    refresh_hw_device -quiet $dev
    if {[run_program $env(PROG) [expr {$env(ADDR)}] [expr {$env(A1)}]]} { exit 1 }
  }

  clean { file delete -force $out }
  default { error "unknown step $step" }
}
