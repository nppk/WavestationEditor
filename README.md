# Wavestation Editor

A macOS librarian (and, in time, patch editor) for the Korg Wavestation A/D.

## Build and run

Needs the Xcode Command Line Tools (Swift 5.9 or later). Full Xcode is not required.

```bash
./Scripts/make-app.sh
open "build/Wavestation Editor.app"
```

## Try it without a synth

```bash
swift run wstool selftest
swift run wstool demo build/demo.syx
WS_LIBRARY=build/demo.syx "build/Wavestation Editor.app/Contents/MacOS/WavestationEditor"
```

`WS_LIBRARY` points the app at a different working file, so the demo data never
mixes with your real library (`~/Library/Application Support/Wavestation Editor/Library.syx`).

## What works

- Receive performances, patches and wave sequences per bank (RAM1, RAM2, RAM3, ROM, CARD).
- Send a bank list back to the synth (with confirmation; ROM is read-only).
- Import and export standard `.syx` files; the library itself is a plain `.syx` file.
- Rename performances and patches, rearrange performances by dragging, copy and
  paste slots between banks, with undo.
- A performance page with its parts, key zones and velocity zones, leading into
  the patch each part plays.
- A wave sequence editor: steps as blocks on a timeline that are dragged into
  order, stretched and levelled, with waves dragged in from a list.

## The window

The layout takes its cues from Korg's software Wavestation: a display strip at
the top, bank buttons, and a whole bank in view at once.

- **Display strip.** Bank, slot number and name of whatever is selected, arrows
  to step to the previous or next slot, the MIDI connection (click it for ports
  and channel) and the Live switch. It stays put on every page.
- **Browser** (⌘1). Choose Performances, Patches or Wave Sequences, then a
  bank. Banks are colour-coded: RAM orange, ROM purple, CARD pink, and the same
  colours mark every mention of a bank elsewhere. All slots of the bank are
  laid out in columns, read downwards. The dots at the right of a performance
  are its parts, each in the colour of the bank its patch comes from; for a
  patch they are its oscillators, with a wave mark when one plays a wave
  sequence.
  - Click selects, ⌘-click and ⇧-click select several, arrow keys walk the
    grid, Return or a double-click opens the editor.
  - Drag a performance onto another slot and the two trade places. Hold Option
    while dropping to copy over the target instead. Hold the dragged slot over
    another bank button for half a second to carry it into that bank. ⌘Z undoes
    it. Patches are not dragged: performances point at patches by position, so
    moving one would change every performance that uses it. Copy and Paste Here
    in the right-click menu work for both.
  - The search field looks through every loaded bank at once.
  - The panel at the right shows the selected slot: a performance's parts, a
    patch's oscillators and the performances that use it, raw bytes.
- **Edit** (⌘2). A performance shows its eight parts with bank, patch, level,
  transpose and key range, a picture of the key zones and velocity zones, and
  an Edit Patch button per part; the patch editor then has a button back to
  the performance. Part settings are shown, not yet editable. A patch opens in
  the patch editor below.

Dragging between banks has not been exercised yet; swapping within a bank,
undo, search, keyboard stepping and the editor pages have.

## Wave sequence editor

Pick Wave Sequences in the Browser and open one (double-click, Return or the
Edit button). The sequence is a row of blocks, one per step: the width is the
step's duration, the filled height its level, the shaded wedge at the right
its crossfade into the next step. The same wave always has the same colour.

- **Arrange.** Drag a block left or right to move it. Drag its right edge to
  change the duration, the top line of its fill to change the level. Delete
  removes the selected steps, Duplicate copies one, and the arrow keys step
  through them. Shift- or ⌘-click selects several; the controls below and a
  level drag then change all of them.
- **Add waves.** The list at the right holds every wave of the A/D with a
  search field. Drag a wave onto the row to add a step where you drop it, or
  double-click it to give its wave to the selected steps. A new step takes
  its timing from the step before it.
- **Loop.** The green bracket above the row is the loop; drag its ends. Repeats
  (off, a count, forever), direction, the start step and the start
  modulation are in the Sequence box. A right-click on a step sets the loop
  ends or the start step there.
- **Step box.** Wave, coarse and fine tune, level, duration, crossfade, and
  Gate (the step holds for as long as the key is down).
- The 32 wave sequences of a bank share 500 steps; the meter at the top right
  shows how many are free, and a change that would not fit is refused.
- Every change can be undone (⌘Z); Revert restores the sequence as it was when
  it was opened. ROM sequences are shown but locked: copy one to a RAM bank
  (right-click, Copy, then Paste Here) to build on it.

Edits change the library only. The Wavestation takes wave sequences as a whole
bank, so they reach the synth with Send on the bank's wave sequence list
(Synth ▸ Send This List to Synth…), which replaces all 32 sequences stored in
that bank. Tried on the A/D with RAM1: the synth confirmed the load, and
reading the bank back returned exactly the bytes that were sent, both for the
unchanged bank and for one with a step added to a sequence, and the added
step was heard on the synth when the performance was played. There is no live
audition of a single step; reselect the performance on the synth to hear a
sequence that was just sent.

`swift run wstool waveusers BANK FILE.syx...` lists which performances play
each wave sequence of a bank.

`swift run wstool checkwaveseqs FILE.syx...` checks the step model against
real banks. For the four banks of the tested A/D, rewriting each of the 128
sequences unchanged reproduces the bank byte for byte, except one factory
sequence whose stored start link is stale. One field is not recomputed: the
per-step position table the synth uses for start modulation is kept as
stored, so a sequence with a modulated start may start slightly off after its
steps are moved or retimed.

## Patch editor

Select a patch in the Browser and open Edit. Each oscillator has a tab
with its wave, pitch, filter, envelopes, LFOs and pan; the Mix tab has the
vector (mix) envelope with draggable points; Info shows where the patch is used
and its raw bytes. Edits change the library right away; Revert restores the
patch as it was when it was opened.

- **Live** makes the synth follow the editor. Switching it on points part 1 of
  the performance selected on the synth at the patch's slot, sends the
  library's version of the patch to the edit buffer, and from then on sends
  each edit as a parameter-change message. Opening another patch re-points the
  part; Revert resends the whole patch. Only the synth's edit buffers change.
  The other parts of the performance keep sounding, so a one-part performance
  gives the cleanest audition.
- With Live on, selecting a performance in the Browser selects it on
  the synth (bank select, program change, then the current-bank and
  current-number parameters). Confirmed on the A/D's display for RAM1, RAM2,
  RAM3 and ROM. The Live switch sits in the display strip and is one shared
  setting; the performance the synth is on is marked in the grid.
- Live needs "Parameters" on the synth's MIDI page set to RECOGNIZE (with it
  OFF the synth ignores the changes); the app reads the setup block when Live
  is switched on and says so if it is off.
- **Send Patch…** sends the whole patch as a single-patch dump. The synth
  answers "data load completed", keeps it in the edit buffer and leaves the
  stored patch untouched. It is heard only when a part points at that slot,
  which Live arranges.
- All of this was checked by ear on an A/D (OS 1.25) with a RAM1 patch. Other
  banks use the same messages but have not been tried; neither has every
  individual parameter.
- Macros are shown but cannot be chosen; editing a module turns its macro into
  "User", as on the synth.

`swift run wstool checkpatches FILE.syx...` checks the parameter model against
real patches. For the 140 patches of the tested A/D every one of 22,126 values
is inside its declared range, and the values the synth derives (mix-envelope
cycle counts and slopes, LFO fade increments) are reproduced for all but a few
patches that carry stale ones.

## Not done yet

- Editing performance parts.
- Copying wave sequences between banks has only been checked in the model.
- Choosing macros, copying one oscillator to another, undo for patch parameter
  edits beyond Revert.
- Moving patches while keeping the performances that use them pointed at the
  right slot.
- All-data dumps (function 50h), system setup and multi setups are skipped on import.
- Writing a patch to a memory slot and sending patch or performance banks have not been tried against hardware (a wave sequence bank has).

## Tested against hardware

A real A/D (OS 1.25, global channel 1) through a CME U2MIDI Pro: `linktest`
passes, and `survey` reads the performances, patches and wave sequences of
RAM1, RAM2, RAM3 and ROM (twelve dumps, all the documented size with a correct
checksum, every name readable). CARD does not answer with no card inserted.

`swift run wstool livetest STAGE FILE.syx [BANK SLOT]` checks the sending paths
in stages (`setup`, `dump`, `stored`, `notes`, `transpose`, `audition`, `select`). On
that unit a single-patch dump is acknowledged and lands in the edit buffer
only: the slot read back unchanged, and RAM1 re-read afterwards was
byte-identical to the backup. With "Parameters" set to RECOGNIZE, `transpose`
(every part of the selected performance up an octave) and `audition` (part 1
soloed on a patch, a live coarse-tune change, then a whole-patch send) were
all confirmed by ear.

## Checking the MIDI connection

All of these are read-only except `note`, which plays middle C on every channel.

```bash
swift run wstool loopback
swift run wstool heartbeat
swift run wstool probe
swift run wstool linktest
swift run wstool note
```

- `loopback` proves the app's MIDI code with virtual ports, no hardware involved.
- `heartbeat` times the idle bytes arriving from the input. A Wavestation sends
  one every 200 ms.
- `probe` asks for RAM1's performances on each channel and reports which one answers.
- `linktest` asks for one performance five times and says whether all 371 bytes
  of each reply arrived. Run it first whenever the interface or cabling changes.
- `cabletest --in NAME --out NAME` is for one cable looped from an interface's
  MIDI OUT straight into another's MIDI IN, with no synth in between. It sends a
  note and harmless SysEx messages of growing length (8 to 861 bytes) and says
  up to which length they came back intact.
- `survey DIR` reads every bank from the unit into `.syx` files.
- `capture DIR` waits for a dump started on the synth (MIDI → SYSEX → EXECUTE),
  saves it and prints the names in it. Needs only the Wavestation MIDI OUT cable.

With more than one MIDI interface connected, name the ports: `--port NAME` for
both directions, or `--in NAME` and `--out NAME` to listen on one interface and
send through another, for example `--in "SL CTRL" --out Quantum`.

## Cabling

Requesting data and sending it back need both directions: interface MIDI OUT to
Wavestation MIDI IN, and Wavestation MIDI OUT to interface MIDI IN. With only the
second cable, the app still picks up any dump you start from the synth's
MIDI → SYSEX page while it is open.

## Known problem: PreSonus Quantum 2626 MIDI input

The Quantum 2626's MIDI input passes about 2,000 bytes per second; MIDI runs at
3,125. Short messages arrive whole, but in anything longer than about 77 bytes
roughly one byte in three is dropped, so every dump from the synth arrives
short with a wrong checksum (`linktest` shows 266 of 371 bytes). It is the same
with the old and new CoreMIDI input APIs and with the interface's audio engine
running, and repeated reads lose the same bytes, so the app cannot repair it.
The app refuses such dumps instead of storing damaged data. Sending to the
synth is a separate path and is not affected by this, but has not been tested
with a full bank. The loss is identical at 44.1 kHz and 96 kHz.

A class-compliant USB MIDI interface avoids it: a CME U2MIDI Pro delivers every
dump whole.

A Studiologic SL mk2 keyboard is not a substitute. With its Global setting
MERGE IN on USB it forwards its MIDI IN socket to the computer, but only for
short messages: `cabletest` got SysEx back intact up to 64 bytes, nothing at 96,
and after that the keyboard forwarded nothing at all until it was restarted.

## Layout

- `Sources/WavestationKit` — SysEx codec, data model, CoreMIDI transport. No UI.
- `Sources/WavestationEditor` — the SwiftUI app.
- `Sources/wstool` — command line: `selftest`, `info FILE.syx`, `ports`, `demo FILE.syx`,
  plus the connection checks above.
- `Reference/` — OCR text of Korg's SysEx appendix (not tracked in git).
- `Captures/` — SysEx read from a real unit, used as test data (not tracked in git).
