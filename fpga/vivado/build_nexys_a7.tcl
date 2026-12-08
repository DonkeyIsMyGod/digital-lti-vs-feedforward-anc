# =============================================================================
# build_nexys_a7.tcl
# Non-project batch Vivado synthesis, implementation, and bitstream build script
# for Digilent Nexys A7-100T (default) or Nexys A7-50T.
#
# Usage (from repository fpga/ directory):
#   vivado -mode batch -source vivado/build_nexys_a7.tcl
#   vivado -mode batch -source vivado/build_nexys_a7.tcl -tclargs xc7a50tcsg324-1
# =============================================================================

set script_dir [file dirname [file normalize [info script]]]
set fpga_dir   [file normalize [file join $script_dir ".."]]
set out_dir    [file join $script_dir "out"]
file mkdir $out_dir

# Target FPGA part (default: Nexys A7-100T; pass xc7a50tcsg324-1 for 50T)
set part "xc7a100tcsg324-1"
if { $argc >= 1 && [lindex $argv 0] ne "" } {
    set part [lindex $argv 0]
}
puts "INFO: Building nexys_a7_dsp_top for part $part"

# Read all synthesizable Verilog-2001 RTL sources
set rtl_files [list \
    [file join $fpga_dir rtl biquad_sos_df1.v] \
    [file join $fpga_dir rtl lti_filter_bank.v] \
    [file join $fpga_dir rtl anc_comb_fir.v] \
    [file join $fpga_dir rtl tone_nco.v] \
    [file join $fpga_dir rtl pdm_mic_rx.v] \
    [file join $fpga_dir rtl pwm_audio_dac.v] \
    [file join $fpga_dir rtl seven_seg_driver.v] \
    [file join $fpga_dir rtl nexys_a7_dsp_top.v] \
]

foreach f $rtl_files {
    read_verilog $f
}

# Read Nexys A7 constraints
read_xdc [file join $fpga_dir constraints nexys_a7_100t.xdc]

# Synthesize
synth_design -top nexys_a7_dsp_top -part $part
write_checkpoint -force [file join $out_dir post_synth.dcp]
report_utilization -file [file join $out_dir post_synth_util.rpt]
report_timing_summary -file [file join $out_dir post_synth_timing.rpt]

# Optimize, place, and route
opt_design
place_design
phys_opt_design
write_checkpoint -force [file join $out_dir post_place.dcp]

route_design
write_checkpoint -force [file join $out_dir post_route.dcp]

# Generate post-route reports
report_utilization    -file [file join $out_dir post_route_util.rpt]
report_timing_summary -file [file join $out_dir post_route_timing.rpt]
report_drc            -file [file join $out_dir post_route_drc.rpt]
report_power          -file [file join $out_dir post_route_power.rpt]

# Check timing closure
set wns [get_property SLACK [get_timing_paths -max_paths 1 -nworst 1 -setup]]
puts "INFO: Post-route Worst Negative Slack (WNS) = $wns ns"
if { $wns < 0.0 } {
    puts "WARNING: Setup timing violation detected (WNS = $wns ns)"
}

# Generate bitstream
set bit_file [file join $out_dir nexys_a7_dsp_top.bit]
write_bitstream -force $bit_file
puts "INFO: Bitstream generated at $bit_file"
