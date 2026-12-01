#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 emmtrix Technologies GmbH
# SPDX-License-Identifier: Apache-2.0

"""Write a dense RAM image for ecpbram: one 32-bit hex word per line for
every word of the RAM. The input is a firmware hex from
`objcopy -O verilog --verilog-data-width=4` (word addresses after '@');
without one, the image is all zeros."""

import argparse
import sys


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--words", type=int, required=True, help="RAM depth in 32-bit words")
    parser.add_argument("--firmware", help="firmware hex (objcopy -O verilog --verilog-data-width=4)")
    parser.add_argument("output")
    args = parser.parse_args()

    mem = [0] * args.words
    if args.firmware:
        addr = 0
        with open(args.firmware) as f:
            for tok in f.read().split():
                if tok.startswith("@"):
                    addr = int(tok[1:], 16)
                    continue
                if addr >= args.words:
                    print(f"{args.firmware}: byte address 0x{addr * 4:x} is beyond the "
                          f"{args.words * 4}-byte RAM", file=sys.stderr)
                    return 1
                mem[addr] = int(tok, 16)
                addr += 1

    with open(args.output, "w") as f:
        f.writelines(f"{w:08x}\n" for w in mem)
    return 0


if __name__ == "__main__":
    sys.exit(main())
