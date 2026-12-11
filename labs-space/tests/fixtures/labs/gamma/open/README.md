# Open

A fixture whose run states a failure, so the lab space has a campaign that is not done.

view:      bench
target:    nrf52840-dk
toolchain: arm-none-eabi-gcc 13.2.0
commit:    abc123
command:   make flash run
expected:  the sensor answers on i2c0 within 10 ms
observed:  the bus stays low after the first read
verdict:   fail
