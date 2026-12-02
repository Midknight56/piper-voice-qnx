# Speech engine

Build from the repository root in WSL. Use the cross build of Piper v1.8.0
and the directory with its packaged runtime libraries.

```bash
bash src/engine/build.sh x86_64 build/qnx-x86_64/qvoice-engine /path/to/piper/lib /path/to/runtime/lib
```

Use `aarch64` as the first argument for an ARM build.

## Launch for 10 F

Stage the engine and `libpiper.so` in the same guest directory. Install the
packaged ONNX Runtime used to build the library. In that directory, put
`en_US-joe-medium.onnx` and its `.onnx.json` file in `models/`. Extract the
language data archive there so it creates `espeak-ng-data/`. Start the
service and engine as the same user. Run this command on the guest from the
staged directory.

```sh
chmod 755 ./qvoice-engine
LD_LIBRARY_PATH="$PWD${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}" nice -n 5 ./qvoice-engine en_US-joe-medium "$PWD/models" "$PWD/espeak-ng-data" 22050
```

The engine waits for the service name `qvoice.engine`. On HELLO, the service
uses the sender process ID and the supplied channel to reach the engine.
Create a fresh shared ring with both indexes zero. Keep its name available
while the session is live. The service owns the ring name and its cleanup.
Use one shared sample rate per session. A request can select another model in
`models/` if it uses that rate. Restart the engine with the new rate to
change the session rate.

Send SYNTH from a service worker while the service receives messages. Reply to
every heartbeat and result. Use the ring indexes to drain on a block pulse,
heartbeat or result. If playback cancels a request, keep draining its blocks
until its result. There is one synthesis request at a time. An old session
gets `ESTALE`, and a current session with work pending gets `EBUSY`.

## Verify

```bash
bash src/engine/tests/stream.sh "$VM"
bash src/engine/tests/stream.sh "$VM" --native
```

The first command uses fixed samples. It checks short and long streams,
heartbeat during a full ring, a partial last block, errors, and reconnect.
The second command builds the engine and Piper with the guest compiler,
runs Hello, and saves the engine and its WAV in `build/engine-test/piper/`.
Both commands keep audio in the test or a file and run without a window.
