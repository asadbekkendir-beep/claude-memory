---
name: audio-video-vision
description: >-
  See and hear local media files: transcribe speech with timecodes (local Whisper)
  and pull key frames from video, then read both. Use whenever the user asks to
  watch, listen to, analyse, summarise, transcribe or review a video, audio file,
  voice message, podcast, Reel/Short/TikTok or screen recording — e.g. «посмотри
  видео», «послушай аудио», «разбери запись экрана», «что в этом ролике»,
  «расшифруй голосовое», «сделай субтитры», "watch this video", "what's said in
  this recording". Works on .mp4 .mov .mkv .webm .avi .mp3 .wav .m4a .ogg .opus
  and similar. Not for editing, cutting or converting media.
---

# Audio & Video Vision

You cannot play media directly. `process_media.py` (next to this file) turns a
file into things you *can* read: a timecoded transcript and JPEG frames.

## Workflow — do this every time

1. **Find the file.** Use the path the user gave. Files attached in chat are
   usually under `~/.claude/uploads/…`; if unsure, `ls -t` that folder or ask.

2. **Run the script** (Bash, allow up to 10 min for long files):
   ```bash
   python3 ~/.claude/skills/audio-video-vision/process_media.py "<file>"
   ```
   If the skill lives in a project instead, the script is at
   `.claude/skills/audio-video-vision/process_media.py`. On Windows use `python`
   instead of `python3` (frames then go to `C:\tmp\frames\<name>\`).
   It prints a JSON summary: duration, `transcript`, `language`, `frames_dir`,
   `frames`, `sheets`, and `transcript_error` if speech failed.

3. **Read the transcript** — `Read` the `transcript` path. Each line is
   `[mm:ss → mm:ss] text`. No audio / error → say so and continue with frames.

4. **Look at the frames** with the `Read` tool (it shows images):
   - First read the `sheets` (`sheet_XX.jpg`) — grids of frames in time order
     (left→right, top→bottom). Two or three reads cover the whole video.
   - Then open single frames `f_MM-SS.S.jpg` (name = timestamp) where detail
     matters: small text, code, UI on screen recordings, faces, charts.
   - Don't read all 60 frames one by one unless the user wants frame-level detail.

5. **Answer** by combining both: tie what is said to what is shown using the
   timecodes (e.g. "at 00:12 the narrator says X while the screen shows Y").
   Quote speech accurately; mark anything you only infer from images.
   Whisper can mishear names and jargon — fix obvious ones from what's on screen.

## Options (pick by task)

| Need | Flag |
|---|---|
| Screen recording / tutorial (lots of on-screen text) | `--interval 2 --max-frames 90` |
| Long video (>10 min), overview only | `--interval 15` (auto-widens to stay ≤ `--max-frames`) |
| Only hard cuts / slide changes | `--mode scene --scene 0.3` (lower = more sensitive) |
| Audio only / skip frames | `--no-frames` |
| Visuals only / skip speech | `--no-audio` |
| Better accuracy (slower) | `--model medium` or `--model large-v3` |
| Faster, rougher | `--model base` or `--model tiny` |
| Known language | `--language ru` / `en` … (default: auto-detect) |
| Sharper frames for reading text | `--width 1920` |

Defaults: frames every 4 s **plus** scene changes, max 60 frames, width ≤ 1280 px,
Whisper `small`, output in `/tmp/frames/<name>/` and `/tmp/media_out/<name>/`
(`transcript.txt`, `transcript.srt`, `summary.json`). Re-running on the same file
replaces its old frames.

## If something fails

- `ffmpeg not found` → install ffmpeg (Ubuntu/Debian: `sudo apt install ffmpeg`;
  macOS: `brew install ffmpeg`; Windows: `winget install Gyan.FFmpeg`).
- `No Whisper installed` → `pip install faster-whisper`.
- First run downloads the Whisper model (~460 MB for `small`) from huggingface.co;
  a network/proxy error there means that host is blocked — tell the user.
- Transcript empty but there is speech → retry with `--language <code>` or a
  bigger `--model`.
- Very long file and slow CPU → use `--model base`, and tell the user it may take
  a few minutes.
