# Roadmap

Work planned for a release cycle. What has shipped is in `CHANGELOG.md`.

## Next release (after 0.10.0)

- **32-bit ARM builds.** `zig build -Dtarget=arm-linux-gnueabihf` fails for `sh` and
  `util-unix`: 64-bit values are used where `usize` is 32 bits (`src/lib/sh/history.zig`,
  `src/lib/sh/builtins/printf.zig`, `src/lib/sh/readline/vi.zig`, `src/sys.zig`), and the
  `lseek` wrapper in Zig's `std.os.linux` does not compile there, so that call needs another
  way. Seen on 2026-12-24; the failure predates 0.10.0. Done when both build and the target
  is in the cross builds of `.github/workflows/ci.yml`.
