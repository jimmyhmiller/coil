"""other-layout.py STATE OUT: STATE (coil build --emit-state) as another build of the compiler would have written it.
Its image's digest of the runtime's layouts (loom.image: runtime-layout) is another number, and the digest of the
image is what it then is (loom.rt: digest-words), in as many bytes."""
import re, struct, sys

data = open(sys.argv[1], "rb").read()
at = [m for m in re.finditer(rb"image (\d+) (\d+)\n", data) if m.end() + int(m[1]) == len(data)][0]
image = bytearray(data[at.end():])
image[104] ^= 1
h, mask = 1469598103934665603, (1 << 64) - 1
whole = len(image) // 8 * 8
for (w,) in struct.iter_unpack("<Q", bytes(image[:whole])):
    h = ((h ^ w) * 1099511628211) & mask
for b in image[whole:]:
    h = ((h ^ b) * 1099511628211) & mask
digest = str(h & ((1 << 63) - 1)).encode()
open(sys.argv[2], "wb").write(data[:at.start()] + b"image " + at[1] + b" " + digest + b"\n" + image)
