#!/usr/bin/env python3
"""Vectors for tb_center_lift: REFRESH's snapshot ratio on q0 residues.

Golden model (exact, Python integers): x in [0, q0) is centred into
(-q0/2, q0/2], then y = floor((x * mul + 2^(s-1)) / 2^s) (no bias when s = 0),
and the snapshot writes y mod q0. mul = 2^20 + M and s = min(20 - e, 67) as
fhe_top drives them; the clamp is checked here to change no result.

Writes <out>/cases.hex ({mul[20:0], shift[6:0]} per case), <out>/in.hex and
<out>/exp.hex (N words per case) and prints the case count.
"""
import random
import sys

Q0 = 70368593182721              # 2^46 - 9 * 2^24 + 1
assert Q0 == (1 << 46) - 9 * (1 << 24) + 1


def golden(x, mul, s):
    xc = x - Q0 if x > Q0 >> 1 else x
    y = (xc * mul + ((1 << (s - 1)) if s else 0)) >> s      # >> floors
    return y % Q0


def drive(m, e):
    """What fhe_top drives for REFRESH_RATIO = (M, e); e <= 20."""
    return (1 << 20) + m, min(20 - e, 67)


def main():
    out, logn = sys.argv[1], int(sys.argv[2])
    n = 1 << logn
    rng = random.Random(0x5eed)
    h = Q0 >> 1
    edges = [0, 1, 2, 3, 5, h - 1, h, h + 1, h + 2, Q0 - 1, Q0 - 2, Q0 - 3,
             1 << 20, Q0 - (1 << 20), (1 << 45) - 1, Q0 - (1 << 45) + 1]
    ratios = [
        (0, 0),                   # r = 1: identity
        (0, -1),                  # r = 1/2
        (1 << 19, 0),             # r = 1.5 (h wraps)
        (0, 20),                  # r = 2^20 (most values wrap)
        ((1 << 20) - 1, 20),      # largest r: mul = 2^21 - 1, s = 0
        ((1 << 20) - 1, 19),      # s = 1
        (12345, -26),             # s = 46
        (0, -46),                 # s = 66
        ((1 << 20) - 1, -46),     # s = 66, largest product
        (0, -47),                 # s = 67: everything rounds to 0 or +-1
        ((1 << 20) - 1, -47),
        (0, -48),                 # s = 68, clamped to 67
        ((1 << 20) - 1, -128),    # s = 148, clamped
        (1, 0),                   # smallest M step
        (577618, 18),             # s = 2: x below gives y = -q0, written as 0
    ]
    # Inputs a case must contain: a negative quotient that is a nonzero
    # multiple of q0 (the write stage must give 0, not q0).
    forced = {(577618, 18): [70368420094902]}
    ratios += [(rng.randrange(1 << 20), rng.randrange(-60, 21)) for _ in range(18)]
    cases, ins, exps = [], [], []
    for m, e in ratios:
        mul, s = drive(m, e)
        fixed = edges + forced.get((m, e), [])
        xs = fixed + [rng.randrange(Q0) for _ in range(n - len(fixed))]
        # Near the rounding boundary: x * mul = k * 2^s +- small.
        for i in range(len(fixed), min(len(fixed) + 24, n)):
            if s:
                k = rng.randrange(-(1 << 44), 1 << 44)
                t = k * (1 << s) + (1 << (s - 1)) + rng.randrange(-2, 3)
                xc = t // mul
                if -h <= xc <= h:
                    xs[i] = xc % Q0
        rng.shuffle(xs)
        ys = [golden(x, mul, s) for x in xs]
        # The clamp at 67 changes nothing: a true shift past 67 rounds to 0 too.
        true_s = 20 - e
        if true_s != s:
            assert ys == [golden(x, mul, true_s) for x in xs]
        cases.append(mul << 7 | s)
        ins += xs
        exps += ys
    with open(f'{out}/cases.hex', 'w') as f:
        f.writelines(f'{c:07x}\n' for c in cases)
    with open(f'{out}/in.hex', 'w') as f:
        f.writelines(f'{x:014x}\n' for x in ins)
    with open(f'{out}/exp.hex', 'w') as f:
        f.writelines(f'{y:014x}\n' for y in exps)
    print(len(cases))


if __name__ == '__main__':
    main()
