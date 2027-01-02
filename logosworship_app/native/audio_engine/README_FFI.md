# LogosWorship native audio

The C++17 engine lives in this folder. The Flutter backend can bind the C ABI in
[include/worship_audio_engine.h](include/worship_audio_engine.h). Android and iOS
output adapters live in [../android](../android) and [../ios](../ios).

## Windows build and tests

Run `build_msvc.cmd` from PowerShell or a command prompt. The script uses Visual
Studio Build Tools 2022 x64, its CMake, and Ninja. It builds
`build/worship_audio_engine.dll`, `build/worship_dsp_tests.exe`, and
`build/worship_c_abi_test.exe`, then runs CTest. With the same tools already on
PATH, the equivalent commands are:

```sh
cmake -S . -B build -G Ninja -DCMAKE_BUILD_TYPE=Release
cmake --build build
ctest --test-dir build --output-on-failure
```

Tests generate synthetic WAVs at runtime. The Windows DLL exposes the render
function for testing or a future output adapter.

## C ABI and threading

- Treat `lw_engine*` as opaque. Bind `int32_t` to Dart FFI `Int32`,
  `uint32_t` to `Uint32`, `uint64_t` to `Uint64`, `int64_t` to `Int64`,
  and `float` to `Float`. Use natural struct alignment and 32-bit 0/1 flags.
  Paths are null-terminated UTF-8. A null vocal path enables MR-only playback.
  Pure Dart FFI callers can allocate zero-filled native storage with
  `lw_alloc(uint64_t bytes)` and release it with `lw_free(void*)` from the same DLL.
  Zero bytes or an allocation failure returns null.
- Create, open at the intended sample rate, prepare the local WAV pair, and set
  section markers before starting the output. The WAV loader accepts mono or
  stereo PCM16, PCM24 and IEEE float32. Both sources must match the engine rate.
  Positive vocal offsets delay the vocal and negative offsets skip its early
  samples. The MR determines the song length, with vocal out-of-range samples
  padded with silence. MP3/Ogg decoder implementations are future extensions.
- Calls to open, prepare, set sections, attach a band hook and destroy require
  a quiescent render callback and serialized control calls. Ordinary commands
  use one producer, typically one Dart isolate, and one render consumer.
  The render callback writes interleaved float32 stereo. Stop and destroy the
  output adapter before destroying its engine. Adapter stop also latches safety
  and clears voices. For an uninterrupted pad, post a song with
  `lw_engine_stage_wav_pair(engine, mr, vocal, offset, sections, count, initialFrame,
  initialVocalGain, startPlaying, padRoot, padFadeSeconds, token)` on the control
  thread while the output callback is active. Native code copies the sections
  and prepares the initial PCM window before returning. The render thread
  installs the bundle in FIFO order on the next callback and emits
  `LW_SONG_SWAPPED` (7) with the token and actual frames. Immediate seek and
  section commands after staging use the new song's limits. A null/empty MR
  with no vocal, markers, offset or initial frame switches to the band source.
  Pad root `-1` retains the current key, and 24–84 retunes an active pad.
  Staging with `startPlaying=1` continues transport if the output is already
  armed. A safety epoch change discards stale installs.
- The control thread must poll or call `lw_engine_reclaim_retired` regularly.
  This closes file handles and joins prior decode workers off the audio
  thread. Stage, prepare, poll and destroy also reclaim automatically.
  At most two installs can wait in the queue. A third returns
  `LW_QUEUE_FULL` before allocating more PCM.
- The audio thread reads from a bounded four-second cache plus a 0.75-second
  section preroll cache. A worker reads and decodes WAV blocks on disk;
  preparation fills the first window before returning. There is no whole-file
  PCM allocation. Two paired stereo sources at 48 kHz use about 3.5 MiB of
  sample cache per prepared stream, plus about 32 KiB for spare blocks across
  both caches. The reader pins a table cell while copying a frame; the worker
  publishes replacement slots atomically. A condition variable suspends the
  worker when the cache is filled and idle. A failed prepare leaves the old stream
  intact. Successful replacement releases the previous worker, file handles,
  and buffers. An underrun silences the backing at the missing sample and
  holds its cursor; the pad may continue. An unreadable stream reports
  `LW_ASSET_READ_FAILED` and stops the backing.
- Submit play, pause, seek, section queue/cancel, vocal, pad, bus and live mode
  commands through the C ABI. A successful return means accepted into the queue.
  Retry `LW_QUEUE_FULL` on the control thread where appropriate. The render
  clock keeps advancing while callbacks run, and song frames can loop or pause.
  Queue a section with an absolute output frame, section index, repeat flag and
  caller token. Ready transitions apply at the scheduled frame; late or
  unready transitions apply at the first available frame and report that
  actual frame in `LW_SECTION_APPLIED`. Provide sufficient lookahead for
  distant markers. The 5 ms boundary blend uses the prior mixed sample and
  incoming synchronized PCM. Zero duration requests the default vocal ramp
  (1.75 s) or pad fade (0.75 s). The ordinary vocal setter accepts 0–10 s.
  `lw_engine_set_vocal_level_immediate(engine, gain, seconds)` accepts 0–0.5 s.
  Zero applies on the first rendered frame; 0.02 s provides drag smoothing.
- The six bus gains apply to synthesized bus inputs. The native pad uses the
  pad bus. Send each bus's manual mute independently of its preset multiplier.
  The optional FluidSynth hook receives twelve zeroed planar dry buffers in
  stereo bus order, in chunks up to 256 frames.
  The hook and reset run on the render thread and must be allocation-free
  and bounded. Actual FluidSynth integration is a later step.
- The native pad is independent of the song cursor and can continue through
  pause, seek and looping. An explicit pad-on arms the output without starting
  the transport, even before the first play. For three different keys in quick succession, the latest
  request waits until a pad voice slot frees.
- Backing mute is separate from panic. Panic and route-loss notifications
  atomically silence output and invalidate prior playback commands, including
  pad and band tails. Route loss increments `route_revision`. Confirm only
  the latest revision after checking the actual route, then call play
  explicitly or issue a new pad-on command for pad-only output. Software cannot
  retract samples already handed to the device.
- `poll_event` returns 1 for an event and 0 for an empty queue. Poll from one
  control consumer. The bounded event queue may drop notifications if it
  fills. Reconcile with `get_state`, which exposes latest counters and status.
  Transfer events to Flutter outside the audio callback.

## Mobile adapter build and integration

**Android** uses Oboe via its CMake Prefab package. Point the Android build at
`../android/CMakeLists.txt` and add `../android/java` to the Java source set.
The Java routing/focus helper requires Android API 26 or later and compilation
against API 33 or later. Use `NativeOutput(context, engineAddress)`, select a
device ID, and start at the prepared rate. Android focus permission and current
device selection must be confirmed at playback time. On device loss or focus
loss, inspect the route revision, reopen the output explicitly, confirm the new
route, and issue play. Lifecycle methods are main-thread calls.

**iOS** uses the CMake framework target in `../ios`, with AVFoundation and ARC.
Configure with Xcode and the iOS SDK:

```sh
cmake -S ../ios -B ../ios/build -G Xcode -DCMAKE_SYSTEM_NAME=iOS -DCMAKE_OSX_DEPLOYMENT_TARGET=13.0
cmake --build ../ios/build --config Release
```

Embed and sign the resulting framework in the host project. Bind the four
`lw_ios_output_*` lifecycle functions in `av_audio_output_adapter.h`. Call them
from a serialized control context and validate the selected audio route before
rearming. The adapter locks output if the session negotiates a different
sample rate from the requested engine rate. An output interruption or graph change latches the engine. Route
confirmation alone leaves it silent.

The adapters currently expose one stereo output pair. Separate PA/IEM routing,
app wiring, Android NDK compilation, iOS Xcode compilation, and hardware route
leakage/latency measurement are separate verification steps.


## MIDI band C ABI

Load a UTF-8 path to an SMF Type 0/1 PPQ file with `lw_band_load_midi`. The parser
keeps all tempo and meter changes, track names, channel program changes and
CC64 events. The runtime uses integer frame conversion with carried fractions.
Drum channel 10 is never transposed. Routing follows each note's program,
unless its zero-based track index has an explicit override. The track query
returns the override or the representative automatic bus (first note).
SMPTE divisions and files over 8 MiB, 256 tracks or 250,000 retained events
return `LW_ASSET_ERROR`.

```c
lw_band* lw_band_create(uint32_t sample_rate);
void lw_band_destroy(lw_band*);
int32_t lw_band_attach(lw_engine*, lw_band*);
int32_t lw_band_load_midi(lw_band*, const char* midi_utf8);
int32_t lw_band_set_track_bus(lw_band*, uint32_t track, uint32_t bus);
int32_t lw_band_get_track_bus(const lw_band*, uint32_t track, uint32_t* out_bus);
int32_t lw_band_set_transpose(lw_band*, int32_t semitones);
int32_t lw_band_set_humanize(lw_band*, uint32_t enabled);
int32_t lw_band_trigger_buildup(lw_band*, float seconds);
int32_t lw_band_set_polyphony_limit(lw_band*, uint32_t limit);
int32_t lw_band_get_info(const lw_band*, lw_band_info*);
int32_t lw_band_set_sf2_hook(lw_band*, const lw_band_sf2_hook*, void* user);
```

- `lw_band_info` is 48 bytes, aligned to 8. It starts with a uint64 frame count,
  followed by eight uint32 fields (tracks, notes, tempo changes, meter changes,
  active voices, polyphony, numerator, denominator), a float BPM and an int32
  transpose. Meter and BPM are the effective values at tick zero.
- Create/load off the render thread, then attach at the engine's sample rate.
  Load and provider replacement require a detached handle. Suspend audio
  callbacks and drain queued operations before changing attachment or
  destroying either handle. NULL detaches, and the caller owns the band.
  Configure sections after attaching, or pass them with a null-MR staged song.
  Loading a new MIDI can be done on a separate detached handle before swapping
  at a quiescent point. An active WAV takes precedence over the attached band.
- Route, transpose, humanize, polyphony, and buildup setters use atomics.
  A single controller owns configuration and lifetime. The audio thread never
  allocates, opens files or loads a provider. The default synth uses no sample
  or SF2 bank. MIDI data and two precomputed timelines scale with note count.
  Default polyphony is 48 (range 8–64). Buildup accepts (0, 10] seconds.
- The optional SF2 provider is native-only. Load it dynamically on the caller
  side, then install its nonblocking note/render/reset callbacks before
  attachment. Note events carry the voice slot, bus, GM program, note, velocity
  (zero means off), and a frame offset into the next render block. Preserve
  order for same-offset events and write the six stereo dry pairs. Reset clears
  all voices and pending events. Keep the provider loaded until detachment
  and hook removal are complete. The DLL itself has no SF2/FluidSynth dependency.
