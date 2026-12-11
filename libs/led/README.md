# led

A checkpoint language for bare-metal LEDs.

Needs nothing beyond a target that can set three bits or one colour. Takes a pattern and a colour,
and calls the board's own setter. It does not own a timer or a pin.

Pairs with any board that implements the two traits. Two runs of the same image light it the same
way.
