# Open issues: Coil

Written 2026-12-24 (updated 2026-12-25). **[ran]**: tried that evening. **[measured]**: from that day's handoffs in `~/handoffs-2026-12-24/`. **[old]**: from earlier notes, not checked again. Delete an entry when it is fixed.

The pad `coil-bugs` has the reproductions. The native backend's own issues are in `coil-stogir-declarative/ISSUES.md`. The Loom conversion isn't part of this list.

## Bugs

- **Packed structs on x86-64 Linux:** gcc and clang disagree on some of at most 16 bytes. Coil follows gcc, so clang-built libraries read them wrong. Chosen on purpose.

## Performance

- **`coil check` on high-level-lang** [old, 4 December]: 37 s and 3.8 GB (blocked on `../hl` still using retired `(reader-provider ...)` declarations).

## Missing

- **Native backend** for Windows and bare RISC-V 32: these go through LLVM.
- **Native ARM and Thumb:** no debug information, machine code or pinned conventions, and nothing above `-O1`.
