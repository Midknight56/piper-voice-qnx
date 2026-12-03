# An alert during a speech job handoff

This case is known and not yet tested.

The sound output thread starts each speech job itself. In `start_synth_locked` it releases the speech lock and calls `send_synth` ([service.c](../src/service/qnx/service.c#L408)). `send_synth` sends the job to the engine with a send and reply timeout of `SYNTH_REPLY_MS` ([service.c](../src/service/qnx/service.c#L383)), which is set to 500 ms:

```c
#define SYNTH_REPLY_MS 500u
```

While that send waits, the sound output thread is not in its playback loop ([service.c](../src/service/qnx/service.c#L499)). A saved alert that arrives then is queued, and it starts when the send returns: when the engine accepts the job, or after at most 500 ms. If the send fails, the service marks the engine down, and saved alerts play without it.

The saved tests cover an alert that cuts into playing speech ([T7](../tests/target/t7-after.txt)) and a saved alert with the engine stopped. No saved test sends an alert while the engine is slow to accept a job.
