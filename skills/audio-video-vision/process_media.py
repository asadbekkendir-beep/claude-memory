#!/usr/bin/env python3
"""Turn a local video/audio file into text + still frames Claude can read.

Usage:
    python3 process_media.py <file> [options]

Outputs (default):
    /tmp/media_out/<name>/transcript.txt   – speech with [mm:ss → mm:ss] timecodes
    /tmp/media_out/<name>/transcript.srt   – same as subtitles
    /tmp/media_out/<name>/summary.json     – machine-readable summary of everything
    /tmp/frames/<name>/f_<mm-ss.s>.jpg     – key frames (video only)
    /tmp/frames/<name>/sheet_XX.jpg        – contact sheets (grids of frames in time order)

Requires: ffmpeg (+ ffprobe, optional) on PATH; Python package `faster-whisper`
(falls back to `openai-whisper` if that is what is installed).
"""
from __future__ import annotations

import argparse
import json
import os
import re
import shutil
import subprocess
import sys
from pathlib import Path

AUDIO_EXT = {".mp3", ".wav", ".m4a", ".aac", ".flac", ".ogg", ".opus", ".wma", ".amr"}


def run(cmd: list[str], check: bool = True) -> subprocess.CompletedProcess:
    return subprocess.run(cmd, capture_output=True, text=True, check=check)


def need(tool: str) -> str:
    path = shutil.which(tool)
    if not path:
        sys.exit(f"ERROR: `{tool}` not found on PATH. Install ffmpeg first (see SKILL.md).")
    return path


def probe(path: Path) -> dict:
    """Duration and which streams exist. Uses ffprobe, falls back to parsing ffmpeg -i."""
    info = {"duration": 0.0, "has_video": False, "has_audio": False}
    if shutil.which("ffprobe"):
        r = run(["ffprobe", "-v", "error", "-show_entries",
                 "format=duration:stream=codec_type,disposition",
                 "-of", "json", str(path)], check=False)
        if r.returncode == 0:
            data = json.loads(r.stdout or "{}")
            info["duration"] = float(data.get("format", {}).get("duration") or 0)
            for s in data.get("streams", []):
                if s.get("codec_type") == "audio":
                    info["has_audio"] = True
                # cover art in mp3/m4a shows up as a video stream with attached_pic=1
                if s.get("codec_type") == "video" and not s.get("disposition", {}).get("attached_pic"):
                    info["has_video"] = True
            return info
    r = run(["ffmpeg", "-hide_banner", "-i", str(path)], check=False)
    m = re.search(r"Duration: (\d+):(\d+):([\d.]+)", r.stderr)
    if m:
        h, mi, s = m.groups()
        info["duration"] = int(h) * 3600 + int(mi) * 60 + float(s)
    info["has_audio"] = "Audio:" in r.stderr
    info["has_video"] = "Video:" in r.stderr and "attached pic" not in r.stderr
    return info


def ts(sec: float) -> str:
    sec = max(0.0, sec)
    h, rem = divmod(int(sec), 3600)
    m, s = divmod(rem, 60)
    return f"{h:d}:{m:02d}:{s:02d}" if h else f"{m:02d}:{s:02d}"


def srt_ts(sec: float) -> str:
    ms = int(round(sec * 1000))
    h, ms = divmod(ms, 3_600_000)
    m, ms = divmod(ms, 60_000)
    s, ms = divmod(ms, 1000)
    return f"{h:02d}:{m:02d}:{s:02d},{ms:03d}"


# ---------------------------------------------------------------- audio / speech

def extract_audio(src: Path, dst: Path) -> None:
    run(["ffmpeg", "-v", "error", "-y", "-i", str(src), "-vn", "-ac", "1", "-ar", "16000",
         "-c:a", "pcm_s16le", str(dst)])


def load_wav(wav: Path):
    """16 kHz mono 16-bit WAV → float32 numpy array in [-1, 1]."""
    import wave
    import numpy as np
    with wave.open(str(wav), "rb") as w:
        data = w.readframes(w.getnframes())
    return np.frombuffer(data, dtype=np.int16).astype(np.float32) / 32768.0


def transcribe(wav: Path, model_name: str, language: str | None) -> tuple[list[dict], str]:
    """Returns (segments, detected_language). Each segment: start, end, text."""
    try:
        from faster_whisper import WhisperModel  # type: ignore
        model = WhisperModel(model_name, device="auto", compute_type="int8")
        # Feed raw samples instead of a path: avoids faster-whisper's PyAV decoder,
        # which breaks on some PyAV versions. The WAV is already 16 kHz mono s16.
        segs, info = model.transcribe(load_wav(wav), language=language, vad_filter=True, beam_size=5)
        out = [{"start": s.start, "end": s.end, "text": s.text.strip()} for s in segs]
        return out, info.language
    except ImportError:
        pass
    try:
        import whisper  # type: ignore
    except ImportError:
        raise RuntimeError("No Whisper installed. Run: pip install faster-whisper")
    model = whisper.load_model(model_name)
    res = model.transcribe(str(wav), language=language)
    out = [{"start": s["start"], "end": s["end"], "text": s["text"].strip()} for s in res["segments"]]
    return out, res.get("language", "?")


def write_transcripts(segments: list[dict], out_dir: Path) -> tuple[Path, Path]:
    txt, srt = out_dir / "transcript.txt", out_dir / "transcript.srt"
    with txt.open("w", encoding="utf-8") as f:
        for s in segments:
            f.write(f"[{ts(s['start'])} → {ts(s['end'])}] {s['text']}\n")
    with srt.open("w", encoding="utf-8") as f:
        for i, s in enumerate(segments, 1):
            f.write(f"{i}\n{srt_ts(s['start'])} --> {srt_ts(s['end'])}\n{s['text']}\n\n")
    return txt, srt


# ---------------------------------------------------------------- frames

def frame_name(t: float) -> str:
    m, s = divmod(t, 60)
    return f"f_{int(m):02d}-{s:04.1f}.jpg"


def frames_by_interval(src: Path, out: Path, interval: float, width: int) -> list[float]:
    tmp = out / "_int"
    tmp.mkdir()
    run(["ffmpeg", "-v", "error", "-y", "-i", str(src),
         "-vf", f"fps=1/{interval},scale='min({width},iw)':-2", "-q:v", "3",
         str(tmp / "%05d.jpg")])
    times = []
    for i, p in enumerate(sorted(tmp.glob("*.jpg"))):
        t = i * interval  # fps filter emits the frame at the start of each interval
        p.rename(out / frame_name(t))
        times.append(t)
    tmp.rmdir()
    return times


def frames_by_scene(src: Path, out: Path, threshold: float, width: int) -> list[float]:
    tmp = out / "_scn"
    tmp.mkdir()
    r = run(["ffmpeg", "-hide_banner", "-y", "-i", str(src),
             "-vf", f"select='gt(scene,{threshold})',showinfo,scale='min({width},iw)':-2",
             "-fps_mode", "vfr", "-q:v", "3", str(tmp / "%05d.jpg")], check=False)
    stamps = [float(x) for x in re.findall(r"pts_time:([\d.]+)", r.stderr)]
    times = []
    for p, t in zip(sorted(tmp.glob("*.jpg")), stamps):
        dst = out / frame_name(t)
        if dst.exists():
            p.unlink()
        else:
            p.rename(dst)
            times.append(t)
    for p in tmp.glob("*"):
        p.unlink()
    tmp.rmdir()
    return times


def thin_out(out: Path, max_frames: int) -> None:
    """Keep at most max_frames, evenly spread over the file."""
    frames = sorted(out.glob("f_*.jpg"))
    if len(frames) <= max_frames:
        return
    step = len(frames) / max_frames
    keep = {frames[int(i * step)] for i in range(max_frames)}
    for p in frames:
        if p not in keep:
            p.unlink()


def contact_sheets(out: Path) -> list[Path]:
    """Grid images so many frames can be viewed in a few reads.
    Landscape video: 4x3 tiles of 480x270. Portrait (Reels/Shorts): 6x2 tiles of 270x480."""
    frames = sorted(out.glob("f_*.jpg"))
    sheets: list[Path] = []
    if not frames:
        return sheets
    tw, th = 480, 270
    if shutil.which("ffprobe"):
        r = run(["ffprobe", "-v", "error", "-show_entries", "stream=width,height",
                 "-of", "csv=p=0", str(frames[0])], check=False)
        try:
            w, h = (int(x) for x in r.stdout.strip().split(",")[:2])
            if h > w:
                tw, th = 270, 480
        except ValueError:
            pass
    cols, rows = (4, 3) if tw > th else (6, 2)
    per_sheet = cols * rows
    for n, start in enumerate(range(0, len(frames), per_sheet), 1):
        chunk = frames[start:start + per_sheet]
        lst = out / "_list.txt"
        lst.write_text("".join(f"file '{p.as_posix()}'\nduration 1\n" for p in chunk))
        sheet = out / f"sheet_{n:02d}.jpg"
        # tiles run left→right, top→bottom in time order; frame names hold the timestamps
        r = run(["ffmpeg", "-v", "error", "-y", "-f", "concat", "-safe", "0", "-i", str(lst),
                 "-vf", f"scale={tw}:{th}:force_original_aspect_ratio=decrease,"
                        f"pad={tw}:{th}:(ow-iw)/2:(oh-ih)/2,tile={cols}x{rows}:padding=4",
                 "-frames:v", "1", "-q:v", "3", str(sheet)], check=False)
        lst.unlink()
        if r.returncode == 0 and sheet.exists():
            sheets.append(sheet)
    return sheets


# ---------------------------------------------------------------- main

def main() -> None:
    ap = argparse.ArgumentParser(description="Transcribe speech and extract key frames from a media file.")
    ap.add_argument("file", help="path to video or audio file")
    ap.add_argument("--frames-dir", default="/tmp/frames", help="base folder for frames (default /tmp/frames)")
    ap.add_argument("--out-dir", default="/tmp/media_out", help="base folder for transcripts")
    ap.add_argument("--mode", choices=["interval", "scene", "both"], default="both",
                    help="how to pick frames (default: both = every N s + on scene changes)")
    ap.add_argument("--interval", type=float, default=4.0, help="seconds between frames (default 4)")
    ap.add_argument("--scene", type=float, default=0.3, help="scene-change threshold 0..1 (default 0.3)")
    ap.add_argument("--max-frames", type=int, default=60, help="cap on number of frames (default 60)")
    ap.add_argument("--width", type=int, default=1280, help="max frame width in px (default 1280)")
    ap.add_argument("--model", default=os.environ.get("WHISPER_MODEL", "small"),
                    help="whisper model: tiny/base/small/medium/large-v3 (default small)")
    ap.add_argument("--language", default=None, help="speech language code, e.g. ru, en (default: auto)")
    ap.add_argument("--no-audio", action="store_true", help="skip transcription")
    ap.add_argument("--no-frames", action="store_true", help="skip frame extraction")
    args = ap.parse_args()

    need("ffmpeg")
    src = Path(args.file).expanduser().resolve()
    if not src.is_file():
        sys.exit(f"ERROR: file not found: {src}")

    name = re.sub(r"[^\w.-]+", "_", src.stem)[:60] or "media"
    out_dir = Path(args.out_dir) / name
    out_dir.mkdir(parents=True, exist_ok=True)
    info = probe(src)
    if src.suffix.lower() in AUDIO_EXT:
        info["has_video"] = False

    summary: dict = {"file": str(src), "duration": round(info["duration"], 2),
                     "duration_hms": ts(info["duration"]),
                     "has_audio": info["has_audio"], "has_video": info["has_video"]}

    # speech
    if info["has_audio"] and not args.no_audio:
        wav = out_dir / "audio_16k.wav"
        print(f"[1/2] extracting audio → {wav}", file=sys.stderr)
        extract_audio(src, wav)
        print(f"[1/2] transcribing with whisper '{args.model}' (first run downloads the model)…", file=sys.stderr)
        try:
            segs, lang = transcribe(wav, args.model, args.language)
            txt, srt = write_transcripts(segs, out_dir)
            summary.update(transcript=str(txt), srt=str(srt), language=lang, segments=len(segs),
                           speech_chars=sum(len(s["text"]) for s in segs))
        except Exception as e:  # keep going so frames are still produced
            summary["transcript_error"] = f"{type(e).__name__}: {e}"
            print(f"WARNING: transcription failed: {e}", file=sys.stderr)
        finally:
            wav.unlink(missing_ok=True)
    elif not info["has_audio"]:
        summary["transcript_error"] = "no audio track"

    # frames
    if info["has_video"] and not args.no_frames:
        fdir = Path(args.frames_dir) / name
        if fdir.exists():
            shutil.rmtree(fdir)
        fdir.mkdir(parents=True)
        interval = args.interval
        if info["duration"] and info["duration"] / interval > args.max_frames:
            interval = info["duration"] / args.max_frames  # long file: widen the step
        print(f"[2/2] extracting frames ({args.mode}, every {interval:.1f}s) → {fdir}", file=sys.stderr)
        if args.mode in ("interval", "both"):
            frames_by_interval(src, fdir, interval, args.width)
        if args.mode in ("scene", "both"):
            frames_by_scene(src, fdir, args.scene, args.width)
        thin_out(fdir, args.max_frames)
        frames = sorted(fdir.glob("f_*.jpg"))
        sheets = contact_sheets(fdir)
        summary.update(frames_dir=str(fdir), frames=len(frames),
                       frame_files=[str(p) for p in frames], sheets=[str(p) for p in sheets])

    (out_dir / "summary.json").write_text(json.dumps(summary, ensure_ascii=False, indent=2), encoding="utf-8")
    summary["summary_file"] = str(out_dir / "summary.json")
    printable = {k: v for k, v in summary.items() if k != "frame_files"}
    print(json.dumps(printable, ensure_ascii=False, indent=2))


if __name__ == "__main__":
    main()
