# Retro Wiggly Painter — SPI Touchscreen Edition (`spi_wiggly_painter/`)

This guide explains the **current active design** in `spi_wiggly_painter/` (Basys 3 + **ILI9341 320×240 Landscape SPI LCD** + **PS/2 USB-HID mouse for drawing** + **HR2046 resistive touch for Kiru Mosaic tapping** + **9-bit RGB333** full-canvas). It replaces the older VGA + PS/2 mouse prototype that previously lived in `wiggly_painter/`.

## 1. The Big Picture

Everything centres on one memory: **`canvas_bram`**, a **320×240** grid where every pixel stores a **9-bit RGB333 color** (`{R[2:0], G[2:0], B[2:0]}` — 512 colors; paper white is `9'h1FF`). The entire 320×240 screen is drawable canvas with no on-screen toolbar.

```mermaid
flowchart LR
    Mouse["PS/2 Mouse<br/>(USB-HID, C17/B17)"] --> Writer["canvas_writer<br/>(Bresenham / erase)"]
    Mouse --> Cursor["Crosshair Cursor<br/>(1-cycle overlay)"]
    Touch["HR2046 Touch<br/>(Pmod JB, tap-to-slice)"] --> Kiru
    SW["RGB333 Switches<br/>+ Eraser sw[15]"] --> Writer
    PicROM["picture_loader<br/>(320x240 ROM)"] --> WMux{"Write mux"}
    Bomb["bomb_controller<br/>(white clear)"] --> Writer
    Writer --> WMux
    WMux --> BRAM[("canvas_bram<br/>19 x 4K x 9-bit")]
    Wiggle["wiggle_engine<br/>(btnL toggle)"] --> RMux{"Read mux"}
    Kiru["kiru_mosaic<br/>(15-cut mipmap)"] --> RMux
    RMux --> BRAM
    BRAM --> Filter["color_filter<br/>(RGB333->RGB565)"]
    Filter --> Out{"Final LCD mux"}
    Cursor --> Out
    Kiru --> Out
    Bomb --> Out
    Out --> LCD["ILI9341 Driver<br/>320x240 SPI (Pmod JA)"]
```

## 2. Clocking, SPI Refresh & the 6-Cycle Pixel Settle Window

There is only **one clock: 100 MHz** (`clk` on pin `W5`).
- The **ILI9341 LCD** runs over SPI Mode 0 at **12.5 MHz** (`SPI_HALF_DIV = 4`, ~9.7 FPS full-screen refresh — reliable over Dupont jumper wires).
- The **HR2046 touch controller** runs over SPI Mode 0 at **1 MHz** (`CLK_HALF_DIV = 50`).
- For every pixel `(pix_x, pix_y)` sent to the LCD, [ili9341_driver.v](file:///c:/Users/panmu/Desktop/hw/hardware/final/spi_wiggly_painter/ili9341_driver.v) pauses in `S_PIX_SETTLE` for **6 cycles** (`settle_cnt = 0..5`) before latching `pixel_rgb565` and shifting it out over SPI.

| Cycle | Normal / Wiggle path | Kiru Mosaic path | Bomb path |
|---|---|---|---|
| C1 | `wiggle_engine` Stage 1 (`cx/cy/dx/dy`) | `kiru_mosaic` Stage 1 (cell math & addr) | `bomb_controller` Stage 1 (deltas/radii) |
| C2 | `wiggle_engine` Stage 2 (`rd_addr`) | `u_mip` / `canvas_bram` sync read | `bomb_controller` Stage 2 (squares) |
| C3 | `canvas_bram` sync read (`rd_data`) | `kiru_mosaic` Stage 3 (bevel/flash shade) | `bomb_controller` Stage 3 (`bomb_overlay_rgb`) |
| C4 | `color_filter` + `canvas_rgb565_r` | `color_filter` + `kiru_overlay_rgb` | steady |
| C5–C6 | steady → latched by `ili9341_driver` | steady → latched by `ili9341_driver` | steady → latched by `ili9341_driver` |

Splitting work into small registered stages keeps every path well inside the 10 ns period (**WNS = +0.260 ns** at 100 MHz, 0 failing setup endpoints). At the end of every full 320×240 frame, `ili9341_driver` emits a 1-cycle `frame_tick` pulse (~10 Hz) used by Wiggle, Bomb, and Kiru animations.

## 3. Module-by-Module Logic

### Input Side
- **[MouseCtl.vhd](file:///c:/Users/panmu/Desktop/hw/hardware/final/spi_wiggly_painter/MouseCtl.vhd) + [Ps2Interface.vhd](file:///c:/Users/panmu/Desktop/hw/hardware/final/spi_wiggly_painter/Ps2Interface.vhd):** Digilent PS/2 mouse controller running directly on the 100 MHz clock (`ps2_clk = C17`, `ps2_data = B17` with internal pullups). On power-up (and `btnD`), a 4-step config FSM in `top.v` sets the mouse range to `640×480` and centers it at `(320, 240)`. `top.v` divides coordinates by 2 (`>> 1`, clamped to `[0..319] × [0..239]`) for smooth, precise drawing with **Left-Click & drag**.
- **[touch_hr2046.v](file:///c:/Users/panmu/Desktop/hw/hardware/final/spi_wiggly_painter/touch_hr2046.v):** Kept for **tap-to-slice Kiru Mosaic** (`kiru_step_trig = btnU_rise || touch_tap_rise`). Uses 2-FF synchronizers on `t_irq` and `t_do`, debounces 1 ms, runs 4 alternating X (`8'hD0`) / Y (`8'h90`) 24-bit SPI reads at 1 MHz, and rejects lift-off spikes. `sw[9]` flips coordinates 180°.
- **[debounce.v](file:///c:/Users/panmu/Desktop/hw/hardware/final/spi_wiggly_painter/debounce.v):** 2-FF synchronizer + 10 ms stability counter for each of the 5 Basys 3 push buttons, outputting `btn_level` and a 1-cycle `btn_rise` pulse.

### Color Mixing & 7-Segment Readout
- **Unified priority switch control in [top.v](file:///c:/Users/panmu/Desktop/hw/hardware/final/spi_wiggly_painter/top.v):** `sw[8:6]` = Red (`sw[8]` Strong > `sw[7]` Middle > `sw[6]` Weak), `sw[5:3]` = Green (`sw[5]` > `sw[4]` > `sw[3]`), `sw[2:0]` = Blue (`sw[2]` > `sw[1]` > `sw[0]`). Within each channel, a higher-index switch overrides lower switches (`prio_rgb3`):
  - **Strong** (`1xx`): RGB333 `3'd7` (`3'b111`, 100%)
  - **Middle** (`01x`): RGB333 `3'd4` (`3'b100`, ~57%)
  - **Weak** (`001`): RGB333 `3'd2` (`3'b010`, ~29%)
  - **Off** (`000`): RGB333 `3'd0` (`3'b000`, 0%; all 9 down = black `9'h000`, all 3 Strong up = white `9'h1FF`)
- **Non-overridable Eraser:** when `sw[15] == 1`, `active_rgb` is forced to paper white (`9'h1FF`) regardless of any RGB switches that are up.
- **[SegmentDisplay.v](file:///c:/Users/panmu/Desktop/hw/hardware/final/spi_wiggly_painter/SegmentDisplay.v):** active-low `{g,f,e,d,c,b,a}` mapping matching Basys 3 `SEG[6:0]`; shows `[E or blank] R G B` across the 4 digits (`E` lights up on digit 3 when Eraser `sw[15]` is ON; digits `2..0` display `0` = Off, `1` = Weak, `2` = Middle, `3` = Strong).

### Framebuffer Memory: [canvas_bram.v](file:///c:/Users/panmu/Desktop/hw/hardware/final/spi_wiggly_painter/canvas_bram.v)
- Stores `76,800 × 9-bit` RGB333 pixels (`320 × 240`).
- **Why explicitly banked?** A single `reg [8:0] mem [0:76799]` caused Vivado to cascade 27 `RAMB36E1` tiles for `canvas_bram` and 27 for `picture_rom` (`54.5 / 50`, over Basys 3's limit!). Banking `canvas_bram` via `generate` into **19 × (4,096 × 9-bit)** native `RAMB36E1` blocks eliminates cascades and drops total design BRAM to **`41 / 50` tiles (82%)** with 9 spare tiles.
- Address helper used everywhere (zero multipliers): `y * 320 + x = (y << 8) + (y << 6) + x`.

### Drawing: [canvas_writer.v](file:///c:/Users/panmu/Desktop/hw/hardware/final/spi_wiggly_painter/canvas_writer.v)
3-state FSM (`S_IDLE` → `S_STAMP` → `S_STEP`):
- On touch down, stamps a rounded brush (S = 3×3, M = 5×5, L = 9×9 via `sw[13:12]`) writing 1 pixel per clock.
- As the stylus moves, **Bresenham line interpolation** fills every intermediate pixel between the previous and new touch sample so fast strokes stay continuous.
- When `clear_active` is high (reset or bomb clear), clear always overrides drawing and writes paper white `9'h1FF`.

### Wiggle Effect: [wiggle_engine.v](file:///c:/Users/panmu/Desktop/hw/hardware/final/spi_wiggly_painter/wiggle_engine.v)
- Toggled by **`btnL`** — **defaults to OFF (`wiggle_en = 0`)**.
- Never modifies `canvas_bram`. When ON, cycles `wiggle_frame` `0 → 1 → 2` every 2 `frame_tick`s (~5 Hz) and applies a small `±2 px` spatially varying sine-like LUT (`sin16`) offset to the read address, clamped to `[0..319] × [0..239]`.
- 2-stage pipeline (`cx/cy/dx/dy` → clamped `rd_addr`).

### Display Filter: [color_filter.v](file:///c:/Users/panmu/Desktop/hw/hardware/final/spi_wiggly_painter/color_filter.v)
Pure combinational RGB333 → 16-bit RGB565 converter controlled by `sw[11:10]`:
- `00`: **Normal** full-color (`{r3, r3[2:1], g3, g3, b3, b3[2:1]}`)
- `01`: **Retro Game Boy DMG** 4-shade green ramp (from luminance `r + 2g + b`)
- `10` / `11`: **Grayscale** (luminance mapped smoothly to `0..31` on all 3 channels)

Registered in `top.v` (`canvas_rgb565_r`) before entering the final pixel mux.

### Bomb & Clear: [bomb_controller.v](file:///c:/Users/panmu/Desktop/hw/hardware/final/spi_wiggly_painter/bomb_controller.v)
4-state FSM (`S_CLEAR_INIT` → `S_IDLE` → `S_FUSE` → `S_EXPLODE`):
- **`S_CLEAR_INIT`:** sweeps all 76,800 pixels to white `9'h1FF` on power-on/reset (~0.77 ms).
- **`S_FUSE`:** WigglyPaint-style cartoon bomb centered at `(160, 124)` with hand-drawn 3-frame wobble (`wiggle_ofs` LUT), chunky comic ink outline + white sticker border, growing body right before detonation, urgent pink flash, and alternating `+`/`×` 4-point starburst spark.
- **`S_EXPLODE`:** expanding 8-point comic-book starburst (white → sunny yellow → hot coral-pink/tangerine with bold black ink outline), sweeps `canvas_bram` to white at `CLEAR_START_FRAME = 5`, then dissolves via a staggered 16×16 **Ben-Day halftone polka-dot wipe** (pink/cyan/yellow/ink dots) revealing the clean white canvas.
- 3-stage pipelined (`deltas/radii` → single-multiply squares → sum & RGB565) with zero cascaded DSPs and 0 BRAM.

### Kiru Mosaic (切るたび見えるモザイク): [kiru_mosaic.v](file:///c:/Users/panmu/Desktop/hw/hardware/final/spi_wiggly_painter/kiru_mosaic.v) + [kiru_mipmap_bram.v](file:///c:/Users/panmu/Desktop/hw/hardware/final/spi_wiggly_painter/kiru_mipmap_bram.v)
- **Build phase (~0.84 ms total):**
  1. **`S_BUILD_L10`:** partitions the 320×240 canvas into **`64×16` cells of exact `5×15` pixels** (75 px/cell, **zero padding!**). Uses ink-preserving RGB333 color reduction so thin lines don't wash out to white (empty → `9'h1FF`, ≥38 ink px → exact average via `(sum * 110) >> 13`, 1..37 ink px → 50/50 blend of average and ink color).
  2. **`S_BUILD_UP`:** averages child pairs from level 9 down to level 0 in a binary-heap BRAM (`2,048 × 9-bit` = 1 `RAMB18E1`). Levels `0..9` alternate X/Y cuts (with `b_lvl == 9` explicitly splitting X to form `64×16`).
- **Animation phase (15 progressive cuts, `L0 → L15`):**
  - `L0..L10` read `kiru_mipmap_bram` using exact integer division `col64 = (cx * 410) >> 11` and `row16 = (cy * 137) >> 11`, with 3D block bevels and dark cut seams.
  - `L11..L15` (`5×5 → 2×4 → 2×2 → 1×2 → 1×1`) read `canvas_bram` directly with quantized coordinates.
  - **`sw[14] == 0`:** auto-plays all 15 cuts; **`sw[14] == 1`:** manual step mode (one cut per `btnU` press or screen tap).
  - Runs as a **non-destructive overlay** (your drawing in `canvas_bram` is untouched).
  - **4-stage pipelined** (Stage 3 registers `shaded_rgb333_r3` before `color_filter` so 100 MHz timing closes cleanly).

### Preset Picture ROM: [picture_rom.v](file:///c:/Users/panmu/Desktop/hw/hardware/final/spi_wiggly_painter/picture_rom.v) + [picture_loader.v](file:///c:/Users/panmu/Desktop/hw/hardware/final/spi_wiggly_painter/picture_loader.v)
- Converted via [img_to_rgb333_mem.py](file:///c:/Users/panmu/Desktop/hw/hardware/final/spi_wiggly_painter/img_to_rgb333_mem.py) (center-crop to `4:3`, resize to `320×240`, Floyd–Steinberg RGB333 dithering).
- Currently loaded with the SpongeBob image ([a3ba67bd786497467b2a8e4db2b3c868.png](file:///c:/Users/panmu/Desktop/hw/hardware/final/spi_wiggly_painter/a3ba67bd786497467b2a8e4db2b3c868.png) → [picture_preview.png](file:///c:/Users/panmu/Desktop/hw/hardware/final/spi_wiggly_painter/picture_preview.png)).
- Stored in two banks matching `picture_rom.v`: `picture_0.mem` (`65,536` lines) and `picture_1.mem` (`11,264` lines).
- Pressing **`btnR`** copies all `76,800` pixels **1:1 (no scaling)** into `canvas_bram` in ~0.77 ms (`S_IDLE` → `S_LOAD` → `S_DRAIN`).

### LCD Driver: [ili9341_driver.v](file:///c:/Users/panmu/Desktop/hw/hardware/final/spi_wiggly_painter/ili9341_driver.v)
- Hardware reset (`20 ms` low, `120 ms` high) → 49-entry init ROM (`MADCTL = 8'h28` landscape BGR, `COLMOD = 8'h55` RGB565, `SLPOUT`, `DISPON`) → continuous frame loop sending `CASET` (`0..319`), `PASET` (`0..239`), `RAMWR`, then streaming 16-bit pixels MSB-first.
- `lcd_led` is driven high (`1'b1`) to keep the backlight on.

## 4. Coordination, Controls & Wiring ([top.v](file:///c:/Users/panmu/Desktop/hw/hardware/final/spi_wiggly_painter/top.v) + [Basys3_Master.xdc](file:///c:/Users/panmu/Desktop/hw/hardware/final/spi_wiggly_painter/Basys3_Master.xdc))

- **Mutual exclusion:** `kiru_trig` and `load_trig` only fire when `bomb_busy`, `kiru_busy`, and `load_busy` are all low. Drawing is disabled while any busy flag is high. `btnC` (Bomb) immediately cancels Kiru or picture loading.
- **BRAM port priority:** Write = `picture_loader` → clear sweep → `canvas_writer`. Read = `kiru_mosaic` → `wiggle_engine`.
- **Pixel mux priority:** `bomb_overlay_rgb` → `kiru_overlay_rgb` → `cursor_overlay_rgb` (1-cycle black-core + white-halo crosshair showing active brush color) → `canvas_rgb565_r`.
- **LEDs:** `{eraser_on, bomb_busy, kiru_busy, load_busy, wiggle_en, (mouse_left || touch_down), lcd_ready, active_rgb[8:0]}`.

| Button / Switch | Function |
|---|---|
| `btnD` (`U17`) | Reset, clear canvas to white, & re-center mouse cursor |
| `btnC` (`U18`) | Bomb animation & clear canvas to white |
| `btnU` (`T18`) | Kiru Mosaic trigger / step cut (manual mode) |
| `btnL` (`W19`) | Toggle Wiggle ON/OFF (default **OFF**) |
| `btnR` (`T17`) | Load 320×240 preset picture (1:1) |
| `sw[8:6]` / `sw[5:3]` / `sw[2:0]` | Red / Green / Blue priority (`Strong > Middle > Weak` → RGB333 `7 / 4 / 2 / 0`; bigger switch overrides lower) |
| `sw[15]` | **Eraser** (non-overridable, forces white `9'h1FF`) |
| `sw[13:12]` | Brush size (`sw[13] > sw[12]`: `00` S, `01` M, `10/11` L) |
| `sw[11:10]` | Display filter (`sw[11] > sw[10]`: `00` Normal, `01` Retro DMG, `10/11` Grayscale) |
| `sw[14]` | Kiru manual-step mode |
| `sw[9]` | Touch 180° flip |

| LCD Pin (Pmod JA) | FPGA Pin | Touch Pin (Pmod JB) | FPGA Pin |
|---|---|---|---|
| `PS2_CLK` (USB-HID) | `C17` (pullup) | `PS2_DATA` (USB-HID) | `B17` (pullup) |
| `CS` (`JA1`) | `J1` | `T_CLK` (`JB1`) | `A14` |
| `RESET` (`JA2`) | `L2` | `T_CS` (`JB2`) | `A16` |
| `DC` (`JA3`) | `J2` | `T_DIN` (`JB3`) | `B15` |
| `SDI / MOSI` (`JA4`) | `G2` | `T_DO` (`JB4`) | `B16` |
| `SCK` (`JA7`) | `H1` | `T_IRQ` (`JB7`, pullup) | `A15` |
| `LED` (`JA8`) | `K2` | `SDO / MISO` | *unconnected* |

## 5. Verification & Testbench ([tb_spi_wiggly.v](file:///c:/Users/panmu/Desktop/hw/hardware/final/spi_wiggly_painter/tb_spi_wiggly.v))

All **9/9 behavioral tests pass** (`=== ALL TESTS PASSED ===`, 0 errors, 0 warnings):

| # | Test | What it verifies |
|---|---|---|
| 1 | Reset clear | All 76,800 pixels cleared to white (`9'h1FF`) |
| 2 | Mouse draw + priority RGB | Left-click drag draws priority RGB333 `9'h13A` (`R:011→4`, `G:111→7`, `B:001→2`) at `(90, 70)`; verifies lower switches cannot override higher switches and all-off = `9'h000` |
| 3 | Eraser override | `sw[15]=1` overrides RGB switches and erases `(90, 70)` back to `9'h1FF` |
| 4 | Wiggle toggle | Defaults OFF, shifts 3 frames when ON, restores exact addr when OFF |
| 5 | Color filters | Normal (`fa40`), Retro DMG (`336a`), Grayscale (`6b4d`) all distinct |
| 6 | Bomb | Overlay asserts and clears canvas back to `9'h1FF` |
| 7 | Picture ROM loader | Loads SpongeBob 1:1 from `picture_0.mem`/`picture_1.mem` (`cat=048 sky=04a hill=1be`) |
| 8 | Touch tap + Kiru Mosaic | Verifies HR2046 `t_irq` tap asserts `touch_down`; builds pyramid, cuts `0→15`, preserves picture |
| 9 | ILI9341 driver | Completes init ROM (`lcd_ready=1`) and streams RGB565 SPI clocks |

**Previous Synthesis (Vivado 2022.2, `xc7a35tcpg236-1`, before the priority-RGB & PS/2 mouse updates):** `0 errors`, `0 critical warnings`, **`41 / 50` BRAM tiles (82%)**, `2,139` LUTs (10.3%), `1,099` FFs (2.6%), `11` DSP48E1 (12.2%), **`WNS = +0.260 ns`** at 100 MHz (`0 / 3,854` failing setup endpoints). *(Re-run Synthesis in Vivado after adding `Ps2Interface.vhd` and `MouseCtl.vhd` to `project_1.xpr` before bitstream generation.)*

## 6. Redundant Files Audit

### Cleaned up automatically
- `__MACOSX/` — leftover macOS zip metadata from `mouse_demo`.
- `spi_wiggly_painter/picture.mem` — unused duplicate; `picture_rom.v` only reads `picture_0.mem` + `picture_1.mem`. Updated [img_to_rgb333_mem.py](file:///c:/Users/panmu/Desktop/hw/hardware/final/spi_wiggly_painter/img_to_rgb333_mem.py) to stop emitting it.

### Required files for Vivado (`spi_wiggly_painter/`)
- **Verilog (14):** `top.v`, `debounce.v`, `canvas_bram.v`, `picture_rom.v`, `picture_loader.v`, `color_filter.v`, `touch_hr2046.v`, `ili9341_driver.v`, `canvas_writer.v`, `wiggle_engine.v`, `bomb_controller.v`, `kiru_mipmap_bram.v`, `kiru_mosaic.v`, `SegmentDisplay.v`
- **VHDL (2):** `Ps2Interface.vhd`, `MouseCtl.vhd` *(add these two files to `project_1.xpr` in Vivado GUI)*
- **Constraints (1):** `Basys3_Master.xdc`
- **Memory Init Files (2):** `picture_0.mem` (`65,536` lines), `picture_1.mem` (`11,264` lines)
- **Helpful non-synthesis files:** `img_to_rgb333_mem.py`, `picture_preview.png`, `a3ba67bd786497467b2a8e4db2b3c868.png`, `tb_spi_wiggly.v`, `build_check.tcl`, `logic_explain.md`

### Obsolete / safe-to-delete files (kept pending your confirmation)
- **`wiggly_painter/`** — leftover **VGA + PS/2 mouse** prototype (no longer builds because `Mouse.v`, `MouseCtl.vhd`, and `MouseDisplay.vhd` were already deleted):
  - `Ps2Interface.vhd`, `vga_controller.v`, `sidebar_ui.v`, `palette_clut.v`, `tb_wiggly_painter.v`, `img_to_mem.py`, `picture.mem`, `picture_preview.png`, `Basys3_Master.xdc`, `build_check.tcl`, plus the old 4-bit `512×448` copies of `top.v`, `canvas_bram.v`, `canvas_writer.v`, `bomb_controller.v`, `kiru_mipmap_bram.v`, `kiru_mosaic.v`, `wiggle_engine.v`, `picture_rom.v`, `picture_loader.v`, `debounce.v`, `SegmentDisplay.v`.
  - Safe to delete once you confirm you no longer need the VGA version (`a3ba67bd786497467b2a8e4db2b3c868.png` is already copied into `spi_wiggly_painter/`).
- **Generated Vivado caches (regenerate automatically):** `.Xil/` and `sim_work/` inside both folders.
