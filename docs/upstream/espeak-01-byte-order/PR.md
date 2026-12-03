# Use compiler byte order definitions as a fallback

## Description

The byte order header stops the eSpeak NG build when none of its platform branches matches. Use the compiler's byte order definitions and byte swap functions when they are available. Keep the existing platform branches first.

## Tests

Piper's native build reproduced the error at the pinned eSpeak NG revision `212928b394a96e8fd2096616bfd54e17845c48f6`. With this patch, eSpeak NG and its language data built before Piper reached a separate compiler error. The full native build later linked Piper. [Before](../../../evidence/before.txt), [after this patch](../../../evidence/after-byte-order.txt), [full build](../../../evidence/native.txt).

## Before sending

Target [eSpeak NG](https://github.com/espeak-ng/espeak-ng), branch [`master`](https://github.com/espeak-ng/espeak-ng/tree/master).

The saved record covers the pinned build. Run `ctest --test-dir build --output-on-failure` on the target branch with the patch applied, as the [contribution guide](https://github.com/espeak-ng/espeak-ng/blob/master/docs/contributing.md#steps-for-your-contribution) requests.
