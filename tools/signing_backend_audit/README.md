# ZSign host audit — backend BLOCKED

This is an opt-in investigation, **not a production signer, independent full
verifier, Apple authentication implementation or iOS acceptance test**. Nothing
here is linked to Telegram or the Signing Manager UI.

Upstream: <https://github.com/zhlynn/zsign>, commit
`9299685bab7ef99827e06e5dfda93af747386590`. `source-lock.json` pins 30 files
(447,926 bytes) by exact length, SHA-256 and Git blob SHA-1. The pinned `LICENSE`
is MIT; this does not approve transitive dependencies, host OpenSSL, Apple API
use, iOS linkage or distribution. Upstream CLI and build scripts are not run.

## Reproduce

Requires an already installed POSIX host (Linux/WSL or macOS), clang++,
ASan/UBSan, pkg-config and OpenSSL 3 development headers. No Apple SDK is used.
Use a scratch parent **outside this repository**:

```sh
python3 tools/signing_backend_audit/audit.py \
  --source /absolute/path/to/pinned/zsign --output /absolute/path/to/scratch
```

Alternatively, `--fetch` instead of `--source` explicitly downloads only locked
files from the pinned raw GitHub URLs. Source bytes are verified before writing
a private copy; the existing checkout is never changed. The fixed compiled
subset excludes `zsign.cpp` and `bundle.cpp`. Use only synthetic probe inputs;
do not give this executable an IPA or real key. The CMS control creates an
ephemeral self-signed RSA key in memory, never a persisted private-key file.

Each run gets a new `zsign-audit-*` directory with `report.json`, `compile.log`,
`probe.cpp`, executable, copied sources and one log per case. **Exit 0 means
only that all control/blocker expectations matched.** Every report keeps
`production_eligible: false` and `full_verifier: "absent"`.

## Observed run: 2026-11-18

`zsign-audit-kgm25f0d`: WSL2 Ubuntu, Linux
`6.6.114.1-microsoft-standard-WSL2`, x86_64, clang
`14.0.0-1ubuntu1.1`, OpenSSL `3.0.2`. Compilation exited 0, no timeout. All
14 cases had the matching start marker and matched their expected result:
**4 controls passed; 10 defects/limitations reproduced**. The following
locations are in the unmodified pinned upstream sources, not Telegram.

| Case | Observed evidence | Upstream location |
| --- | --- | --- |
| `der-narrow-control` | Exact independently specified Boolean/string/string-array bytes, UTF-8 and array order preserved | `signing.cpp:23–77` |
| `macho-control` | Synthetic 32-byte arm64 header, `accepted=1`; no signing claim | `archo.cpp:27–113` |
| `cms-control` | Extracted original content; fresh decode of the same serialized bytes passes CMS signature check | `openssl.cpp:523–547`; oracle `probe.cpp:83–100` |
| `der-integer-one` | `020101` — correct INTEGER(1), **not a defect** | `signing.cpp:30–39` |
| `der-integer-128` | `02818080`, not canonical positive INTEGER(128) `02020080` | `signing.cpp:33–38` |
| `der-integer-zero` | UBSan shift exponent `4294967288`, exit -6 | `signing.cpp:38:36` |
| `der-invalid-plist` | `Unsupported Entitlements DER Type` assertion, exit -6, not a recoverable rejection | `signing.cpp:85` |
| `macho-truncated-magic` | ASan heap-buffer-overflow, read 4 bytes from a 1-byte input, exit -6 | `archo.cpp:37:29` |
| `macho-missing-command` | ASan heap-buffer-overflow, read 4 bytes at EOF, exit -6 | `archo.cpp:49:19` |
| `macho-zero-command-size` | Zero `cmdsize` accepted, `accepted=1` | `archo.cpp:46–110` |
| `macho-signature-past-end` | ASan heap-buffer-overflow, read 4 bytes at EOF, exit -6 | `signing.cpp:747:51`, called by `archo.cpp:105:20` |
| `macho-section-past-end` | ASan heap-buffer-overflow, 16-byte section read past EOF, exit -6 | `archo.cpp:82:22` via string append/memcpy |
| `macho-empty-signature` | Count-zero SuperBlob without CodeDirectory/CMS reports `File is signed.`, `accepted=1 reported_signed=1` | `archo.cpp:234–242` |
| `cms-tampered` | Changed serialized content still extracted successfully; CMS signature check on fresh decode fails | `openssl.cpp:523–547`; oracle `probe.cpp:77–100` |

The CMS oracle skips **only certificate trust** (`CMS_NO_SIGNER_CERT_VERIFY`),
not content or signed-attribute verification. It is not Apple trust/revocation,
provisioning eligibility, CodeDirectory/page hashes, resource seals, nested-code
coverage or a full verifier. Extraction and signature presence are different
operations from validation, irrespective of upstream method names.

`observed-wsl.json` preserves reviewed observations and SHA-256 hashes of raw
report/logs/executable, without absolute personal paths. All 14 raw log hashes
were checked against the original report. Raw logs remain in external scratch;
addresses, process IDs and ephemeral CMS keys make rerun hashes non-portable.
The recorded runner/probe hashes identify the exact audited revision.

## Harness limits and earlier incomplete attempts

- Wall/CPU/file-output limits, closed stdin, ASan/UBSan and separate process
  groups are guardrails, **not filesystem/network/process isolation**. ASan
  reserves large virtual address space; no virtual-memory cap is claimed.
- Leak detection is explicitly disabled so upstream extraction leaks cannot
  mask CMS controls. This run is not leak-free or peak-RSS evidence.
- Linux-only `-fno-pie -no-pie` is a workaround for a possible PIE/older-ASan
  startup interaction in WSL. Earlier empty pre-main SIGSEGVs are not proven
  upstream defects, and the cause of those startup failures is not established.
  There are no automatic retries; timeout, setup error, missing/wrong marker,
  unexpected output or pre-main crash leaves the audit incomplete.
- `zsign-audit-tnnpdri1` did not compile: the probe lacked `<cstring>`.
  `zsign-audit-n8emp0it` compiled but matched only 8/14 expectations, with blank
  startup crashes and an incorrect `IsSigned()` output oracle. Neither is a
  completed blocker reproduction. These harness issues were fixed before the
  recorded run; upstream source bytes were not patched.
- This fixed subset does not exercise upstream bundle/profile matching,
  signing/repacking, iOS OpenSSL/BoringSSL coexistence, real Apple profiles or
  installation. Static concerns outside this subset remain separate gates.

## Regression tests and next integration gate

```sh
python3 -m unittest discover -s build-system/Make/tests \
  -p test_signing_backend_audit.py -v
```

Runner/lock/oracle tests do not invoke upstream code or a compiler. On WSL,
19/19 passed; Windows runs 18 and skips the real POSIX links/FIFO test. Mocked
timeouts/resource limits prove orchestration, not actual host isolation.

The Swift `GGSigningMachOSectionTests` cover equivalent malformed inputs and
32/64-bit section/segment/VM/relocation bounds. Those native tests are written
but **not compiled or run**; host C++ results do not prove Swift correctness.
Before any production use: audit/fix the selected signer, close provenance and
license gates, implement and test an independent full verifier, validate real
Apple provisioning/capabilities on Mac/device, then integrate a serial
original-preserving pipeline. Do not wire this probe or its success exit to UI.
