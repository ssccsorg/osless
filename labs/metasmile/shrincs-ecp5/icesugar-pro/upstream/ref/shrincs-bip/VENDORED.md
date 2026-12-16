# Vendored: the SHRINCS draft's reference code

A subset of <https://github.com/SHRINCS/shrincs-bip> at commit
`49474ed4784ce7652a8ffb58fc521755aa753aab` (2026-12-05), copied
byte-for-byte. Licence: CC0-1.0 or MIT, at your option (stated in the
draft, `SHRINCS.md` at that commit, section Copyright). The draft's
text is not copied here: read it there, or as submitted to the BIPs
repository (<https://github.com/bitcoin/bips/pull/2407>).

| File | What it is |
|---|---|
| `impl/shrincs.py` | the draft's reference implementation (Python standard library only) |
| `gen_test_vectors.py` | the draft's test-vector generator |
| `test_vectors/*.csv.fp` | the draft's SHA-256 fingerprints of its test vectors |
| `test_vectors/*.csv` | **generated here** by running `gen_test_vectors.py`; upstream does not commit them |

Not copied: the specification's text and figures, the parameter
search (`impl/meta/`), upstream's tests and tooling, and the tapscript
proposal `leaf-version-0xC2.mediawiki`.

The generated vector files hash to the draft's fingerprints;
`tests/test_model.py` checks that on every run.

**Do not edit these files.** This directory is the oracle the model and
the RTL are checked against. To move to a newer draft: replace the files
from the new commit, regenerate the vectors, update the commit above and
in the README, and rerun the tests.

    cd ref/shrincs-bip && python3 gen_test_vectors.py     # about 8 seconds
