# Answered

A fixture with a question and the run that answers it.

view:      question
target:    stm32f4 discovery
expected:  the oscillator starts within 2 ms of reset

One run, on the bench:

view:      bench
verdict:   pass
target:    nrf52840-dk
toolchain: arm-none-eabi-gcc 13.2.0
commit:    abc123
command:   make flash run
expected:  the oscillator starts within 2 ms of reset
observed:  the oscillator starts at 1.4 ms
answers:   question
