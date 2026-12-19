# Photos Cleaner

Inspect one SDR video at a time, encode a smaller HEVC copy with FFmpeg,
then verify its capture time, metadata and position in Apple Photos.
Each operation is explicit. Running the command without arguments shows help.

```text
                         +--> video -> x265 (CRF 20) ---+
                         |                              |
  original QuickTime ----+--> audio, timed metadata ----+--> review copy
                         |                              |         |
                         +--> dates, GPS, rotation -----+         v
                                                        check timing, tracks
                                                        and visual quality
                                                                  |
                                                  smaller + VMAF >= 96?
                                                     /            |
                                                   no            yes
                                                   /              |
                                                stop       inspect locally
                                                                  |
                                                      import + check Photos
                                                                  |
                                                      explicit trash command
                                                                  |
                                                       Recently Deleted
```

The original stays in Photos during review and import. A failed check blocks
the removal command. The tool never empties Recently Deleted. If iCloud
Photos is enabled, changes in Photos can reach your other devices.

## Install with Homebrew

The formula installs the command with Ruby, SQLite support and FFmpeg.

```sh
brew install marianposaceanu/tap/photos-cleaner
photos-cleaner --help
```

Use `photos-cleaner` in place of `bin/photos-cleaner` in the examples below. The same Photos permissions and review steps apply.

## Set up from source

Use macOS, Ruby 3.2 or newer, Bundler, and an FFmpeg build with `ffprobe`,
`libx265` and `libvmaf`. Run these commands from the repository root.

```sh
bundle install
ffmpeg -hide_banner -encoders 2>&1 | grep libx265
ffmpeg -hide_banner -filters 2>&1 | grep libvmaf
bin/photos-cleaner --help
bundle exec rake test
```

The file encoder runs locally. Library operations expect the default
`~/Pictures/Photos Library.photoslibrary` to be open in Photos with the
original downloaded. The SQLite connections are read-only. Apple can
change the private database schema between macOS releases.

Photos automation needs permission for your terminal to control Photos.
The trash step also uses System Events and requires Accessibility access.
The selection check expects the English Photos interface.

## Try a file first

```sh
bin/photos-cleaner encode input.mov review.mov
```

This command has no Photos side effects. It refuses to overwrite an existing
output. Compare the original and the review file at full resolution, focusing
on motion, hair, foliage, low light and fine text. Listen for audio drift.

## What does a VMAF score mean?

**VMAF** stands for **Video Multi-Method Assessment Fusion**. Netflix
developed it to estimate how people would rate a video's picture quality.
It compares a processed video with the original, combining measurements
of detail and motion in a model trained on viewer ratings.
[Netflix's VMAF project](https://github.com/Netflix/vmaf) explains the method.

```text
original  -----+
               +-- compare aligned frames --> one score per frame --> mean
HEVC copy -----+                                                       |
                                                                       v
                                          below 96  -> reject the copy
                                        96 to 100  -> eligible for review
```

Higher scores generally mean better perceived quality. **96 is our
minimum mean score.** It does not mean that 96% of the original detail
survived. A video can pass with short stretches of visible damage.
In the 4K pilot, the mean was 98.61 but the lowest frame scored 93.60.

### Optional SDR sampling

By default, the encoder scores every frame. For a faster first pass, set
`PHOTOS_CLEANER_SAMPLE_SDR=1` when encoding or preparing a clip.

```sh
PHOTOS_CLEANER_SAMPLE_SDR=1 bin/photos-cleaner encode input.mov review.mov
```

```text
score frames 0, 5, 10, ...
         |
         +-- below 95 --------> reject
         +-- 95 through 97 ---> score all frames ---> require mean >= 96
         +-- above 97 --------> eligible for review
```

Clips shorter than five frames always get a full comparison. The report
records the decisive mean in `vmaf`, the interval in `vmaf_interval`, and
the number of scored frames in `vmaf_frames`. When the full pass decides,
`sampled_vmaf` also records the initial estimate.

Sampling can miss brief defects. Review motion and fine detail before
permanently deleting the original. Decoding, frame timing, audio and
metadata checks still run in full. A borderline clip takes two passes.

We run FFmpeg's default VMAF model at the source resolution. Netflix
trained [that model](https://github.com/Netflix/vmaf/blob/master/resource/doc/models_v0.md)
for viewing on a 1080p TV. A high score is a useful screening signal
for 4K footage, with visual review still important on a 4K display.
VMAF measures the picture only. Separate checks cover audio, GPS, capture
dates, frame timing and the item's position in Photos.

## Why these FFmpeg settings?

- **Codec** — `libx265` encodes HEVC. The `hvc1` tag identifies the
  QuickTime video track. Existing HEVC input is re-encoded too.
- **Quality** — `-crf 20` lets the bitrate vary with scene complexity.
  A lower constant rate factor (CRF) spends more bits on detail.
- **Speed** — `-preset medium` gives a repeatable starting point for CPU
  encoding. The pilot did not compare presets.
- **Orientation** — `-noautorotate` preserves the encoded dimensions so
  the original display transform can be reused.
- **Timing** — `-fps_mode passthrough -enc_time_base demux` keeps the
  source timing. The verifier checks every presentation timestamp.
- **Metadata** — `-map 0:v:0 -an -map_metadata -1` produces a temporary
  video track. Ruby copies audio, timed metadata and movie headers from
  the original into the final MOV.

### Four sample clips

```text
Source          Size reduction at CRF 18             Mean VMAF

H.264 1080p     ##################             45.2%    99.18
H.264 1080p     #############################  73.1%    96.18
HEVC  1080p     ##########################     64.1%    96.68
HEVC  4K        ####################           50.4%    98.61
```

CRF 18 is lossy. A separate lossless encode produced identical decoded
frames but grew from 17 MB to 171 MB. Savings depend on the source.

### Checking the choice on one 4K clip

```text
Same 284 frames at 60 fps          File size                     VMAF
Original   ##############################   31.56 MB              -
CRF 16     #####################            22.09 MB            99.23
CRF 18     ###############                  15.66 MB            98.61
CRF 20     ###########                      11.19 MB            97.56
```

After the pilot we reran the Ruby encoder on the same SDR clip, varying
only CRF. Moving from 16 to 18 saved another 6.43 MB at a cost of 0.62
VMAF points. Moving from 18 to 20 saved another 4.47 MB at a cost of 1.05
points. All three passed. We initially chose 18 because it halved the original size
while retaining a higher score than 20. This comparison covers one scene.

### How often did compression help?

```text
10 more 4K HEVC clips
  |
  +-- CRF 18 --> 1 smaller, passed quality checks
  |
  +-- 9 grew or stayed the same, retry from source at CRF 20
                |
                +-- 6 grew
                +-- 2 smaller, mean VMAF 89.53 and 94.48
                +-- 1 smaller, passed quality checks
```

The two accepted copies scored 99.49 and 99.88. Together they saved
11.69 MB across a 316.81 MB batch (3.69%). The other eight originals
stayed in place. The pilot's 50.4% saving was specific to that scene.

The Ruby workflow imported both copies into Photos. After moving the
two originals to Recently Deleted, we compared the full Library order
with the starting sequence. Only the two video IDs had changed. The
automated tests exercise real FFmpeg and simulate Photos mutations so
they can run without changing a personal library.

### Why start at CRF 20?

In a later run, seven clips failed the size check at CRF 18. Those first
attempts took about 25 minutes. Only one of the seven CRF 20 retries
passed every file check. Starting at 20 avoids a second encode for these
clips. It can also reject a clip that would have passed at CRF 18.

The CPU encoder uses six x265 pool workers and two frame threads.
VMAF uses six threads. macOS schedules the work, so these settings
don't impose a hard limit on CPU use.

### M1 Pro CPU benchmark

We compared Homebrew x265 4.4 with a separate 8-bit build from the same
release, compiled with Apple Clang and `-mcpu=apple-m1`. We kept FFmpeg,
CRF 20, resolution and worker settings fixed. The Homebrew build also
includes 10-bit and 12-bit support, so the results measure the builds
as a whole. We cannot isolate the effect of the compiler flag.

```text
Four 4K samples, 60 frames each       Encode time     Mean VMAF
Homebrew medium   #################    33.49 s          96.88
M1 medium         #############        26.99 s          96.88
Homebrew fast     #############        25.65 s          95.31
M1 fast           ##########           19.76 s          95.31
```

Each sample ran once per configuration in rotating order. The M1 build
matched every same-preset VMAF score to six decimals. Switching to fast
cost 0.70 to 3.44 points per sample. These short timings exclude decoding
the original into raw frames and calculating VMAF.

We then tested three complete clips on the M1 build. The following times
include encoding, remuxing and verification.

```text
                 Medium                  Fast             Decision
A          50.42 s    99.61        42.07 s    98.49       both pass
B          52.28 s    99.88        45.75 s    99.60       both pass
C          61.33 s    95.38        47.41 s    94.68       both fail
```

Fast reduced total elapsed time by 17.6% and lost 0.70 VMAF points on
average. The two passing files together were about 1.3% smaller on fast.
A clip near 96 could still cross the cutoff. Keep the full quality check.
The local queue switched to fast. The portable CLI defaults to medium.

To compare the presets on your own build, pass local SDR MOV files.
The script alternates preset order, prints JSON and removes trial copies.

```sh
bundle exec ruby script/preset_pilot.rb first.mov second.mov
```

### M1 Fast queue results

We switched the local queue to the M1 build and the fast preset at CRF 20
partway through the run. These figures cover only the 89 full encodes
that used both changes. They exclude probes and earlier medium encodes.

```text
89 full encodes
 |
 +--  9  no size reduction
 +-- 21  timing checks failed (19 duration, 2 track timing)
 +-- 46  mean VMAF below 96
 +-- 13  passed file checks
      |
      +--  5  failed Photos metadata checks
      +--  8  verified replacements
```

The 13 candidates ranged from 96.28 to 99.92 mean VMAF. Their combined
size fell from 539.16 MB to 364.30 MB. That gave a potential saving of
174.86 MB before import. Photos reported a different frame rate on four
copies and different longitude and time zone on one. We kept those five
originals and moved the failed imports to Recently Deleted.

**Eight verified replacements saved 117.13 MB** in the active Library.
We checked the full capture-date order after replacement. This figure
measures the file size difference. iCloud storage accounting may differ.

The queue used different source clips from the medium run. Use the paired
benchmark above for comparisons between presets. The next batch tests
clips previously rated low priority by the medium probe.

### Apple HEVC hardware experiment

A two-second sample scored 99.00 at 70% of the original video bitrate.
To check whether that result generalized, we ran five complete SDR clips
through Apple's VideoToolbox HEVC encoder on an M1 Pro. Each clip was
encoded twice from its original. These targets specify video bitrate.
Actual file sizes vary.

```text
Five full clips       Mean VMAF range        Passed at 96
     |
     +-- 70% target     75.85 to 90.70           0 / 5
     |
     +-- 90% target     85.16 to 94.86           0 / 5
```

All ten copies fell below the quality threshold. This small sample
supports keeping x265 for the Photos workflow. It tells us little about
other devices, scenes or bitrate targets. HDR was outside the test.

Run the experiment on local MOV files with an FFmpeg build that includes
`hevc_videotoolbox`. The script disables software fallback, uses the same
MOV writer and verification checks, and removes each temporary copy.
It prints one JSON result per attempt and never imports into Photos.

```sh
bundle exec ruby script/apple_pilot.rb first.mov second.mov
```

### What the checks measure

1. **Screen the source.** Accept a single H.264 or HEVC video stream in
   8-bit YUV 4:2:0 with explicit BT.709 color tags. Unknown color, HDR
   signals and Dolby Vision metadata stop the operation.
2. **Preserve metadata.** Direct FFmpeg remuxing changed Apple `mebx` track
   descriptions during testing. The MOV writer retains the original movie
   metadata and non-video samples, replaces the video sample table, adjusts
   decoder delay and rebuilds the chunk offsets.
3. **Compare the files.** Check all file tags, stream timing, display matrix,
   frame count, dimensions, color and SHA-256 of every non-video stream.
   Decode video and audio with FFmpeg configured to stop on errors.
4. **Compare the pictures.** Check every video presentation timestamp, align
   both decoded streams to a common time base, then run FFmpeg's `libvmaf`
   filter at source resolution with its default model. Require a score for
   each source frame, a mean of at least 96 and a smaller file.
5. **Compare the import.** Require the actual file inside Photos to match
   the verified output's SHA-256. Check the original filename, capture date,
   time zone, GPS, camera attributes, duration, frame rate, orientation and
   regular album memberships. Photos can round duration to milliseconds
   and report slightly different frame rates. We compare Photos durations
   to three decimal places and require a frame rate difference below
   0.0002 fps. The file checks still require exact frame timestamps and
   track durations. A fixed GMT label is allowed for a previously unnamed
   matching offset. Named time zones must match.

See [x265 rate control](https://x265.readthedocs.io/en/stable/cli.html#quality-rate-control-and-rate-distortion-options),
[x265 presets](https://x265.readthedocs.io/en/stable/presets.html) and the
[FFmpeg libvmaf filter](https://ffmpeg.org/ffmpeg-filters.html#libvmaf).
The diagrams follow examples in [ASCII Diagrams](https://asciidiagrams.github.io/).

## Dolby Vision 8.4 investigation

The normal CLI still accepts SDR only. This experiment used separate
local tools for iPhone Dolby Vision Profile 8.4. The repository includes
two read-only checks so others can evaluate their own exports.

```text
Original MOV                            Candidate MOV
     |                                        |
     +--- 10-bit HLG, BT.2020, HEVC ----------+
     +--- Dolby Vision config + ambient ------+
     +--- RPU bytes at every frame time ------+
     +--- Apple decoder attachments ----------+
     |                                        |
     +--- compare HLG pictures separately ----+
```

A Dolby Vision RPU (Reference Processing Unit) carries instructions
for rendering the picture. An HDR badge alone cannot establish that the
instructions survived. On our 47-frame test, FFmpeg 9.1 with x265 4.4
and `-dolbyvision 1` produced playable HLG but omitted the MOV `dvvC`
record and changed the RPU payloads. We rejected that output.

For a separate trial we used 10-bit x265 fast with 50,000 kbit/s VBV
maximum rate and a 50,000 kbit buffer. The earlier M1 build was 8-bit.
The experimental remux kept the new HEVC decoder configuration, restored
the original Dolby Vision, color and ambient records, and replaced each
RPU with the source bytes matched by presentation timestamp. It rebuilt
sample sizes and chunk offsets. Reusing scene metadata assumes the same
content, framing, color space and timing. This trial involved no edits,
resizing, tone mapping or frame-rate conversion.

### What passed

- On the first 47-frame clip the restored files scored 90.11 at CRF 20
  and 92.02 at CRF 18. CRF 16 grew larger. We kept the original.
- A different 103-frame 4K/24 clip at CRF 18 went from 20.58 to 8.56 MB
  (58.39% smaller). Its mean HDR VMAF was 97.14, with a minimum of 94.53.
  The imported file passed both checks below. Audio, timed metadata,
  capture time, albums and full Library position were verified before
  moving the original to Recently Deleted.
- A 484-frame batch clip at CRF 18 went from 90.63 to 41.04 MB. Its
  mean was 97.35 and the lowest frame scored 89.85. It passed the same
  import checks. Together the first two replacements saved 61.60 MB.
- Another CRF 18 clip scored 80.71 and was rejected. Every candidate
  needs its own size and quality checks.

### Dolby Vision results across the pilot and follow-up

```text
44 eligible 4K Dolby Vision 8.4 originals
 |
 +-- 18 kept     Output would have grown
 +-- 15 kept     Mean HDR VMAF below 94
 +-- 11 replaced after import checks
      |
      +--  5 scored at least 96       126.85 MB saved
      +--  6 scored 94 to below 96    290.74 MB saved
```

The 11 replacements went from 1,036.40 MB to 618.81 MB, a reduction
of 40.29% by file size. The nine follow-up replacements contributed
355.99 MB of the 417.59 MB total. These figures measure the active
Library. They do not measure billed iCloud storage. For the 59.94 fps
clip we used the high-frame-rate model
`hdr_vmaf_v1.1.8_hfr_1d5h_2160`.

### Why check frame rate with Apple tools too?

FFprobe reported identical frame timestamps for a 2,511-frame clip,
but AVFoundation reported 23.961 fps for the copy and 23.999 fps for
the original. Photos also detected the difference. We discarded that
import and kept the original during testing.

In the local trial, we expressed decoder delay using signed composition
offsets and a QuickTime `cslg` box, retaining the camera's edit list.
AVFoundation then matched the original. We verified identical compressed
video payloads and decoded pixel hashes before and after the timing fix,
then repeated the Apple playback, Dolby Vision and Photos checks.
We also verified the full Library order after each replacement.

### How to check two MOV files

```sh
bundle exec ruby script/check_dolby_vision.rb original.mov candidate.mov
swift script/check_apple_hdr.swift original.mov candidate.mov
```

The Ruby check expects a single 10-bit HLG video track, four-byte NAL
lengths, and one type-62 RPU per sample. It compares the profile, ambient
metadata, timing and SHA-256 of each RPU by timestamp. The macOS check
decodes both files, requires the ambient and Dolby Vision attachments
on every frame and compares the frame count and ordered metadata digest.
Neither check measures image quality or edits Photos.

### Quality measurement and limitations

We used [Netflix's HDR VMAF model](https://github.com/Netflix/vmaf/blob/3e3ccd9c690d70903e6427601882bce78efd785d/resource/doc/models_v1.md)
`hdr_vmaf_v1.1.8_1d5h_2160` for standard frame rates. A local build of
libvmaf at that revision added an HLG input option mapped to zimg 3.0.6
`ZIMG_TRANSFER_ARIB_B67`. Both inputs were limited-range BT.2020
non-constant-luminance 10-bit 4:2:0. The model's conversion used the
same PQ/ICtCp target for both. The self-comparison scored 100.

This experimental score measures the HLG base picture. It cannot certify
the final Dolby Vision rendering on a particular display. The pilot required a mean HDR VMAF of 96.
For the follow-up run we accepted a mean of at least 94, calculated
across all frames without rounding. A mean of 94 can include individual
frames below 94. We repeated the size, timing, metadata and Apple playback
checks on every retry. The SDR workflow still requires 96. The two
scores come from different models. The local encoder and modified scoring build are outside the CLI.
See [Apple's HDR metadata guidance](https://developer.apple.com/documentation/technotes/tn3145-hdr-video-metadata)
for the role of the ambient viewing environment.

### Reduced HDR review for the follow-up queue

The local queue uses `PhotosCleaner::HDRReview` with the full-clip HDR
scorer described above. It requires a smaller file, mean HDR VMAF of at
least 94, 10-bit HLG BT.2020 video and matching QuickTime camera and GPS
tags. Scoring still decodes both videos. The import workflow uses file
digests to identify the scored copy before moving the original.

The encoder still copies the audio and carries Dolby Vision metadata
forward. This review skips independent audio, timestamp, Dolby Vision
and Apple playback comparisons. A passing HLG score cannot confirm
those properties. The standard SDR workflow is unchanged.

### Benchmarking HDR decoding on Apple silicon

We timed the same pair of 164-frame 4K videos while the queue was active.
The original and compressed videos each decoded to 4,080,844,800 bytes of
planar 10-bit YUV. FFmpeg with `-hwaccel videotoolbox` produced byte-for-byte
identical pixels to software decoding for both files. In a separate
decode-only run, writing both files took 3.77 s with hardware and 5.67 s
with software.

```text
Full HDR review of the test pair, excluding encoding and Photos import

Software decode  -> two raw files -> HDR VMAF    21.13 s
VideoToolbox     -> two pipes     -> HDR VMAF    17.43 s
Software decode  -> two pipes     -> HDR VMAF    23.84 s
```

All 164 per-frame scores matched across the three paths, with a mean
of 95.349519. Blocking pipes let the scorer read both decoders directly,
avoiding 8.16 GB of temporary video writes. The hardware pipeline took
17.5% less time in this run. Queue load varied during testing, so repeat
the comparison on longer clips before extrapolating. This experiment
used VideoToolbox for decoding only and left x265 encoding unchanged.

### Streaming in the local HDR queue

The queue now uses `PhotosCleaner::HDRStream` to feed both videos to
the HLG-enabled VMAF build through blocking pipes. It selects the
standard or high-frame-rate model from the original video. A decoder
or scorer failure or an incomplete frame count triggers one retry with
software decoding. A valid score below 94 fails the review immediately.

On the 164-frame test pair, both the hardware path and a forced software
fallback reproduced the file-based mean of 95.349519. Encoding remains
x265 fast at CRF 18. The public SDR CLI does not require the HDR build.

### Check People associations on two existing videos

```sh
bundle exec ruby script/check_people.rb "$original_uuid" "$copy_uuid"
```

This read-only check compares the People identifiers and whether each
person has a name. It includes unnamed people and prints only a count
on success. It stops for missing analysis, unassigned faces, key faces,
manual or hidden faces, and merged people. Repeated detections of the
same identity count once. This checks associations, not face locations
or recognition accuracy.

In the import trial, iCloud finished syncing while the copy still had
no face analysis. Keep the original until the copy passes this check
and the media, metadata, album and Library position checks. The standard
CLI continues to skip videos containing people.

### Results for HDR videos containing people

A separate local run allowed Photos to recognize people asynchronously.
This can lose People associations. The four videos used as key faces
stayed untouched. The other 84 videos had these outcomes.

```text
84 videos considered
 |
 +-- 38 kept       Mean HDR VMAF below 94
 +-- 23 kept       No space saving
 +--  3 kept       Timing differences during remuxing
 +-- 20 replaced   2,093.83 MB -> 1,409.15 MB
```

The 20 replacements saved 684.69 MB (32.70% of the replaced files).
This run spanned the switch to streaming. These are active Library
file sizes. The total excludes temporary review files and does not
measure iCloud storage.

The order check uses completed journal entries so it can still compare
the active timeline after Recently Deleted is emptied. Reload the
completed journal before removing a temporary review file. Confirm
that its digest matches the imported copy and that they are distinct
files.

## Work with one Photos video

```sh
bin/photos-cleaner list
bin/photos-cleaner sync
```

`list` shows visible videos in descending size order. It includes videos that
will fail the stricter checks in `prepare`. Pick one UUID. Use that same
**original UUID** for each step.

### Estimate whether a full encode is worthwhile

```sh
clip='replace-with-the-original-uuid'
bin/photos-cleaner probe "$clip"
```

```text
4K HEVC at 60 fps       Middle second       Three 512 x 512 crops
+----------------+                          +-----+-----+-----+
|  [A]           |       60 frames          |  A  |  B  |  C  |
|      [B]       |  --------------------->  +-----+-----+-----+
|          [C]   |                                   |
+----------------+                          x265 medium CRF 20
                                                     |
                                       estimate full-frame bitrate
                                                     |
                                         divide by source bitrate
```

The optional probe reads the original and writes no movie or job record.
It encodes three patches at their original resolution. The result estimates
how large the video track might be relative to its current size.

- **low** means the estimate is at least 1.5 times the source bitrate.
  Try other videos first.
- **normal** means a full encode may be worth trying. The probe does
  not predict VMAF.
- **unknown** means the sample is unsupported or incomplete. The probe
  covers SDR HEVC at 3840 × 2160 or 2160 × 3840, exactly 60 fps, with
  at least one second of footage and a known video bitrate.

We chose the 1.5 threshold after examining the ten clips above. A cutoff
of 1.0 would have rejected a successful clip with an estimate of 1.17.
The probe took about 22 seconds for all ten and flagged five of the six
that grew at CRF 20. Both successful clips stayed in consideration.
A scene change or a patch of unusual detail can mislead the estimate.
This small test used the same clips to choose and evaluate the threshold.

### Prepare a review copy

`prepare` runs independently of the probe result. It always checks the
actual output size and checks quality for smaller files.

```sh
bin/photos-cleaner prepare "$clip"
```

Both commands start at CRF 20. To favor detail, choose CRF 18 explicitly
before preparing a file. Always start from the original.

```sh
bin/photos-cleaner prepare "$clip" --crf 18
bin/photos-cleaner encode input.mov review.mov --crf 18
```

CRF 20 can lose more detail. The same size, metadata and mean VMAF checks
apply at both settings. The report records which CRF was used.

Review the local MOV at the printed path. Only proceed if it looks and sounds
right. Import adds one new Photos item, restores its regular albums, and
runs the verification. You can run verification again independently.

```sh
bin/photos-cleaner import "$clip"
bin/photos-cleaner verify "$clip"
```

### How Library position is checked

```text
 capture order       position 41    position 42    position 43    position 44

 before                  A            source           B
 after import            A            source          copy           B
 simulated removal       A             copy            B
 after removal           A             copy            B
```

The check uses all visible photos and videos in capture-date order. It
compares the position, total count and both neighboring IDs, first ignoring
the new item, then ignoring the original. It repeats the check after removal.
A tied timestamp with a third item or a changed neighbor stops the workflow.
Photos assigns a new ID and import date. Recently Added and manual album
order can change. Recognition and other derived data may be regenerated.

### Move the original to Recently Deleted

This step changes the library. Keep Photos in front and avoid interacting
with it while the command runs. It checks the original and replacement again,
opens a temporary album containing just the original, checks the selected
ID, and sends Command-Delete. Review any macOS prompt before accepting.

```sh
bin/photos-cleaner trash "$clip" --move-original-to-recently-deleted
bin/photos-cleaner sync
```

The check and the UI action are separate. Changing the selection in between
can affect the wrong item. The script waits up to 30 seconds for the deletion
to appear locally. The sync command reports local iCloud queue counts and
last sync time. A local verification does not guarantee iCloud completion.

## Limits and recovery

- Start with ordinary, unedited SDR MOV files. The Library workflow skips
  favorites, hidden items, detected faces or people, custom captions,
  keywords, titles, accessibility descriptions, files named with
  `compress` and videos tagged with the x265 encoder. It compares both
  Photos IDs and file hashes with local job records. A re-import can
  change an ID while preserving the bytes. Missing records or stripped
  tags can still hide a previous encode.
- The writer handles a single media payload, 32-bit chunk offsets, and a
  simple video edit list. Fragmented files, large extended boxes and
  complex edits can fail. The encoder never modifies the source file.
- Review files and private job records live under
  `~/Library/Application Support/photos_cleaner/<UUID>/`. Keep the job
  records private. Remove a review MOV when you no longer need it.
- Photos and the local job record cannot commit together. If import is
  interrupted, inspect Photos for the new copy before retrying. An
  `importing` job blocks another import. A failed verification can leave
  both items in Photos. Check the reported mismatch and rerun `verify`.
- If verification reports `Photos metadata changed (zone)`, Photos may
  have assigned a fixed UTC offset in place of the original named zone.
  Select only the imported copy. In **Image → Adjust Date and Time**,
  check the nearest city, time zone and capture time against the original.
  In our test, confirming the correct city with **Adjust** restored the
  named zone while keeping the time unchanged. Run `verify` again with
  the original UUID. Keep the original if verification still fails.
- After an interrupted trash step, check Recently Deleted and the temporary
  album before running `verify`. If a final check fails, recover the original
  in Photos while it remains available. No permanent deletion is scripted.
