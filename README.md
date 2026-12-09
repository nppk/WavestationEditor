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
- Rename performances and patches, reorder performances, copy and paste slots between banks.
- Inspector: a performance's parts and the patches they use, a patch's oscillators,
  which performances use a patch, raw bytes.

## Patch editor

Select a patch in a bank's Patches list to edit it. Each oscillator has a tab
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
- With Live on, clicking a performance in a Performances list selects it on
  the synth (bank select, program change, then the current-bank and
  current-number parameters). Confirmed on the A/D's display for RAM1, RAM2,
  RAM3 and ROM. The Live switch appears in both the performance view and the
  patch editor and is one shared setting.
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

- Editing performance and wave sequence parameters.
- Choosing macros, copying one oscillator to another, undo beyond Revert.
- All-data dumps (function 50h), system setup and multi setups are skipped on import.
- Writing a patch to a memory slot and sending whole banks have not been tried against hardware.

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
