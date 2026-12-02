# Host tests

Run `make -C tests/host test` in Ubuntu 24.04 under WSL.

The foundation check verifies the shared audio buffer layout. T4 checks queue
limits and order, alert priority, the cut request ID, cache lookup, and fade
endpoints. A fake engine supplies audio blocks. No guest is needed.

See [the first run](t4-before.txt) and [the passing run](t4-after.txt).
