# toolchain/esp32-s3

Finds the Xtensa GCC that links code for this part.

Needs sh. Takes no arguments, adds the linker to `PATH`, and reports the path it chose or fails.
`XTENSA_GCC` overrides the search. It does not install a toolchain.

Pairs with the image, which installs the toolchain, and with any build script that must not depend
on the shell it was started from.
