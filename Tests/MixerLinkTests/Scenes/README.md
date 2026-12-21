# Mixer simulator scenes

Copies of the three band scenes from ShowRecorder's Mixer Link test bench (`tools/mixer-sim/scenes/`, identical at ShowRecorder 6b143ab).
SimScene loads them into the fake mixers, so the drivers are tested against the same bands the Python simulator
answers with. When a scene changes in ShowRecorder, copy it here too, and the other way round.

The wrong-routing scenes (ShowRecorder #1400) were made here first, using only keys the simulator already reads
(`usb_routing`, `card_blocks`, `osc`), so they copy into `tools/mixer-sim/scenes/` unchanged:

- `xr18-usb-main-mix.json`: every USB send carries the main mix (L on odd sends, R on even ones), after the main fader.
- `xr18-usb-post-fader.json`: USB 5 is taken after channel 5's fader (POST); USB 6 before it but following the mute (PRE+M).
- `x32-usb-upper-empty.json`: card outputs 25-32 come from user outs 25-32, all OFF, so USB 25-32 carry nothing.
- `xr18-usb-pre-tap.json` (ShowRecorder #1427): every USB send carries its own input at tap 8 (PRE) instead of AIN. It records fine; the routing check shows a note, not a problem.

The simulator answers each of these as read. Since ShowRecorder #1426 it also takes the X Air's routing writes
(`/routing/usb/NN/src` and `/pos`) and reads the send back whole. Like a real XR18 (firmware 1.26), it sends nothing
back for a set to a client that hasn't subscribed; to one that has sent /xremote, it pushes the set back as a normal
message with its value at the address set (`/routing/usb/NN/pos ,i 8`). ShowRecorder's `tools/mixer-sim` still echoes
each set with no arguments: change it there too.
