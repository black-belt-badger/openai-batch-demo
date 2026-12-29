# OpenAI Batch demo

Run two synthetic Responses requests through the pinned Haskell Batch client. The
executable starts its own loopback HTTP peer, uploads JSONL, submits the returned file
ID, polls the returned batch ID, and downloads each result file named by the terminal
job. It reconciles both files by `custom_id` and prints successful response IDs in
input order. The peer validates the multipart upload and create body.

## Run the examples

With Stack and GHC 9.10.3 installed, run `stack build` to populate the dependency cache.
Then run any scenario without an API key:

| Command | Standard output | Diagnostics and exit |
| --- | --- | --- |
| `stack exec -- batch-demo completed` | `blue ok resp-blue`, then `green ok resp-green` | The output file arrives green first. Exit 0. |
| `stack exec -- batch-demo expired` | `green ok resp-green` | The error file reports `blue error batch_expired window expired`. Exit 1. |
| `stack exec -- batch-demo invalid-ids` | Empty | The files contain two green results and an unrequested orange result. Reports `missing blue`, `duplicate green`, and `unexpected orange`. Exit 1. |

Every run writes the observed HTTP method and path, fixture status transitions, and
terminal job status to stderr. Polling has a three-second total budget. The HTTP manager
routes requests to the ephemeral loopback listener with a synthetic credential and
disables proxies. The program takes no external service URL.

If a returned result file fails to download or decode, the CLI still attempts every
distinct returned file ID once and exits 1. Stderr identifies the failed file and
includes the HTTP error or JSONL line diagnosis. Rows from fully decoded siblings
are reported on stderr with a `provisional` prefix: an unreadable file could contain
the same custom ID. Stdout stays empty, and missing IDs are reported only after
all returned files decode. A malformed file contributes no rows.

## Verify offline

With the dependencies cached, run the CLI tests on Linux in a fresh network namespace
with only loopback enabled:

```sh
env -u OPENAI_API_KEY -u OPENAI_RUN_LIVE -u HSPEC_OPTIONS unshare -Urn sh -ec '
  ip link set lo up
  stack --system-ghc --no-install-ghc --lock-file error-on-write test
'
```

Each test launches the executable as a subprocess and asserts its complete stdout,
stderr (including the ordered request trace), and exit status under an eight-second guard.

## Dependency and fixture provenance

The Stack lockfile resolves Batch Client `907c637fb5821283e615ac1b5963bf40ea64bda4`,
Batch API `07131be26743432400d5ae3cfd5166606bfea2e4`, and Responses API
`1219d52d39a02a5f7f91969345c560e2e65cdbac` on LTS 24.67. The two input rows and the
green success and blue expiry records come from the pinned Batch API's
[offline fixtures](https://github.com/black-belt-badger/openai-batch-api/tree/07131be26743432400d5ae3cfd5166606bfea2e4/test/fixtures).
