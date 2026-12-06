# Licensing

Three licenses, split by what a file is.

| Work | License | Text |
|---|---|---|
| Code, tools, harnesses, scripts | Apache-2.0 | [LICENSE](LICENSE) |
| Hardware, boards, pinouts, gates and interface definitions | CERN-OHL-P v2 | [LICENSE-HARDWARE](LICENSE-HARDWARE) |
| Documentation, experiment records, text | CC BY 4.0 | [LICENSE-DOCS](LICENSE-DOCS) |

Where it lands:

- `labs/**/rtl/` and any board or pinout definition: CERN-OHL-P v2.
- `labs/**/firmware/`, `labs/**/host/`, `labs/**/sim/`, `labs/**/tests/`, `.github/`: Apache-2.0.
- `www/`, `labs/**/docs/`, `*.md`: CC BY 4.0.

A file that fits two rows follows its directory: `rtl/` is a hardware design even
when it is also source, and a build script is code even when it produces a
document.

Generated output carries the license of the input it was produced from.

## Contributing

A contribution is accepted under the license of the path it touches. There is no
CLA and no copyright assignment.
