# ShowKit

The Swift package shared by ShowRecorder and Virtual Soundcheck: reading Shows and Takes, Broadcast WAV Stems, USB audio (AudioIO, CoreAudioIO), OSC and the Mixer Link, and the Drive.

**Empty for now.** The code is still in `Packages/ShowRecorderKit` in ericdahl-dev/ShowRecorder. It moves here when Virtual Soundcheck work starts. The plan and what's decided are in ShowRecorder issue #531:
1. Pull Show and Take reading out of `Recording` into a module of its own.
2. Move only the shared modules, with their git history.
3. Each app depends on an exact ShowKit version.
4. Remove the old copies once CI's macOS and iOS builds are green.
5. Merge right after a ShowRecorder tag.
