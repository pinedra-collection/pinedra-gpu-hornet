# The host port

The PPC403 side of the board runs on the ARM. `rtl/board/hornet_board.sv` takes what the PPC writes
to the CG board on a stream of writes, answers its reads of the shared RAM, and gives the rest as
status. All signals are on `clk` (clk_sys, 64 MHz).

## Writes

Taken in order, one a clock at most, on a clock with `hw_valid && hw_ready`.

| Signal | Bits | Meaning |
|---|---|---|
| `hw_valid`, `hw_ready` | 1, 1 | low `hw_ready`: `run` is low, or a character RAM write is waiting for port A |
| `hw_sel` | 3 | target, below |
| `hw_addr` | 16 | word address in the target's window |
| `hw_be` | 4 | byte enables, `hw_be[3]` = bits 31:24 (the PPC's byte 0) |
| `hw_wdata` | 32 | data |

| `hw_sel` | Target | PPC address | `hw_addr` |
|---|---|---|---|
| 0 | shared RAM, the host's bank | 0x78000000 | 13:0 |
| 1 | konppc comm register | 0x780C0000 | 0 (others are ignored) |
| 2 | K037122 register | 0x74000000 | 5:0 |
| 3 | K037122 SRAM (tilemap, palette) | 0x74020000 | 14:0 |
| 4 | character RAM | 0x74040000 | 15:0, under the bank in register 0x30 |

The character RAM's bank is `k037122_reg[12][2:0]` when the write is taken, so a sender must keep
register writes and character RAM writes in the order the PPC made them.

A comm write (`cgboard_dsp_comm_w_ppc`), by byte enable:

| Bits | Effect |
|---|---|
| 31 | `dsp_state` bit 4 set |
| 29 | the K033906 window shows its registers |
| 28 | the SHARC runs; 0 to 1 resets it and starts its boot from shared RAM |
| 26, 25 | SHARC IRQ requests |
| 24 | the shared RAM bank flip |
| 22 | latched as `enable_3d`, which nothing uses (as with the PPC) |
| 7:0 | `comm_ppc[0]`, which the SHARC reads |

## Reads

`hr_valid`, `hr_ready`, `hr_addr[13:0]`: a word of the host's shared RAM bank. `hr_rdata` with
`hr_rvalid` the clock after the read is taken. It sees every write taken before it, and waits while a
shared RAM write is offered.

## Status

| Signal | Bits | Meaning |
|---|---|---|
| `st_comm` | 32 | 0x780C0000 as the PPC reads it: `comm_sharc[0]`, `dsp_state` in 23:16 |
| `st_vblanks` | 16 | vblanks started since reset (the PPC's IRQ0) |
| `st_swaps` | 16 | swapbufferCMDs written to the Voodoo since reset, not buffers shown |

| `st_dsp_wr` | 16 | the SHARC's writes of `comm_sharc[0]` since reset |

The game's input bytes and DIP switches are the ARM's (below).

## What the sender must do

- Send no konppc access (shared RAM or comm) while sysreg 7 selects a board other than 0. The game
  selects id 2 at boot (frames 136-150 in MAME) and makes eight comm writes then, which MAME does not
  give to board 0. K037122 writes go through whatever the id.
- Wait on `st_comm` where the PPC polled it: the SHARC's progress is the only flow control between
  the shared RAM banks.

## The ring: `rtl/mister/arm_host.sv`

The ARM reaches the port through DDR3: Pinedra's control block (0x31000000), command ring and input
ring. The words and commands are specified in `INTERFACE.md`. The module knows
nothing of the board, so a test core can use it: it has one wide master of `hornet_ddr3`, the `hw_*` and
`hr_*` ports above with a 22-bit `hw_addr` and target 5 (the CG ROM), the status inputs, and `hps_io`'s
inputs. What the specification leaves open:

| | |
|---|---|
| Poll | `POLL` clocks (1,024: 16 us), first on its own port, so neither a COPY nor status writes hold it up |
| READ | the ARM's wait is a whole poll interval, as its tail store follows the last fence: 1,023 clocks at `POLL` 1,024 and 128 at 128 in `board_tb`. Make one READ of consecutive words. The game needs it at boot only (MAME, 9,000 frames with play): 5,376 reads at frame 152 of what the PPC itself wrote, and 6,156 in frames 153-196 of word 1, which the SHARC writes in answer to each command |
| Session | begins with an epoch other than the one in memory when the core came up; the board is reset; the ring's address and size are read after that |
| No session | 0x38 has epoch 0xFFFFFFFF, after a load and after the OSD's or the HPS's reset, which ends the session. The ARM sees it there and starts another |
| Unknown command, or a target the command cannot have | bit 33 of 0x18, and nothing more is executed until the next epoch (its length is not known) |
| A command across the ring's end | read like any other, though the ARM never sends one: it fills to the end with `NOP`s |
| 0x18, 0x38 | written when the reader has caught up with the tail and after each `FENCE` |
| 0x8000 | the SHARC's write count is `st_dsp_wr`: `comm_sharc[0]` only, not the bank word; both counts are 0 at a session's start. Written before the epoch is acknowledged |
| 0x60, 0x68 | cleared when the core is loaded, not by a reset: the daemon writes them once a load. While 0x68 holds bit 7 (Pinedra Collection's Aspect ratio) that bit is the aspect ratio, 0 original, 1 full screen, and status bits 122:121 do nothing |
| 0x2008 | written just after each vblank starts, count and buffer, and again with the same count when a line of the frame first comes from another buffer. The game swaps after the vblank, so the word of the vblank itself names the buffer of the frame that ended, and the second one the buffer of the frame to come. After a reset the picture is black behind the tilemap until the first swap, whatever buffer the word names |
| 0x2018 | the OSD's "Reset and close OSD" flips bit 0, "Service Mode" bit 62 |
| 0x8010 | the panel, written by the ARM: bit 0 on, bits 27:3 the address (8-aligned) in 0x30000000 to 0x3FFFFFFF. 132 x 70 pixels, RGB565, 264 bytes a row, the top row first, shown at left 372, top 8 of the 512-wide picture in place of both layers, through the Voodoo's CLUT like the 3D picture. Read once a frame, a line before line 0. Cleared after a load and after the OSD's or the HPS's reset; the ARM writes the low word alone |
| 0x8014 | what the core has, written with 0x8010's clearing: bit 0 the panel, bit 1 the OSD's Monitor Type with 15 kHz as 0, bit 2 it takes a program's OSD lines (below). Now 7 |
| 0x8018 | written by the ARM: bit 1, how HDMI shows an interlaced picture, 0 a field at a time (bob), 1 both fields in one (weave). Bit 0 is not used: a program may leave it at 1. Read after each poll, but not during a copy of a program's OSD lines (1 ms). 0 is written after a load and after the OSD's or the HPS's reset, not at a new session. It may change at any time: bob is right from the next picture, weave from the third (until then one field may be an older one) |
| 0x2020-0x2037 | 0 (Pinedra's debug words) |
| Addresses | 0x30000000 plus the low 28 bits, whatever the command says |

The keyboard comes as key events only (`J` in CONF_STR, not `J1`); player 2's pad as type 5, its left stick as type 6
([7:0] x, [15:8] y, [16] 0), one entry in the ring before the next is made, buttons first, so the last value of each arrives.

### A program's own OSD lines

As Pinedra GPU's cores take them from interface level 22 (its `doc/CORE.md`, section 6). MiSTer's main program reads
the menu text again each time it draws the core's menu; `rtl/mister/osd_conf.sv` holds it, and characters 96 to 1,023 can be
written. The first 96 are the core's: its name and "Quit to Pinedra Collection".

The program writes its text from 0x3000 on, a character a 64-bit word ([7:0]), at most 927 and a 0 after the last, and then a
number into 0x60 [23:16] that is neither 0 nor the one before, with the tag at 0x64 and the mask in [15:0] kept. The core copies
all 928 words in groups of 16, one after each poll: about 1 ms. A new number starts the copy again; 0 changes nothing.

- The text replaces everything `CONF_TAIL` in `KonamiHornet.sv` has: a program that wants Aspect ratio, Orientation or
  Reset and close OSD in the menu puts them into its text.
- Items Main does not draw (`J`, `jn`, `V`) are the text's last, and no item is empty: Main counts items to find the chosen line.
- The lines stay through a reset and a new session, until the core is loaded again; 0x60 is cleared at a load only. After a
  load the menu is the compiled one until the program writes.
- The core itself uses status bits 0 (reset), 25 (Monitor Type), 67:66 (Orientation) and 122:121 (Aspect ratio, unless 0x68 holds bit 7), whatever the
  text calls them.
- 0xC0 says interface level 22, so Pinedra Collection's `pinedra_osd.py` puts a title's `osd.txt` here. It gives the lines the bits
  from 25 up in the file's order, so the file's first line is `monitor = Monitor Type: 15KHz, 24KHz`; the other
  lines come to other bits than the compiled ones, and the program takes them from `PND_OSD_MAP`. A program that writes its own text
  chooses its bits, and may ask bit 2 of 0x8014 in place of the level.
- Of the levels up to 22 the core with `sys/` does not have the pads 3 to 6 (level 20) and does not read or clear 0x48, 0x50, 0x70
  and 0x78. The one on Pinedra's framework has them all (below).

### On Pinedra's framework (revision `HornetPF`)

Bit 3 of 0x8014 is set, and bit 4 with the counts at 0x8020 (15 in beta 20261230-2), and bit 5 with the white border (the word is 63). Everything above holds, and these words are added, as Pinedra GPU's `doc/CORE.md` has them:

| | |
|---|---|
| 0x40 | [31:0] clocks the DDR3 port made a request wait, [47:32] the scanout's underruns |
| 0x48 | the analog picture's position and flicker filter, with "APOS" at 0x4C; without it the option word's |
| 0x50 | the longest time HDMI waits for a frame, in 10 ns, with "WAIT" at 0x54. A frame here is a stored picture: a frame at 24 kHz, a field at 15 kHz with bob, two with weave |
| 0x70, 0x78 | a program's refresh, with "SCAN" at 0x7C. For Pinedra's five modes only: with Analog video at Auto it brings them in at 15 kHz, unless Monitor Type is 24 kHz |
| 0x8018 | [15] with [12:8]: the visible area, 100 % less so many hundredths (20 at most), in place of option bits 24:20 |
| 0x2008 | [17] is 1, HDMI can wait; [18] it is asked to. [16] stays 0, the count is the game's vblank whatever "VSync follows" says |
| 0x2010 | bits 24:1 are Pinedra's Video page. Bit 25, Monitor Type, is 1 as well when the analog output is at 31 kHz: chosen, or held by 0x68, or at Auto with `forced_scandoubler`. That output is made from the stored picture, so the game draws the whole frame at 24 kHz, for HDMI too. Bit 25 stands from a session's start to its end, and the raster goes by the same value; before a session it follows the settings. What 0x68 holds counts if it was written before the session's epoch |
| option bit 77 | "Sinden border", with bit 5 of 0x8014: a white border for a Sinden light gun's camera, 16 pixels of the game's at the sides and at the bottom, 8 lines at the top, 4 black ones inside it. It covers the picture's outermost pixels, on HDMI and on the analog output. The core reads the bit itself; no control word has it. Its menu has no line for it: a light gun game's text puts `O[77],Sinden border,Off,On;`. The bit is HNG64's too |
| 0x2800 | pads 1 to 6 with both sticks, types 3 to 14 |

#### Lines that were late: 0x8020 to 0x8037

With bit 4 of 0x8014. Counted since the board's last reset: a load, the OSD's or the HPS's reset, a new session. Written as they stand before
the session's epoch is acknowledged (0, and 65,535 for the least clocks), then a word a millisecond in turn, so a value is 3 ms old at most. The counts
stop at 65,535.

| | |
|---|---|
| 0x8020 | [15:0] lines of the K037122's layer, [31:16] rows of the Voodoo's picture, [47:32] rows of the panel, whose Voodoo row was there: not finished when their line began to be shown. [63:48] lines lost by the picture writer: the one before was still being written |
| 0x8028 | [15:0] lines on HDMI, one of whose lines of the stored picture was not whole in the line memories at its first pixel. [31:16] the analog scanout's, as in 0x40. [47:32] pictures (fields when interlaced) checked for the first three, modulo 65,536: a 0 there means that the other zeros say nothing. [57:48] the raster's line of the last late K037122 line, [58] of the odd field |
| 0x8030 | [15:0] the least clocks (64 MHz) that a line of the K037122's was finished before it was shown, [31:16] the same of the Voodoo's row with the panel's; 0 with one late, 65,535 with none seen |

The first three are not checked from a change of the raster to the second picture after it. A K037122 line can be ready three lines ahead, a Voodoo row one.
A late line shows what its buffer had. When the K037122's layer is more than 15 lines behind, it stays away until the next picture.

0x48, 0x50, 0x70 and 0x78 are cleared when the core is loaded, 0x8018 as above. Status bits 122:121 mean full screen at 1 and 4:3 else.

With 15 kHz chosen (status bit 25 at 0) and the raster in force the 24 kHz one, the core sends the picture out at 15.33 kHz
interlaced: Thrill Drive and Teraburst, which have no 15 kHz mode, and any game from a load or a reset until it writes the
Voodoo's timing. The game's vblank, 0x2008 and the swaps stay as they are. Each of the game's frames is one field, the even
lines and the odd in turn (VGA_F1 = 1 with the odd). The panel is then on lines 8-77 of each field.

The game's DIP byte is `0x7A ^ status[32:25]` with bit 1 of 0x8014 set, else `0x7B ^ status[32:25]` (Gradius IV's;
bit 0 is Monitor Type, 1 for 24 kHz): Monitor Type bit 25, 0 for 15 kHz, Screen Flip (V) 30,
(H) 31, Skip Post 32; bits 26 to 29 have no line. 27 is the harness, 0 for
JAMMA; the ARM ignores it.

## Checking it

In the core's own repository `sim/board_tb +host=<recording>` replays the PPC's side of a run of the board that still had the PPC;
the format is at the replay in `sim/board_tb/main.cpp`. The recordings come from `+hostrec=` in the
commit named at the top of that file and hold ROM data, so they are not in any repository.

With `+ring +ddr3` the same recording goes through `arm_host` and a model of the ARM. `sim/host_tb` runs
`arm_host` alone on random rings.
