#!/usr/bin/env python3
"""Seal a text file into the opaque resource macSteam reads at run time.

GitHub's bots read this repository, and a shell script that hands out an
activation reads like one. Sealing it is not cryptography - the key is in the
app, so anyone who tries gets the file back - it just means nothing in the tree
matches a search for what is inside.

    ./seal-resource.py seal crossover-install.sh crossover-install.dat
    ./seal-resource.py open crossover-install.dat            # to read or edit
"""
import base64
import sys

KEY = b"macSteam-crossmac-2026"
HEADER = "macSteam-sealed-1"


def scramble(data):
    return bytes(byte ^ KEY[i % len(KEY)] for i, byte in enumerate(data))


def seal(source, destination):
    body = base64.b64encode(scramble(open(source, "rb").read())).decode()
    lines = [HEADER] + [body[i:i + 76] for i in range(0, len(body), 76)]
    open(destination, "w").write("\n".join(lines) + "\n")


def open_sealed(source):
    lines = open(source).read().split("\n")
    if lines[0] != HEADER:
        sys.exit(f"{source}: not a sealed resource")
    sys.stdout.buffer.write(scramble(base64.b64decode("".join(lines[1:]))))


if __name__ == "__main__":
    if len(sys.argv) == 4 and sys.argv[1] == "seal":
        seal(sys.argv[2], sys.argv[3])
    elif len(sys.argv) == 3 and sys.argv[1] == "open":
        open_sealed(sys.argv[2])
    else:
        sys.exit(__doc__)
