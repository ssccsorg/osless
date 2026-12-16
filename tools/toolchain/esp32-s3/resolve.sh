#!/bin/sh
# The Xtensa GCC that links code built for an ESP32-S3.
#
# espup writes `~/export-esp.sh`, and a shell that sourced it has the linker on its path. A script
# started from anywhere else does not, and then the build stops with
# `linker xtensa-esp32s3-elf-gcc not found`, which reads as a broken tree rather than as a shell
# that was never provisioned. The lookup belongs to the scripts that need it, so every one of them
# resolves it the same way and none of them depends on who started it.
#
#   . toolchain.sh
#   esp_toolchain || exit 1
#
# XTENSA_GCC overrides the choice with a directory, so a record can name the linker it used rather
# than whatever the machine happened to carry.

esp_toolchain() {
    if [ -n "${XTENSA_GCC:-}" ] && [ -x "${XTENSA_GCC}/xtensa-esp32s3-elf-gcc" ]; then
        PATH="${XTENSA_GCC}:${PATH}"
        export PATH
        echo "toolchain: ${XTENSA_GCC}/xtensa-esp32s3-elf-gcc" >&2
        return 0
    fi

    if command -v xtensa-esp32s3-elf-gcc >/dev/null 2>&1; then
        echo "toolchain: $(command -v xtensa-esp32s3-elf-gcc)" >&2
        return 0
    fi

    if [ -f "${HOME}/export-esp.sh" ]; then
        # shellcheck disable=SC1091
        . "${HOME}/export-esp.sh"
        if command -v xtensa-esp32s3-elf-gcc >/dev/null 2>&1; then
            echo "toolchain: $(command -v xtensa-esp32s3-elf-gcc)" >&2
            return 0
        fi
    fi

    # Where espup and the ESP-IDF installer put it. The newest version wins, which is what the
    # glob order gives for names that share the `esp-` prefix.
    found=""
    for base in "${HOME}/.rustup/toolchains/esp/xtensa-esp-elf" \
        "${HOME}/.espressif/tools/xtensa-esp-elf"; do
        [ -d "$base" ] || continue
        for candidate in "$base"/*/xtensa-esp-elf/bin; do
            [ -x "${candidate}/xtensa-esp32s3-elf-gcc" ] && found="$candidate"
        done
    done

    if [ -n "$found" ]; then
        PATH="${found}:${PATH}"
        export PATH
        echo "toolchain: ${found}/xtensa-esp32s3-elf-gcc" >&2
        return 0
    fi

    echo "toolchain: no Xtensa GCC; install it with 'espup install', or set XTENSA_GCC" >&2
    return 1
}
