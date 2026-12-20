"""Align offline audio to the first frame showing the DEBUG playback marker."""

import json
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory


def main():
    video, audio, anchor, output = sys.argv[1:]
    if not Path(anchor).is_file():
        sys.exit("No AudioAnchor.txt: playback did not report a moving tick.")
    epoch, elapsed = map(float, Path(anchor).read_text().splitlines())

    # Give raw pixels a monotonic clock; only their frame order matters here.
    pixels = subprocess.check_output([
        "ffmpeg", "-v", "error", "-i", video,
        "-vf", "settb=1/60,setpts=N/(60*TB),crop=4:4:4:4,scale=1:1,format=rgb24",
        "-an", "-fps_mode", "passthrough", "-enc_time_base", "1:60", "-f", "rawvideo", "-",
    ])
    # A launch snapshot can briefly show an old green marker. Prefer the
    # transition from fresh magenta; if it was not recorded, use the final green run.
    frame = None
    green_start = None
    saw_magenta = False
    for index, (r, g, b) in enumerate(zip(pixels[::3], pixels[1::3], pixels[2::3])):
        if r < 80 and g > 175 and b < 80:
            if green_start is None:
                green_start = index
            if saw_magenta:
                frame = green_start
                break
        else:
            green_start = None
            saw_magenta |= r > 175 and g < 80 and b > 175
    if frame is None:
        frame = green_start
    if frame is None or frame == 0:
        sys.exit("No marker transition captured; the recorder needs footage before playback begins.")

    frames = json.loads(subprocess.check_output([
        "ffprobe", "-v", "error", "-select_streams", "v:0", "-show_frames",
        "-show_entries", "frame=best_effort_timestamp_time", "-of", "json", video,
    ]))["frames"]
    pts = frames[frame]["best_effort_timestamp_time"]
    print(f"Playback marker: frame {frame}, video PTS {pts}s, elapsed {elapsed:.4f}s (wall anchor {epoch:.3f})")

    duration = subprocess.check_output([
        "ffprobe", "-v", "error", "-show_entries", "format=duration", "-of", "csv=p=0", audio,
    ], text=True).strip()
    # Keep the real PTS deltas. CFR samples them without interpolating; clone the
    # first frame back to time zero and the last frame through the end of the WAV.
    filters = (
        f"trim=start_frame={frame},setpts=PTS-STARTPTS,crop=iw:ih-24:0:24,fps=60,"
        f"tpad=start_mode=clone:start_duration={elapsed}:stop_mode=clone:stop=-1,"
        f"trim=duration={duration}"
    )
    command = [
        "ffmpeg", "-v", "error", "-y", "-i", video, "-i", audio,
        "-map", "0:v:0", "-map", "1:a:0", "-vf", filters, "-pix_fmt", "yuv420p",
        "-c:a", "aac", "-b:a", "192k", "-t", duration, "-movflags", "+faststart",
    ]
    encoders = subprocess.check_output(["ffmpeg", "-hide_banner", "-encoders"], text=True)
    with TemporaryDirectory(dir=Path(output).parent) as directory:
        temporary = Path(directory) / "mux.mp4"
        if "h264_videotoolbox" in encoders:
            result = subprocess.run(command + ["-c:v", "h264_videotoolbox", "-b:v", "12M", str(temporary)])
            if result.returncode == 0:
                temporary.replace(output)
                return
            print("VideoToolbox encoding failed; retrying with libx264.", file=sys.stderr)
        subprocess.run(command + ["-c:v", "libx264", "-preset", "fast", "-crf", "18", str(temporary)], check=True)
        temporary.replace(output)


if __name__ == "__main__":
    main()
