# First checks: entry 10, Piper Speech Service

Joined by the project lead. Each row links the full report.

| Check | Result | What it means for the build | Report |
| --- | --- | --- | --- |
| C1 native build log | Inside the foundation (piper-voice-qnx-g0) | | |
| C2 ONNX Runtime package | PASS. onnxruntime 1.24.4 links and runs on the guest. | libpiper finds it with `-Donnxruntime_DIR=/usr/lib/cmake/onnxruntime`. | [E10-C2](first-checks/E10-C2.md) |
| C3, C4, C5 | Done inside packages 10-A, 10-C, 10-B | | |
| C6 boot image files (stretch) | PARTIAL. Files added to an image built from the installed kit boot. The Quick Start image itself cannot be rebuilt here. | Fallback in use: start the service from the disk start script. | [E10-C6](first-checks/E10-C6.md) |
| C7 default voice | PASS. `en_US-joe-medium` (CC0). Backup `en_US-kristin-medium` (public domain). 22,050 samples a second. | Ship Joe as the default voice. | [E10-C7](first-checks/E10-C7.md) |
| C8 skeleton | Inside the foundation (piper-voice-qnx-g0) | | |
