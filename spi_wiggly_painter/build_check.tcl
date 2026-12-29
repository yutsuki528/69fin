# Vivado 2022.2 non-project synthesis check for SPI Touchscreen Retro Wiggly Painter
set part "xc7a35tcpg236-1"
set src_dir [file dirname [file normalize [info script]]]

read_verilog [list \
    "$src_dir/top.v" \
    "$src_dir/debounce.v" \
    "$src_dir/canvas_bram.v" \
    "$src_dir/picture_rom.v" \
    "$src_dir/picture_loader.v" \
    "$src_dir/color_filter.v" \
    "$src_dir/touch_hr2046.v" \
    "$src_dir/ili9341_driver.v" \
    "$src_dir/canvas_writer.v" \
    "$src_dir/wiggle_engine.v" \
    "$src_dir/bomb_controller.v" \
    "$src_dir/kiru_mipmap_bram.v" \
    "$src_dir/kiru_mosaic.v" \
    "$src_dir/SegmentDisplay.v" \
]

read_vhdl [list \
    "$src_dir/Ps2Interface.vhd" \
    "$src_dir/MouseCtl.vhd" \
]

read_mem [list "$src_dir/picture_0.mem" "$src_dir/picture_1.mem"]
read_xdc "$src_dir/Basys3_Master.xdc"

synth_design -top top -part $part

file mkdir "$src_dir/reports"
report_utilization -file "$src_dir/reports/utilization_synth.rpt"
report_timing_summary -max_paths 5 -file "$src_dir/reports/timing_synth.rpt"

puts "=== SYNTHESIS COMPLETE ==="
