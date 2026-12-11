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

The window is dressed like the instrument: a black panel with white
capital lettering, a grey-green display with six keys under it, and one
colour of light per section. It is dark in any system appearance. No fonts
are bundled; the display's lettering is a 5×7 dot font drawn by the app.

- **Display and keys.** The display shows the page, the bank, and the slot
  number and name of whatever is selected. Along its bottom edge are the
  labels of the six keys beneath it, which change with the page: in the
  browser they choose the kind of slot, step through the banks and open the
  editor; in a
  patch they are Wave A to D, Mix and Info; in a performance they step through
  the parts, mute or solo one and open its patch; in a wave sequence they step
  through the steps, add, delete, play and revert. A lit label is the one in
  force; a faint one does nothing at the moment. To the left are the MIDI
  indicator (click it for ports and channel) and the DEC and INC keys, which
  step to the previous or next slot; to the right EXIT, which goes back (from
  a patch opened out of a performance to that performance, otherwise to the
  browser), and LIVE. It stays put on every page. Each way of getting around
  has one control: the keys choose the kind of slot and the page. The bank is
  the exception: the BANK − and BANK + keys step through the banks, and the
  bank buttons pick one directly and take a dragged slot. Otherwise, what a
  key does is not also a button on the page.
- **Browser** (⌘1). Choose Performances, Patches or Wave Sequences with the
  keys under the display, then a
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
- **Edit** (⌘2). A performance is laid out as cards, like the patch editor.
  Every part has its own colour, used wherever that part shows.
  - **Parts.** The eight parts, each with its bank, patch, the waves its
    patch plays (dots lettered A to D), its level as a bar, its transpose and
    its key range as a stretch of a bar. Click a part to pick it; double-click
    it, or press the PATCH key, to open its patch in the patch editor below.
  - **Part card.** The picked part in its colour: the patch's name and, for
    each of its waves, a picture of the wave or the steps of its wave
    sequence; then level, transpose, detune, key range, velocity range, delay
    and how voices are given out (polyphonic or unison). The MUTE,
    SOLO and PATCH keys under the display act on the picked part.
  - **Key Zones** and **Velocity Zones.** One bar per part on a dark panel,
    with a keyboard under the key zones. The picked part glows and its keys
    are tinted on the keyboard; a click on a bar picks that part.
  - Part settings are shown as stored, not yet editable.
  - **M** mutes a part; Option-click M leaves that part playing alone (again
    to unmute everything), and the ALL ON key clears the mutes. Mutes are for
    listening: they last until the app quits and are not stored in the library
    or on the synth. With Live on and the synth on that performance, the
    library's version of the performance is sent to the synth's edit buffer
    with the muted parts marked as not in use, and sent whole again on unmute
    or when Live is switched off. With Live off the mutes are only shown.
    Checked on an A/D (OS 1.25) by measuring its audio output while notes
    were sent from the Mac: with parts 2 to 6 of a performance muted in the
    app, a key only those parts cover was silent and a key of part 1 sounded;
    Unmute All brought them back; the muted state held for a minute. It was
    also confirmed by ear from a keyboard. One measurement found the mutes
    undone after notes had been played from a keyboard through a DAW; that did
    not happen again and its cause was not found.
    `swift run wstool livetest mute FILE.syx BANK SLOT` plays a chord before
    and after silencing every part, for checking by ear (add `levels` to set
    part levels to 0 instead, which measured silent as well).
    `swift run wstool seq FILE.syx STEP...` runs small steps against the
    synth (select a performance, send one with parts out of use, play a
    key); the steps are listed in the source.
  - Double-click a part, or pick it and press the PATCH key, to open the patch
    it plays; EXIT then leads back to the performance.

Dragging between banks has not been exercised yet; swapping within a bank,
undo, search, keyboard stepping and the editor pages have.

## Wave sequence editor

Pick Wave Sequences in the Browser and open one (double-click, Return or the
Edit button). The screen follows the patch editor: a Steps card on top, then
cards for the selected step, the loop, the start and the list of waves, each
with its own colour and icon.

The sequence is a row of blocks on a dark panel, one per step: the width is
the step's duration, the filled height its level, the shaded wedge at the
right its crossfade into the next step. The same wave always has the same
colour, and each block carries a small picture of its wave (a real shape for
the plain waves, a fixed squiggle per wave for the rest). The strip beside the
name shows the whole sequence at a glance.

- **Arrange.** Drag a block left or right to move it. Drag its right edge to
  change the duration, the top line of its fill to change the level. Delete
  removes the selected steps, Duplicate copies one, and the arrow keys step
  through them. Shift- or ⌘-click selects several; the controls below and a
  level drag then change all of them.
- **Add waves.** The list at the right holds every wave of the A/D with a
  search field. Drag a wave onto the row to add a step where you drop it, or
  double-click it to give its wave to the selected steps. A new step takes
  its timing from the step before it.
- **Loop and Start cards.** The green bracket above the row is the loop; drag
  its ends. Repeats (off, a count, forever) and direction are on the Loop
  card, whose top line says in words what the loop does. The start step and
  the start modulation are on the Start card. A right-click on a step sets
  the loop ends or the start step there.
- **Step card.** It takes the colour of the selected step's wave and shows the
  wave's picture and name. Coarse and fine tune, level, duration and crossfade
  are bars to drag (Option-drag for fine steps), each with a field for typing
  the number and a stepper; Gate is a switch (the step holds for as long as
  the key is down).
- **Play.** The PLAY key under the display runs a playhead along the row:
  the step that is playing lights up, a line sweeps through it, and the words
  on the Steps card say which step and which pass through the loop it is on.
  When playing goes back to the start of the loop a spark flies along the
  loop bracket; with a back-and-forth loop the line runs backwards and a ring
  opens where it turns. A gate step glows until Stop is pressed, and a
  sequence whose loop is off comes to rest on its last step. If the row is
  wider than the window it scrolls to keep the playing step in view. With
  Live on and the synth playing this sequence, Play also holds a note on the
  synth (the same as Hold a Note), so the picture starts with the sound.

  The playhead also follows your playing: each key you press on a keyboard
  the Mac can hear starts it, and it stops when the last key comes up (a held
  sustain pedal keeps it going). The Keys menu beside Tempo chooses which
  MIDI input to follow (any input, one input, or off). The editor only
  listens there, in parallel with a DAW or anything else using the keyboard;
  it sends nothing because of it. It follows the newest key only, while on
  the synth every held note runs its own copy of the sequence.

  The picture is worked out in the editor from the sequence's settings; it is
  not read from the synth. Tempo sets how fast it runs: a step length of 24
  is taken as one beat at that tempo, so set it to match what you hear. Three
  things are assumptions that have not been checked against the A/D by ear:
  that speed, that a counted loop plays once and then repeats that many more
  times, and that a back-and-forth loop counts each turn as one repeat.
  Modulation of the start step is not followed.
- The 32 wave sequences of a bank share 500 steps; the meter at the top right
  shows how many are free, and a change that would not fit is refused.
- Every change can be undone (⌘Z); Revert restores the sequence as it was when
  it was opened. ROM sequences are shown but locked: copy one to a RAM bank
  (right-click, Copy, then Paste Here) to build on it.

With Live off, edits change the library only. The Wavestation takes wave
sequences as a whole bank, so they reach the synth with Send on the bank's
wave sequence list (Synth ▸ Send This List to Synth…), which replaces all 32
sequences stored in that bank. Tried on the A/D with RAM1: the synth confirmed
the load, and reading the bank back returned exactly the bytes that were sent,
both for the unchanged bank and for one with a step added to a sequence, and
the added step was heard on the synth when the performance was played.

### Hearing a wave sequence on its own (Live)

With Live on, selecting a wave sequence in the browser or opening it in the
editor makes the synth play that sequence by itself: no performance or patch
has to be loaded by hand.

- The editor sends a one-part performance and a plain one-oscillator patch
  (full level, filter open, organ-style envelope, no modulation) to the
  synth's edit buffers and points the patch at the wave sequence. Play a key,
  or press Hold a Note in the editor to hold middle C from the Mac. Stored
  performances and patches are not touched; the effects are those of the
  performance the audition was built on. Select any performance on the synth
  to leave the audition.
- Anything that makes the synth select a performance ends the audition: its
  front panel, or a program change from a keyboard or sequencer on the same
  MIDI port. The synth then plays that performance again, and the editor
  cannot see this. Play Alone Again in the green bar sends the audition once
  more; selecting another wave sequence does too, as the performance goes
  out with every audition.
- To see what the editor sent, start it with `WS_MIDI_LOG` set to a file
  path: every message sent is appended there with its time and first bytes.
- For a RAM bank the editor then reads the bank's wave sequences from the
  synth (about six seconds, once per bank while Live stays on) and compares
  them with the library. The audition is sent before this, about two seconds
  after the sequence is selected, and once more after it. If they differ the synth still plays its own version
  and the editor says which sequences differ; Send or Receive the list to
  bring the two in line.
- When the other sequences of the bank match, edits to the open sequence can
  follow on the synth as you make them. **The Wavestation has no edit buffer
  for wave sequences: each such change is stored in the synth's RAM bank at
  once.** The editor therefore asks once per session before the first change
  is written (after a drag has ended, not in the middle of it). If the synth
  holds a different version of the open sequence, the question says so, and
  "Write Edits to the Synth" replaces the synth's version with the editor's.
- Answer "Keep Edits in the Library" and Live only plays the synth's version:
  edits are then **not heard** and reach the synth with Send as before. The
  green bar says so and offers "Write Edits to Synth…" to switch writing on
  after all; switching Live off and on asks again too. Undo and Revert are
  written to the synth like any other change.
- Step values, the loop, the start step and its modulation go out as the
  synth's own parameter messages, a few per change at 40 ms apart (the A/D
  took runs of 70 to 90 at that pace, and at half of it, without loss; at a
  fifth of it values went missing), and are heard on the next note. Moving
  a step is sent the same way, as new values for the steps in between.
  Adding or removing a step cannot be done by message on the A/D (it
  ignores the insert-step and delete-step commands), so without spare steps
  the editor sends the bank's wave sequences again, which takes about six
  seconds; edits made meanwhile follow afterwards. The name is not sent
  live.
- Spare steps make adding and removing steps quick. When the bank has to be
  sent for a sequence that loops forever (from a start step no later than
  the loop's end, with no start modulation), the editor sends that sequence
  with up to 16 unused steps after its last one. Steps after an endless loop
  are never played, so the sound is the same. From then on a step is added
  by writing its values into the first spare step and removed by leaving it
  behind as a spare, with a few messages instead of a bank send; inserting
  near the front of a long sequence rewrites the steps after it and takes
  longer. The library never holds the spare steps. Switching Live off sends
  the bank once more without them; if the app is quit first they stay on
  the synth until that bank is next sent, and the editor recognises them.
  Tried on the A/D with RAM1 sequence 27: after the one bank send, a step
  added at the end took 0.1 to 0.3 s, one removed at the end 0.6 s, a step
  inserted or removed near the front of 14 steps about 2 s, and the bank
  read back played the same as the editor's sequence each time. From the
  app, steps were added and removed without a bank send, and after Live was
  switched off the synth held the sequence without spare steps.
- Changing another sequence of the same bank (paste, undo of older work, a
  receive) ends the following until the sequence is selected again and the
  bank compared afresh.
- ROM sequences can be heard but not edited.

Crossfades: the synth cuts a crossfade that does not fit, and the editor now
does the same, live or not. The crossfade into a step and the one out of it
together take at most twice the step's duration; shortening a step cuts the
crossfade into it first, then the one out of it; and a crossfade set on the
loop's last step is also limited by the loop's first step. All 128 factory
sequences of the tested unit keep to the first rule (`checkwaveseqs` reports
it); two do not keep to the loop rule, and the editor leaves those alone
until the crossfade, the loop or the loop's first step is edited.

Tried on the A/D (OS 1.25) with RAM1 sequence 27, reading the bank back after
each change and comparing it with the expectation: level, duration (including
GATE), wave (including an expansion wave), coarse and fine tune, crossfade,
loop start and end, repeats, direction, start step, modulation source and
amount, a moved step, an added step and two removed steps all arrived as
sent. The same was then done from the app (allowing writes, a value change,
Add Step, changes made during the bank send, Undo, lengthening a step by
dragging): the synth's bank matched the editor's library, and stored
performances and patches were byte-identical to the backup throughout. RAM1
was restored from the backup afterwards and read back identical. The
audition's sound has not been confirmed by ear yet.

`swift run wstool wavelive audition FILE.syx BANK SLOT` sets up the audition
and plays three notes. `swift run wstool wavelive edit FILE.syx BANK SLOT
EDIT... [--expect OUT.syx]` writes edits (such as `level:2:40`, `insert:4:200`,
`move:2:6`, `loop:3:5`) to the stored sequence on the synth,
`swift run wstool wavelive restore FILE.syx BANK 0` sends a file's wave
sequences for a bank back to the synth, and
`swift run wstool comparewaveseqs A.syx B.syx` compares two files by what
their sequences play, for checking a readback against the expectation.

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

Select a patch in the Browser and open Edit. Each oscillator has a key under
the display, with what it plays written above the key's label; the MIX key has
the vector (mix) envelope; INFO shows where the patch is used and its raw bytes.
Edits change the library right away; Revert restores the patch as it was when
it was opened.

An oscillator's page is a set of cards, one per section, each with its own
colour, icon and picture. The strip above them jumps to a section and flashes
its card.

- **Wave**: the wave's name on a display, with the steps of its wave sequence
  or a picture of the wave. Only the plain shapes (sine, triangle, square,
  pulse, saw) are drawn as they are; every other wave gets a squiggle worked
  out from its number, to tell waves apart, not to show the real waveform.
- **Filter**: the low-pass response; drag sideways for the cutoff. The dashed
  lift at the top end is the exciter.
- **Amp Envelope** and **Envelope 1**: drag a point up and down for its level
  and sideways for the time to reach it. The dashed stretch is the held note.
- **LFO 1 and 2**: the wave from key-down, with its delay and fade-in; drag
  sideways for the rate and up and down for the amount. Shapes are picked
  from five small drawings.
- **Pitch**: the ramp a note starts with; drag for its amount and time.
- **Pan**: where low and high keys, and soft and hard notes, land between
  left and right.
- **Mix**: the path on the diamond with A, B, C and D at its corners (A left,
  B top, C right, D bottom, as around the synth's joystick); drag its points.

The graphs are sketches of the settings, not measurements: their time and
frequency scales are not the synth's. Which side positive pan amounts and mix
values lean to follows the usual convention and has not been checked by ear.

Numbers are thin sliders with the value written beside them: click or drag to
set one, hold Option while dragging for fine steps, or use the arrows beside
it. A modulation source and its amount
share a row; the source is greyed while its amount is 0.

`WS_SNAPSHOT=FOLDER` makes the app draw its window with the patch editor's
pages into PNG files in that folder and quit without showing it
(`WS_SNAPSHOT_PATCH=BANK:SLOT` and `WS_SNAPSHOT_SIZE=1360x860` choose the patch
and the size; `WS_SNAPSHOT_SEQUENCE=BANK:SLOT` draws the wave sequence editor
instead, `WS_SNAPSHOT_PLAY=SECONDS` shows its playhead that far into playing,
`WS_SNAPSHOT_PERFORMANCE=BANK:SLOT` draws the performance screen and
`WS_SNAPSHOT_BROWSER=BANK` the browser). It sends nothing to the synth and
only reads the library.

- **Live** makes the synth follow the editor. Switching it on points part 1 of
  the performance selected on the synth at the patch's slot, sends the
  library's version of the patch to the edit buffer, and from then on sends
  each edit as a parameter-change message. Opening another patch re-points the
  part; Revert resends the whole patch. Only the synth's edit buffers change.
  The other parts of the performance keep sounding, so a one-part performance
  gives the cleanest audition.
- A patch opened from a part of the performance the synth is on is edited in
  its place instead: that part is made the current one and the patch is sent
  to the edit buffer, so the performance stays as it is, mutes included, and
  Back does not select the performance again. Muting the other parts then
  leaves the patch being edited on its own. Changing the mutes loads the
  performance afresh, so the patch is set up again when it is opened next.
  The messages were checked in the MIDI log; for parts other than part 1 this
  has not been confirmed by ear yet.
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
