CABLEsends for REAPER  •  v0.4.5

INSTALL

Requires ReaImGui and js_ReaScriptAPI, available through ReaPack.
For a ReaPack install, run FERRO_CABLEsends in the Main Action List.
For a manual install, keep Mixer Wiring.lua and its Mixer Wiring
support folder together, then load the script via New action > Load
ReaScript. Run the same action again to close the overlay.

PATCH

IN connectors are rings at the top of the mixer rack. OUT connectors
are filled dots at the bottom. All cables for a stereo pair share
one connector. The inline labels 1, 3, 5, and 7 stand for the first
four stereo pairs.

• Click a numbered label to start a cable from an IN or an OUT.
  Click a compatible pin on another track to create the send.
• Shift-click each drop to keep a fresh cable on the same anchor.
  A plain drop creates the final send. Escape ends patching and keeps
  any sends already created.
• Click + on either row to open the 28 stereo pairs from 9–10 through
  63–64.
  With a cable in hand, click a pair in the picker to drop it. You can
  also start a cable directly from a picker pair.
• Click a cable body to disconnect its nearer end. Click a matching
  pin to reconnect it. Escape restores the route if it is still in hand.
• Option-click on macOS or Alt-click on Windows to delete a cable.
  Option/Alt-click a numbered pin to delete every cable attached to
  that IN or OUT pair in one undoable edit.
• Hover a pin to highlight its cables and see their routes with track
  numbers. Hover a cable body to highlight that cable alone.
  REAPER's Undo reverses completed sends, moves, and deletions.

The mixer wheel and scrollbar remain available during patching.
New sends carry stereo audio and expand track channels as needed.

READ THE WIRES

Each destination pair has a consistent color. Channels 1–2 are cyan,
3–4 orange, 5–6 green, and 7–8 violet. With the picker closed, cables
on channels 9–64 meet at +. The open picker shows their exact pins
in a grid beside their labels, with a separate gutter for the cable ends.

A cable continues to the viewport edge when its strip scrolls offscreen.
An arrow on the nearest visible folder points to a hidden child route.
Unhide the child to see the exact connector. The send stays on the child.
A free ring marks an endpoint without a visible strip or folder.

The chevrons show direction independently of signal level. This view
covers explicit aligned stereo sends within channels 1–64. Master/parent
paths, hardware outputs, MIDI-only routes, mono sends, and wider sends
are outside this view.

WINDOWS

The overlay limits Windows redraws to about 30 frames per second.
It batches cable strokes and limits mixer hit testing per redraw.
