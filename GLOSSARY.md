# Glossary

The terms ShowKit shares with ShowRecorder, copied from ShowRecorder's CONTEXT.md (at dd446d82). Use these words in code, issues and docs. A term that changes meaning in ShowRecorder changes here too.

## Recording

**Show**:
One event being recorded, such as a gig, service or rehearsal. It carries the name, venue and notes, and holds one or more Takes.
_Avoid_: Session, project, event

**Take**:
One continuous recording from start to stop within a Show. It has a single sample timeline shared by all its Stems.
_Avoid_: Recording, session, clip

**Stem**:
The audio file for one USB Channel within a Take, named after that channel's Source. A stereo pair is one Stem with two channels: an Audio interface with exactly 2 USB Channels, both armed, records one stereo Stem named "Stereo" (#1088).
_Avoid_: Track file, channel file

**Marker**:
A named point at a sample position within one Take, placed by the operator, a Snapshot load or a Mixer Trigger.
_Avoid_: Cue, locator, flag

**Ready**:
The state in which the recorder is receiving audio and filling the Pre-roll but not yet writing a Take. The recorder gets ready on an Audio interface, and stands down when the screen goes away, the app sits idle or the interface is lost.
_Avoid_: Standby, monitoring, armed (that now means a USB Channel; see #991)

## Storage

**Destination**:
A place a Take is written to. There are two, written at the same time, and neither is the primary (unless Drive only is on).
_Avoid_: Backup, primary, target

**Drive**:
The external storage Destination, such as an SSD on the hub or a Mac volume.
_Avoid_: SSD, external disk

**Device**:
The internal storage Destination on the iPhone, iPad or Mac running the app. For the hardware itself, say "this iPhone", "this iPad" or "this Mac".
_Avoid_: Internal, local, phone storage, this device

**Copy**:
One Take's Stems as written to one Destination, as in "the Drive copy" and "the Device copy".
_Avoid_: Backup, mirror

**Gap**:
A stretch of a Take that is missing from one Copy because its Destination was unavailable. It is held as silence until Repaired.
_Avoid_: Dropout, hole

**Repair**:
Filling a Copy's Gaps from the other Copy after the Take ends.
_Avoid_: Sync, heal, restore

## Mixer

**Mixer**:
The digital mixing desk the recorder connects to for audio and channel information, such as an XR18 or MR18.
_Avoid_: Console, desk, board

**Audio interface**:
The USB audio device the recorder is Ready on, usually the Mixer itself (such as "X18/XR18"). Chosen in Settings.
_Avoid_: Input, audio input, sound card

**USB Channel**:
One of the numbered audio channels the mixer sends to the recorder over USB. A USB Channel is armed (recorded) or not armed. All are armed unless the operator turns some off before a Take, per Audio interface (Pro, Debug and TestFlight builds for now, #991, #1057). A channel that is not armed gets no Stem, on the Device or the Drive, and Free and an ended Trial record every channel; the others keep their numbers, so "07 Keys.wav" stays 07 when 05 is not armed. Its meter still moves. The choice is locked during a Take, read only when record is pressed, and carried by Templates. With every channel off, record is disabled.
_Avoid_: Input, track. For a channel that gets no Stem: left out, skipped, muted

**Source**:
Whatever the mixer routes to a USB Channel: an input channel, the aux input, a bus or the main mix. It carries the name and color shown for the Stem.
_Avoid_: Channel (unqualified), input

**Mixer Link**:
The connection over which the recorder reads Source names and colors, Snapshots and Mixer Triggers from the Mixer. It is separate from the USB audio, and recording never depends on it.
_Avoid_: OSC connection, control link

