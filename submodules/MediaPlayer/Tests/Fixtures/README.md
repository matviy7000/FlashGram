# Offline audio regression fixtures

These are generated tones, not recordings of a person. `generate.py` creates 1.237 seconds of
48 kHz stereo PCM with separate start/middle/tail frequency markers, a non-packet-aligned end,
and short fades. The same content is encoded as Ogg Opus, AAC in M4A, and AAC with a tiny H.264
square video (round-video container). No Whisper model or network is required by these tests.

`offline-fixtures.json` records asset hashes, streams, and the CLI decoder's 16 kHz counts.
`python generate.py --check` checks the assets using FFmpeg on PATH. Regeneration is explicit:
`python generate.py`. Decoder/encoder upgrades may require reviewing and regenerating the manifest.

The CLI check is **not** evidence that the iOS adapter works. Run the real tests on macOS/Xcode:
`Make.py test ... --target //submodules/MediaPlayer:UniversalMediaPlayerTests`.
They check the strict sequential decoder/resampler, EOF, cancellation, signal markers, and the
existing raw/sample-buffer playback entry points. They do not exercise an audio device or Whisper inference.
