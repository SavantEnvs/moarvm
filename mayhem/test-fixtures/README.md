`nqp-stage0/` holds the NQP compiler's bootstrap bytecode (`src/vm/moar/stage0/*.moarvm` from
https://github.com/Raku/nqp at commit d67f7b44706c7eea8ec6c7e27aa587376318ff7d). `mayhem/test.sh` runs
the NQP compiler on the oracle `moar` to evaluate small programs with known output; the bytecode is
produced by nqp's own build and only consumed here.
