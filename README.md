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

For an HTTP-successful row, only an explicit `completed` response status
qualifies for `ok`. Other response statuses produce a diagnostic with the
custom ID and a status label on stderr and cause exit 1. Completed siblings
still appear in input order.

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

The Stack lockfile resolves Batch Client `0831253bde002f9d5f1c627682621db121c4ca6d`,
Batch API `7e29e8c6c2d16728a577c387000bae550e3a2c48`, and Responses API
`cd2193565f5e5a65803978e956c91f1580c418f4` on LTS 24.67. All three are version
`0.2.0.0`. Stack enables warnings as errors for the demo. Cabal builds use
`-Wall` by default and enable `-Werror` with `-fstrict`. The two input rows
and the green success and blue expiry records come from the Batch API's
[offline fixtures](https://github.com/black-belt-badger/openai-batch-api/tree/7e29e8c6c2d16728a577c387000bae550e3a2c48/test/fixtures).

## Verify and install the source archive

The demo is a source walkthrough and a downstream release check. The proposed
Hackage release set starts with the libraries. [Publication decision](https://github.com/black-belt-badger/openai-responses-api/issues/114)

Use GHC 9.10.3 and a cached Cabal index. Set `release_dir` to a new absolute
directory outside the checkout, then run `cabal check` and
`cabal sdist --output-directory "$release_dir"`. Unpack the demo archive in
that directory and place the accepted dependency tarballs alongside it.

| Dependency archive | SHA-256 |
| --- | --- |
| `openai-responses-api-0.2.0.0.tar.gz` | `504f287e4489fd6388d0e899a7b739d4b7a7ba16611be72691e82970652a0e52` |
| `openai-batch-api-0.2.0.0.tar.gz` | `a3c8390412b59e7ac2e1180cce94df2efe33482edcba2e9cc04a245c9b73cdf4` |
| `openai-batch-client-0.2.0.0.tar.gz` | `4b2c55c4f5bed2a45891ffc4435e6834bb6484096ac487f541bd53af1b9baf69` |

Verify the archive hashes and create `cabal.project` in the release directory.

```cabal
packages: openai-batch-demo-0.2.0.0/
          openai-batch-api-0.2.0.0.tar.gz
          openai-batch-client-0.2.0.0.tar.gz
          openai-responses-api-0.2.0.0.tar.gz
```

From that directory, use `cabal build --only-download openai-batch-demo:test:offline-cli`
to stage any missing third-party packages. Then test and install with loopback
as the only network. The installed binary resolves the packaged JSONL itself.

```sh
env -u OPENAI_API_KEY -u OPENAI_RUN_LIVE -u HSPEC_OPTIONS unshare -Urn sh -ec '
  ip link set lo up
  cabal test openai-batch-demo:test:offline-cli --test-show-details=direct
  cabal install openai-batch-demo:exe:batch-demo --install-method=copy --installdir "$PWD/bin"
  mkdir -p run
  cd run
  ../bin/batch-demo completed
'
```

Use the same installed executable for `expired` and `invalid-ids`. Compare
the output and exit statuses with the examples above. The tests also check
malformed and missing result files using temporary copies of the packaged
fixtures.
