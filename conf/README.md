# Run the speech service

Build the service and engine using the root build instructions. Build the
client library and command in WSL with the QNX kit.

```bash
bash src/tools/build.sh build/qnx-x86_64
bash src/tools/build.sh build/qnx-aarch64 aarch64
bash src/tools/qvoice-model info en_US-joe-medium
bash src/tools/qvoice-model download en_US-joe-medium build/models
```

The voice command prints the licence, dataset source, model card and exact
model URL before it starts a download. Run its list command for the supported
voices. Read the card before using the force option for a voice with unclear
terms. Keep the files outside Git. The default Joe dataset comes from the
Open Home Foundation voice datasets project.

On the target, stage qvoice, qvoice-engine, speechctl, libpiper.so, the
extracted espeak-ng-data directory, and the models directory under QVOICE_HOME.
The model and its JSON settings go together in models. Install the ONNX Runtime
package for the engine as described in the root build instructions.

Copy qvoice.conf to a trusted local path and adjust it for the target. The
launcher reads that file as shell input. Run the launcher under the service
account. It starts qvoice first, waits for its devices, and starts the engine
under the same account. Keep the launcher running in the foreground of the
service supervisor. Sending TERM to the launcher stops both processes.

```sh
sh run-qvoice.sh /opt/qvoice/qvoice.conf
```

WAV mode saves audio to QVOICE_OUTPUT. Point it at a writable file. For audio
device output, set QVOICE_MODE to pcm and set QVOICE_OUTPUT to the device
name. Match QVOICE_RATE to the voice model rate. Joe uses 22050 samples per
second. Set QV_ALERT_BANK to the verified bank manifest when installing one.

From another shell, run these commands with the installed speechctl.

```sh
/opt/qvoice/speechctl say 'The speech service is ready.'
/opt/qvoice/speechctl wait 5000
```

The say and alert commands print the request ID. Exit 2 means the queue is
full. Exit 3 means access was denied. Exit 4 means the service is unavailable.

From the project root in WSL, run the following checks. The regular T9
command checks both identities and needs the protected alert endpoint.
Use the client only switch for work before that endpoint is integrated.

```bash
bash src/tools/test-model.sh
bash policy/test-alert.sh "$VM" --client-only
bash policy/test-alert.sh "$VM"
```

The T9 runner builds the root qvoice target by default. To test an already
built service, set QV_TEST_SERVICE to its binary path. The root build can use
src/tools/build.sh to produce libqspeech.a and speechctl for each target.
Applications include qspeech.h and link libqspeech.a.
