# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright 2026 Adrian Ferguson
from contextlib import redirect_stdout
from io import StringIO
from pathlib import Path
from tempfile import TemporaryDirectory
import runpy
import wave

check = runpy.run_path("tests/target/t6_pcm_trace.py")["check_trace"]
with TemporaryDirectory() as temp:
    folder = Path(temp)
    (folder / "captured").mkdir()
    (folder / "reference").mkdir()
    for clip in range(1, 51):
        with wave.open(str(folder / "reference" / f"{clip}.wav"), "wb") as file:
            file.setparams((1, 2, 22050, 0, "NONE", "not compressed"))
            file.writeframes(bytes(16))
    events = [
        ("start", 0, 4, 0),
        ("prepare", 0, 4, 0),
        ("xrun_drain", 8, 0, -32),
        ("xrun_status", 8, 0, 0),
        ("xrun_pcm_state", 8, 0, 3),
        ("xrun_pcm_position", 8, 0, 7),
        ("xrun_pcm_written", 8, 0, 8),
        ("xrun_pcm_available", 8, 0, 16),
        ("xrun_pcm_delay", 8, 0, 0),
        ("xrun_delay_status", 8, 0, 0),
        ("xrun_delay_frames", 8, 0, 0),
        ("prepare", 8, 0, 0),
        ("replay", 8, 1, 0),
        ("start_padding", 9, 4, 0),
        ("pcm_position", 13, 5, 5),
    ]
    trace = "".join(
        f"Speech output pcm trace {name} at_ns={i} frame={frame} frames={frames} result={result}\n"
        for i, (name, frame, frames, result) in enumerate(events)
    )
    log = folder / "captured/captured-service.log"
    finish = "Speech output pcm trace finish frames=13 period=4 buffer=16 status=0\n"
    def test_trace(row):
        log.write_text((row + finish) * 50)
        output = StringIO()
        with redirect_stdout(output):
            check(folder)
        return output.getvalue()
    try:
        output = test_trace(trace)
    except ValueError as error:
        raise SystemExit(str(error)) from None
    assert "PASS T6 service trace covered 50 clips." in output
    print("PASS T6 trace accepts 50 fixture clips with replay and start padding.")
    try:
        test_trace(trace.replace("frame=8 frames=0 result=7", "frame=8 frames=0 result=6"))
    except ValueError as error:
        assert "invalid replay" in str(error), error
        print("PASS T6 trace rejects replay that disagrees with the reported position.")
    else:
        raise SystemExit("T6 trace accepted an incorrect replay count.")
    for position in (4, 6):
        try:
            test_trace(trace.replace("frame=13 frames=5 result=5",
                                     f"frame=13 frames=5 result={position}"))
        except ValueError as error:
            assert "final position" in str(error), error
            print(f"PASS T6 trace rejects a final position of {position} instead of 5.")
        else:
            raise SystemExit(f"T6 trace accepted a final position of {position} instead of 5.")
