# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright 2026 Adrian Ferguson
"""Render and check a timed guest terminal take."""

from array import array
from collections import deque
from functools import lru_cache
from pathlib import Path
import json
import math
import re
import subprocess
import sys
from typing import NamedTuple
import wave

from PIL import Image, ImageChops, ImageDraw, ImageFont


def receipt(name):
    return rf'Request ID: (?P<{name}>[1-9][0-9]*)'


def event_line(kind, request, reason, label):
    return rf'\+[0-9]+ ms  {kind} {request} {reason}  {label}'


SAY_COMMAND = r'echo "[^"\n]+" > /dev/speech/say'
ALERT_COMMAND = r'echo "[^"\n]+" > /dev/speech/alert'
QUEUE_EMPTY = event_line(3, 0, 0, "queue empty")
SCENES = (
    ("opening", 10, "The speech service starts and speaks on the guest.",
     (SAY_COMMAND, receipt("speech"), event_line(1, r"(?P=speech)", 0, "speech started"),
      event_line(2, r"(?P=speech)", 1, "speech finished"), QUEUE_EMPTY), 2),
    ("interrupt", 12, "An urgent alert interrupts routine speech.",
     (SAY_COMMAND, receipt("routine"), event_line(1, r"(?P=routine)", 0, "routine started"),
      ALERT_COMMAND, receipt("alert"), event_line(2, r"(?P=routine)", 2, "routine stopped"),
      event_line(1, r"(?P=alert)", 0, "alert started"),
      event_line(2, r"(?P=alert)", 1, "alert finished"), QUEUE_EMPTY), 2),
    ("saved", 9, "The saved alert plays with the speech engine stopped.",
     (event_line(4, 0, 0, "engine stopped"), ALERT_COMMAND, receipt("alert"),
      event_line(1, r"(?P=alert)", 0, "saved alert started"),
      event_line(2, r"(?P=alert)", 1, "saved alert finished"), QUEUE_EMPTY), 3),
)
CARD = (7, "Results from the saved speech service tests.")
LIVE = sum(scene[1] for scene in SCENES)
TOTAL = LIVE + CARD[0]
SIZE = (1280, 720)
FPS = 12
COLUMNS = 88
ROWS = 22
STRIP = (34, 565, 1247, 650)
PROMPT = "QNX# "
BANNED = re.compile(r"\b(?:ai|qemu|qvm|tesseract|ffmpeg|python3|ffprobe|"
                    r"asciinema|sshpass|pulseaudio|l[1-9]-sol-[a-z])\b", re.I)
ROOT = Path(__file__).resolve().parents[1]
ROWS_OF_RESULTS = (
    ("Alerts cut in at the next sound block", "1,000 of 1,000", "t7-after.txt",
     "PASS next block starts the cached alert in 1000 of 1000 attempts"),
    ("Accepted alerts with an end event", "2,100 of 2,100", "t8-after.txt",
     "2100 accepted alert IDs accounted for"),
    ("Speech engine restarts in the load test", "100", "t8-after.txt",
     "100 restarts, no hang"),
)


def media(command, *args, **kwargs):
    return subprocess.run([command, "-v", "error", *map(str, args)],
                          check=True, timeout=120, **kwargs).stdout


def read_events(path):
    events = [json.loads(line) for line in path.read_text(encoding="utf-8").splitlines()]
    last = 0
    for second, data in events:
        if not math.isfinite(second) or not last <= second < LIVE:
            raise ValueError("Terminal recording is out of order or outside the live scenes")
        if BANNED.search(data):
            raise ValueError("Blocked word in terminal recording")
        last = second
    if not events or events[0] != [0, PROMPT]:
        raise ValueError("Missing the first guest prompt")
    return events


def data_start(path):
    with path.open("rb") as source:
        header = source.read(12)
        if header[:4] != b"RIFF" or header[8:] != b"WAVE":
            raise ValueError("Expected a device WAV file")
        while len(chunk := source.read(8)) == 8:
            if chunk[:4] == b"data":
                return source.tell()
            size = int.from_bytes(chunk[4:], "little")
            source.seek(size + size % 2, 1)
    raise ValueError("Device WAV has no sound data")


def pcm_samples(raw):
    samples = array("h")
    samples.frombytes(raw)
    if sys.byteorder != "little":
        samples.byteswap()
    return samples


def sound_onset(raw, channels):
    samples = pcm_samples(raw)
    return next((index // channels for index, sample in enumerate(samples)
                 if abs(sample) >= 512), None)


class Cut(NamedTuple):
    visible_at: float
    stop_frame: int
    alert_frame: int


def scene_proof(events, cursor, scene):
    name, seconds, _, patterns, cue = scene
    lines = [(moment, line.strip()) for moment, chunk in events
             if cursor <= moment < cursor + seconds for line in chunk.splitlines()]
    hits = [(moment, line) for moment, line in lines
            if line.startswith(('echo "', "Request ID:", "+"))]
    proof = re.fullmatch("\n".join(patterns), "\n".join(line for _, line in hits))
    if proof is None:
        raise ValueError(f"Missing or unordered {name} proof in the terminal")
    elapsed = [int(line[1:].split(" ", 1)[0]) for _, line in hits if line.startswith("+")]
    if elapsed != sorted(elapsed) or elapsed[-1] >= seconds * 1000:
        raise ValueError(f"Invalid {name} event times")
    if name == "opening":
        commands = [line for _, line in lines if line.endswith("uname -a")]
        if len(commands) != 1 or not any(line.startswith("QNX ") for _, line in lines):
            raise ValueError("Missing the opening guest identity")
    return hits[cue][0], hits, elapsed


def validate_take(take):
    events = read_events(take / "terminal.jsonl")
    bare = [chunk for _, chunk in events if chunk.endswith("\n") and not chunk.endswith("\r\n")]
    if bare:
        # A line feed without a carriage return starts the next line where the last one ended.
        raise ValueError(f"Guest terminal sent {len(bare)} lines without a carriage return")
    limits = json.loads((take / "audio-offsets.json").read_text(encoding="utf-8"))
    if len(limits) != 4 or limits != sorted(limits) or any(type(n) is not int for n in limits):
        raise ValueError("Expected four ordered audio boundaries")
    path = take / "device.wav"
    base = data_start(path)
    audio = []
    cursor = 0
    with wave.open(str(path), "rb") as source:
        rate = source.getframerate()
        channels = source.getnchannels()
        width = 2 * channels
        if source.getsampwidth() != 2 or channels not in (1, 2):
            raise ValueError("Expected 16 bit mono or stereo device audio")
        if limits[0] < 0 or limits[-1] > base + source.getnframes() * width:
            raise ValueError("Audio boundaries run outside the device WAV")
        for index, scene in enumerate(SCENES):
            name, seconds, *_ = scene
            cue_time, hits, elapsed = scene_proof(events, cursor, scene)
            first, last = ((max(base, offset) - base) // width for offset in limits[index:index + 2])
            source.setpos(first)
            raw = source.readframes(last - first)
            onset = sound_onset(raw, channels)
            if onset is None:
                raise ValueError(f"Missing {name} device audio")
            lead = round((cue_time - cursor) * rate)
            start = lead - onset
            if start < 0:
                raw = raw[-start * width:]
                start = 0
            fit = (rate * seconds - start) * width
            if sound_onset(raw[fit:], channels) is not None:
                raise ValueError(f"The {name} audio does not fit in its scene")
            clip = bytes(start * width) + raw[:fit].ljust(fit, b"\0")
            audio.append(clip)
            if name == "interrupt":
                routine_ms, stop_ms, alert_ms, *_ = elapsed
                stop = lead + round((stop_ms - routine_ms) * rate / 1000)
                alert = lead + round((alert_ms - routine_ms) * rate / 1000)
                if not lead < stop <= alert < rate * seconds:
                    raise ValueError("The interrupt cut falls outside the recorded speech")
                visible_at = next(moment for moment, line in hits if line.endswith("  alert started"))
                cut = Cut(visible_at, stop, alert)
            cursor += seconds
    strip = waveform_strip(audio[1], rate, channels, cut)
    return events, b"".join(audio) + bytes(rate * CARD[0] * width), rate, channels, cut, strip


@lru_cache
def font(face, size):
    return ImageFont.truetype(f"/usr/share/fonts/truetype/dejavu/DejaVu{face}.ttf", size)


def waveform_strip(clip, rate, channels, cut):
    left, top, right, bottom = STRIP
    width, height = right - left, bottom - top
    image = Image.new("RGB", (width, height), "#081118")
    draw = ImageDraw.Draw(image)
    samples = pcm_samples(clip)
    center_frame = (cut.stop_frame + cut.alert_frame) // 2
    radius = max(rate, cut.alert_frame - cut.stop_frame)
    first = center_frame - radius
    edges = [first + x * 2 * radius // width for x in range(width + 1)]
    peaks = [max(map(abs, samples[max(0, start) * channels:max(0, end) * channels]), default=0)
             for start, end in zip(edges, edges[1:])]
    scale = 27 / max(1, max(peaks))
    center_y = 54
    draw.line((0, center_y, width - 1, center_y), fill="#435862")
    for x, peak in enumerate(peaks):
        if peak:
            amplitude = max(1, round(peak * scale))
            draw.line((x, center_y - amplitude, x, center_y + amplitude), fill="#91e6ba")
    draw.text((10, 2), "Captured sound", font=font("Sans", 17), fill="#dce7ed")
    draw.text((width // 2, 2), "Routine stops / alert starts", anchor="ma",
              font=font("Sans-Bold", 17), fill="#ffc769")
    for frame in (cut.stop_frame, cut.alert_frame):
        x = round((frame - first) * width / (2 * radius))
        draw.line((x, 25, x, height - 1), fill="#ffc769")
    return image


class Terminal:
    def __init__(self):
        self.lines = deque([[" "] * COLUMNS], maxlen=ROWS)
        self.column = 0

    def feed(self, chunk):
        for char in chunk:
            if char == "\r":
                self.column = 0
            elif char == "\n":
                self.lines.append([" "] * COLUMNS)
            elif char == "\b":
                self.column = max(0, self.column - 1)
            elif char == "\t":
                self.column = min(COLUMNS, (self.column // 8 + 1) * 8)
            elif char == "\a":
                continue
            elif char.isprintable():
                if self.column == COLUMNS:
                    # Wrap at the last space so a word is never split across two lines.
                    line = self.lines[-1]
                    space = "".join(line).rfind(" ")
                    carry = line[space + 1:] if char != " " and 0 < space < COLUMNS - 1 else []
                    if carry:
                        line[space + 1:] = [" "] * len(carry)
                    self.lines.append(carry + [" "] * (COLUMNS - len(carry)))
                    self.column = len(carry)
                    if char == " ":
                        continue
                self.lines[-1][self.column] = char
                self.column += 1
            else:
                raise ValueError(f"Unexpected terminal control {char!r}")

    def image(self, caption, strip=None):
        image = Image.new("RGB", SIZE, "#14212a")
        draw = ImageDraw.Draw(image)
        draw.rectangle((22, 63, 1258, 554 if strip else 656), fill="#081118")
        draw.text((30, 19), "Piper Speech Service", font=font("Sans-Bold", 27), fill="#91e6ba")
        lines = list(self.lines)[-18:] if strip else self.lines
        for row, cells in enumerate(lines):
            line = "".join(cells).rstrip()
            if BANNED.search(line):
                raise ValueError("Blocked word on screen")
            draw.text((34, 70 + row * 26), line, font=font("SansMono", 22), fill="#f6f2eb")
        if strip:
            image.paste(strip, STRIP[:2])
        draw.text((30, 673), caption, font=font("Sans", 24), fill="#dce7ed")
        return image


def results_card():
    image = Image.new("RGB", SIZE, "#14212a")
    draw = ImageDraw.Draw(image)
    draw.text((66, 65), "Piper Speech Service", font=font("Sans-Bold", 30), fill="#91e6ba")
    draw.text((64, 129), "Results from the saved tests", font=font("Sans-Bold", 56), fill="#f6f2eb")
    for index, (label, result, file, evidence) in enumerate(ROWS_OF_RESULTS):
        text = (ROOT / "tests" / "target" / file).read_text(encoding="utf-8")
        if evidence not in text:
            raise ValueError(f"Missing result in {file}")
        y = 285 + 106 * index
        draw.line((68, y - 23, 1212, y - 23), fill="#435862", width=2)
        draw.text((68, y), label, font=font("Sans", 34), fill="#f6f2eb")
        draw.text((1212, y), result, anchor="ra", font=font("Sans-Bold", 38), fill="#91e6ba")
    return image


def captions():
    def stamp(second):
        minute, second = divmod(second, 60)
        return f"00:{minute:02d}:{second:02d},000"

    cursor = 0
    blocks = []
    for number, (seconds, words) in enumerate(
            [(scene[1], scene[2]) for scene in SCENES] + [CARD], 1):
        blocks.append(f"{number}\n{stamp(cursor)} --> {stamp(cursor + seconds)}\n{words}")
        cursor += seconds
    return "\n\n".join(blocks) + "\n"


def frames(events, cut, strip):
    terminal = Terminal()
    remaining = iter(events)
    event = next(remaining, None)
    cursor = 0
    for name, seconds, caption, _, _ in SCENES:
        image = None
        show_strip = False
        for frame in range(seconds * FPS):
            moment = cursor + frame / FPS
            was_visible = show_strip
            show_strip = name == "interrupt" and moment >= cut.visible_at
            changed = image is None or show_strip != was_visible
            while event is not None and event[0] <= moment:
                terminal.feed(event[1])
                event = next(remaining, None)
                changed = True
            if changed:
                image = terminal.image(caption, strip if show_strip else None)
            yield (name if frame == seconds * FPS - 1 else None), image, changed
        cursor += seconds
    card = results_card()
    for frame in range(CARD[0] * FPS):
        yield None, card, frame == 0


def render(take):
    events, samples, rate, channels, cut, strip = validate_take(take)
    output = take / "film"
    output.mkdir(exist_ok=True)
    with wave.open(str(output / "sound.wav"), "wb") as sound:
        sound.setparams((channels, 2, rate, 0, "NONE", "not compressed"))
        sound.writeframes(samples)
    command = ["ffmpeg", "-v", "error", "-y", "-f", "rawvideo", "-pixel_format", "rgb24",
               "-video_size", "1280x720", "-framerate", str(FPS), "-i", "-",
               "-i", str(output / "sound.wav"), "-c:v", "libx264", "-threads", "2",
               "-preset", "veryfast", "-crf", "17", "-pix_fmt", "yuv420p",
               "-c:a", "aac", "-b:a", "128k", "-movflags", "+faststart",
               str(output / "piper-speech.mp4")]
    with subprocess.Popen(command, stdin=subprocess.PIPE) as encoder:
        try:
            for still, image, changed in frames(events, cut, strip):
                if still:
                    image.save(output / f"{still}.png")
                if changed:
                    pixels = image.tobytes()
                encoder.stdin.write(pixels)
            encoder.stdin.close()
            if encoder.wait(timeout=60):
                raise ValueError("Film encode stopped")
        finally:
            if encoder.poll() is None:
                encoder.kill()
    (output / "captions.srt").write_text(captions(), encoding="utf-8")


def check_video_frame(film, second, image):
    rgb = media("ffmpeg", "-ss", f"{second:.6f}", "-i", film, "-frames:v", 1,
                "-threads", 1, "-f", "rawvideo", "-pix_fmt", "rgb24", "-", capture_output=True)
    if len(rgb) != SIZE[0] * SIZE[1] * 3:
        raise ValueError(f"Video frame is missing at {second:.2f} seconds")
    def text_mask(frame):
        return frame.convert("L").point(lambda level: 255 if level >= 160 else 0)

    expected = text_mask(image)
    actual = text_mask(Image.frombytes("RGB", SIZE, rgb))
    changed = ImageChops.difference(expected, actual).histogram()[255]
    if changed > expected.histogram()[255] * 0.12:
        raise ValueError(f"Video frame differs from the expected picture at {second:.2f} seconds")


def check(take):
    events, samples, rate, channels, cut, strip = validate_take(take)
    output = take / "film"
    if (output / "captions.srt").read_text(encoding="utf-8") != captions():
        raise ValueError("Captions differ from the scene list")
    if not 10 == SCENES[0][1] < LIVE <= TOTAL <= 120 or LIVE <= TOTAL / 2:
        raise ValueError("Film length or live share is outside the brief")
    film = output / "piper-speech.mp4"
    video, sound = json.loads(media("ffprobe", "-show_streams", "-of", "json",
                                   film, capture_output=True))["streams"]
    if (video["codec_name"], video["width"], video["height"], int(video["nb_frames"])) != (
            "h264", *SIZE, TOTAL * FPS) or float(video["duration"]) != TOTAL:
        raise ValueError("Film has the wrong video size, frame count or length")
    if sound["codec_name"] != "aac":
        raise ValueError("Film has no encoded device audio")
    for index, (still, image, _) in enumerate(frames(events, cut, strip)):
        if still:
            with Image.open(output / f"{still}.png") as saved:
                if saved.size != SIZE or saved.tobytes() != image.tobytes():
                    raise ValueError(f"{still} still differs from the recorded terminal")
            check_video_frame(film, index / FPS, image)
        elif index == LIVE * FPS:
            check_video_frame(film, LIVE, image)
    with wave.open(str(output / "sound.wav"), "rb") as audio:
        if (audio.getframerate(), audio.getnchannels(), audio.readframes(audio.getnframes())) != (
                rate, channels, samples):
            raise ValueError("Edited sound differs from the marked device WAV")
    decoded = media("ffmpeg", "-i", film, "-map", "0:a:0", "-ar", rate, "-ac", channels,
                    "-f", "s16le", "-", capture_output=True)
    cursor = 0
    width = channels * 2 * rate
    for name, seconds, _, _, _ in SCENES:
        if sound_onset(decoded[cursor * width:(cursor + seconds) * width], channels) is None:
            raise ValueError(f"Film is missing {name} sound")
        cursor += seconds
    print(f"PASS {TOTAL} seconds, {LIVE} live. Opening proof, sound, waveform, captions and three stills.")


if __name__ == "__main__":
    try:
        {"validate": validate_take, "render": render, "check": check}[sys.argv[1]](Path(sys.argv[2]))
    except (OSError, ValueError, wave.Error, subprocess.SubprocessError) as error:
        sys.exit(f"FAIL {error}")
