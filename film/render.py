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
    ("priority", 7, "The alert goes first while routine speech waits.",
     (SAY_COMMAND, receipt("routine"), event_line(1, r"(?P=routine)", 0, "routine started"),
      SAY_COMMAND, receipt("queued"), "Queue: routine speech waiting",
      ALERT_COMMAND, receipt("alert"), event_line(2, r"(?P=routine)", 2, "routine stopped"),
      event_line(1, r"(?P=alert)", 0, "alert started"),
      event_line(2, r"(?P=alert)", 1, "alert finished"),
      event_line(1, r"(?P=queued)", 0, "queued speech started"),
      event_line(2, r"(?P=queued)", 1, "queued speech finished"), QUEUE_EMPTY), 2),
)
TOTAL = sum(scene[1] for scene in SCENES)
SIZE = (1920, 1080)
FPS = 12
COLUMNS = 88
ROWS = 22
STRIP = (40, 760, 1180, 876)
PROMPT = "QNX# "
# One place for the film's look: paper and ink. The guest terminal stays black.
THEME = {
    "page": "#f5efe3", "panel": "#fffaf0", "text": "#2a2118", "muted": "#6b5a48",
    "accent": "#a4462b", "second": "#3d5a80", "rule": "#d8cbb4",
    "terminal": "#0b0b0b", "terminal_text": "#f6f2eb",
}
TERMINAL = (40, 112, 1180)
LINE = 34
COLUMN = (1216, 1880)
COMMAND = re.compile(r'echo "(?P<words>[^"]+)" > /dev/speech/(?P<kind>say|alert)')
RECEIPT = re.compile(r"Request ID: (?P<id>[0-9]+)")
EVENT = re.compile(r"\+(?P<ms>[0-9]+) ms  (?P<kind>[0-9]) (?P<id>[0-9]+) (?P<reason>[0-9])  (?P<label>.+)")
BANNED = re.compile(r"\b(?:ai|qemu|qvm|tesseract|ffmpeg|python3|ffprobe|"
                    r"asciinema|sshpass|pulseaudio|l[1-9]-sol-[a-z])\b", re.I)


def media(command, *args, **kwargs):
    return subprocess.run([command, "-v", "error", *map(str, args)],
                          check=True, timeout=120, **kwargs).stdout


def read_events(path):
    events = [json.loads(line) for line in path.read_text(encoding="utf-8").splitlines()]
    last = 0
    for second, data in events:
        if not math.isfinite(second) or not last <= second < TOTAL:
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
            if line.startswith(('echo "', "Request ID:", "Queue:", "+"))]
    proof = re.fullmatch("\n".join(patterns), "\n".join(line for _, line in hits))
    if proof is None:
        raise ValueError(f"Missing or unordered {name} proof in the terminal")
    if name == "priority" and not (
            int(proof["routine"]) < int(proof["queued"]) < int(proof["alert"])):
        raise ValueError("Priority request IDs must increase in submission order")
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
    if (len(limits) != len(SCENES) + 1 or any(type(n) is not int for n in limits)
            or limits != sorted(limits)):
        raise ValueError("Expected ordered audio boundaries for every scene")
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
    return events, b"".join(audio), rate, channels, cut, strip


@lru_cache
def font(face, size):
    return ImageFont.truetype(f"/usr/share/fonts/truetype/dejavu/DejaVu{face}.ttf", size)


def waveform_strip(clip, rate, channels, cut):
    left, top, right, bottom = STRIP
    width, height = right - left, bottom - top
    image = Image.new("RGB", (width, height), THEME["panel"])
    draw = ImageDraw.Draw(image)
    samples = pcm_samples(clip)
    center_frame = (cut.stop_frame + cut.alert_frame) // 2
    radius = max(rate, cut.alert_frame - cut.stop_frame)
    first = center_frame - radius
    edges = [first + x * 2 * radius // width for x in range(width + 1)]
    peaks = [max(map(abs, samples[max(0, start) * channels:max(0, end) * channels]), default=0)
             for start, end in zip(edges, edges[1:])]
    scale = (height - 44) / 2 / max(1, max(peaks))
    center_y = 36 + (height - 36) // 2
    draw.line((0, center_y, width - 1, center_y), fill=THEME["rule"])
    for x, peak in enumerate(peaks):
        if peak:
            amplitude = max(1, round(peak * scale))
            draw.line((x, center_y - amplitude, x, center_y + amplitude), fill=THEME["second"])
    draw.text((16, 6), "Captured sound", font=font("Sans", 22), fill=THEME["muted"])
    draw.text((width // 2, 6), "Routine stops / alert starts", anchor="ma",
              font=font("Sans-Bold", 22), fill=THEME["accent"])
    for frame in (cut.stop_frame, cut.alert_frame):
        x = round((frame - first) * width / (2 * radius))
        draw.line((x, 34, x, height - 1), fill=THEME["accent"])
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

    def image(self, caption, strip=None, queue=None):
        image = Image.new("RGB", SIZE, THEME["page"])
        draw = ImageDraw.Draw(image)
        left, top, right = TERMINAL
        rows = 18 if strip else ROWS
        draw.text((left, 36), "Piper Speech Service", font=font("Serif-Bold", 44), fill=THEME["accent"])
        draw.rounded_rectangle((left, top, right, top + 16 + rows * LINE), 12, fill=THEME["terminal"])
        lines = list(self.lines)[-rows:]
        for row, cells in enumerate(lines):
            line = "".join(cells).rstrip()
            if BANNED.search(line):
                raise ValueError("Blocked word on screen")
            draw.text((left + 14, top + 10 + row * LINE), line, font=font("SansMono", 21),
                      fill=THEME["terminal_text"])
        if strip:
            x0, y0, x1, y1 = STRIP
            draw.rectangle((x0 - 1, y0 - 1, x1, y1), outline=THEME["rule"])
            image.paste(strip, STRIP[:2])
        draw.line((left, 912, COLUMN[1], 912), fill=THEME["rule"], width=2)
        draw.text((left, 936), caption, font=font("Serif", 36), fill=THEME["text"])
        draw_script(draw, queue or Queue(""))
        return image


class Request(NamedTuple):
    number: int
    kind: str
    words: str


class Queue:
    """Requests, states and times read from one scene's terminal text. Nothing is made up."""

    def __init__(self, text):
        self.requests = []
        self.events = []
        pending = None
        for raw in re.split(r"\r?\n", text):
            line = raw.strip()
            if line.startswith(PROMPT):
                line = line[len(PROMPT):]
            if match := COMMAND.fullmatch(line):
                pending = match
            elif (match := RECEIPT.fullmatch(line)) and pending:
                self.requests.append(Request(int(match["id"]), pending["kind"], pending["words"]))
                pending = None
            elif match := EVENT.fullmatch(line):
                self.events.append((int(match["ms"]), int(match["kind"]), int(match["id"]),
                                    int(match["reason"]), match["label"]))

    def name(self, request):
        saved = any(number == request.number and label.startswith("saved alert")
                    for _, _, number, _, label in self.events)
        title = "Saved alert" if saved else "Alert" if request.kind == "alert" else "Routine"
        return f"{title} {request.number}"

    def state(self, request):
        state = ("waiting" if self.speaking() else "sent", None)
        for ms, kind, number, reason, _ in self.events:
            if number == request.number and kind == 1:
                state = ("speaking", ms)
            elif number == request.number and kind == 2:
                state = ("stopped" if reason == 2 else "finished", ms)
        return state

    def latest(self):
        """The request speaking now, else the last one the events name, else the last one sent."""
        named = [number for _, kind, number, _, _ in self.events if kind in (1, 2)]
        found = [request for request in self.requests if named and request.number == named[-1]]
        return self.speaking() or (found or self.requests or [None])[-1]

    def speaking(self):
        return next((request for request in self.requests
                     if self.started(request) and not self.ended(request)), None)

    def started(self, request):
        return any(kind == 1 and number == request.number for _, kind, number, _, _ in self.events)

    def ended(self, request):
        return any(kind == 2 and number == request.number for _, kind, number, _, _ in self.events)

    def rows(self):
        rows = [("engine", ms) for ms, kind, *_ in self.events if kind == 4]
        # Requests in the order they began to speak, so the timeline shows the real play order.
        order = {number: index for index, (_, kind, number, _, _) in enumerate(self.events) if kind == 1}
        played = sorted(self.requests, key=lambda request: order.get(request.number, len(self.events)))
        rows += [("request", request) for request in played]
        rows += [("empty", ms) for ms, kind, *_ in self.events if kind == 3][-1:]
        return rows


def wrap(words, face, size, width):
    lines = [""]
    for word in words.split():
        trial = f"{lines[-1]} {word}".strip()
        if font(face, size).getlength(trial) <= width:
            lines[-1] = trial
        else:
            lines.append(word)
    return lines


def clip(words, face, size, width):
    if font(face, size).getlength(words) <= width:
        return words
    while words and font(face, size).getlength(words + "\u2026") > width:
        words = words[:-1]
    return words.rstrip() + "\u2026"


def draw_script(draw, queue):
    left, right = COLUMN
    inner = right - left - 64
    draw.rounded_rectangle((left, 112, right, 528), 16, fill=THEME["panel"], outline=THEME["rule"], width=2)
    current = queue.latest()
    if current is None:
        draw.text((left + 32, 144), "WAITING FOR SPEECH", font=font("Sans-Bold", 20), fill=THEME["muted"])
        draw.text((left + 32, 200), "No sentence sent yet in this scene.", font=font("Serif-Italic", 34),
                  fill=THEME["muted"])
    else:
        state, _ = queue.state(current)
        tone = THEME["accent"] if current.kind == "alert" else THEME["second"]
        label = {"speaking": "SPEAKING NOW", "sent": "SENT", "waiting": "WAITING",
                 "stopped": "STOPPED", "finished": "FINISHED"}[state]
        draw.text((left + 32, 144), f"{label}  \u00b7  {queue.name(current).upper()}",
                  font=font("Sans-Bold", 20), fill=tone)
        draw.text((left + 24, 160), "\u201c", font=font("Serif-Bold", 120), fill=THEME["accent"])
        for size in (64, 56, 48, 40, 34):
            lines = wrap(current.words, "Serif-Italic", size, inner - 40)
            if len(lines) * round(size * 1.3) <= 280:
                break
        top = 228 + (280 - len(lines) * round(size * 1.3)) // 2
        for row, line in enumerate(lines):
            draw.text((left + 72, top + row * round(size * 1.3)), line, font=font("Serif-Italic", size),
                      fill=THEME["text"])
    draw.text((left, 560), "Request queue", font=font("Serif-Bold", 32), fill=THEME["text"])
    draw.text((left, 604), "Times from the guest event file, on QEMU test machines",
              font=font("Sans", 19), fill=THEME["muted"])
    rows = queue.rows()
    if not rows:
        draw.text((left + 40, 660), "No requests yet.", font=font("Serif-Italic", 24), fill=THEME["muted"])
        return
    step = min(76, (896 - 648) // len(rows))
    dots = [648 + index * step + 14 for index in range(len(rows))]
    if len(dots) > 1:
        draw.line((left + 12, dots[0], left + 12, dots[-1]), fill=THEME["rule"], width=3)
    for (kind, value), y in zip(rows, dots):
        if kind == "request":
            state, ms = queue.state(value)
            tone = THEME["accent"] if value.kind == "alert" else THEME["second"]
            filled = state != "waiting" and state != "sent"
            title = queue.name(value)
            status = f"{state} +{ms} ms" if ms is not None else state
            words = clip(f"\u201c{value.words}\u201d", "Serif-Italic", 21, right - left - 40)
        else:
            tone, filled, status, words = THEME["muted"], True, f"+{value} ms", None
            title = "Speech engine stopped" if kind == "engine" else "Queue empty"
        box = (left + 3, y - 9, left + 21, y + 9)
        draw.ellipse(box, fill=tone if filled else THEME["page"], outline=tone, width=3)
        draw.text((left + 40, y - 14), title, font=font("Sans-Bold", 22), fill=tone)
        draw.text((right, y - 14), status, anchor="ra", font=font("Sans", 21), fill=THEME["muted"])
        if words:
            draw.text((left + 40, y + 14), words, font=font("Serif-Italic", 21), fill=THEME["text"])


def captions():
    def stamp(second):
        minute, second = divmod(second, 60)
        return f"00:{minute:02d}:{second:02d},000"

    cursor = 0
    blocks = []
    for number, (_, seconds, words, _, _) in enumerate(SCENES, 1):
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
        scene_text = ""
        for frame in range(seconds * FPS):
            moment = cursor + frame / FPS
            was_visible = show_strip
            show_strip = name == "interrupt" and moment >= cut.visible_at
            changed = image is None or show_strip != was_visible
            while event is not None and event[0] <= moment:
                terminal.feed(event[1])
                if event[0] >= cursor:
                    scene_text += event[1]
                event = next(remaining, None)
                changed = True
            if changed:
                image = terminal.image(caption, strip if show_strip else None, Queue(scene_text))
            yield (name if frame == seconds * FPS - 1 else None), image, changed
        cursor += seconds


def render(take):
    events, samples, rate, channels, cut, strip = validate_take(take)
    output = take / "film"
    output.mkdir(exist_ok=True)
    with wave.open(str(output / "sound.wav"), "wb") as sound:
        sound.setparams((channels, 2, rate, 0, "NONE", "not compressed"))
        sound.writeframes(samples)
    command = ["ffmpeg", "-v", "error", "-y", "-f", "rawvideo", "-pixel_format", "rgb24",
               "-video_size", f"{SIZE[0]}x{SIZE[1]}", "-framerate", str(FPS), "-i", "-",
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
    if not 10 == SCENES[0][1] < TOTAL <= 120:
        raise ValueError("Film length is outside the brief")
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
    print(f"PASS {TOTAL} live seconds. Terminal proof, sound, waveform, captions and four stills.")


if __name__ == "__main__":
    try:
        {"validate": validate_take, "render": render, "check": check}[sys.argv[1]](Path(sys.argv[2]))
    except (OSError, ValueError, wave.Error, subprocess.SubprocessError) as error:
        sys.exit(f"FAIL {error}")
