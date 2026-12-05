# EBAZ4203 project: notes for coding agents

Read `README.md` and `docs/` first; `docs/troubleshooting.md` holds the hard-won lessons.

## Commands

- `.\dev.ps1 doctor | sim | build [-Ila] | apps | boot | test | sh | run | jtag | stream | regs | pico | backup`
- `.\dev.ps1 test` is the hardware regression (needs our Linux on the board). Run it after any change
  that reaches the board, and `.\dev.ps1 sim` before every `build`.

## Rules

- **Never write the board's NAND** (no `nand write/erase`, no `flash_erase`/`nandwrite` on the board)
  without the user's explicit go-ahead. Everything is loaded into RAM.
- `backup/` is the only copy of the factory NAND: never modify or delete it.
- `dist/` is generated output; anything in it may be rebuilt. Sources live everywhere else.
- Source is versioned in the private GitHub repository. Keep generated output, local settings and
  factory NAND backups out of Git; see `.gitignore`.
- Vivado must run from a local directory (`%LOCALAPPDATA%\EBAZ4203`), never on the UNC share.
- The build refuses bitstreams that miss timing. Fix the path, do not relax the check.
- After JTAG sessions the CPUs carry reset vector catch; reboot the board only through `tools\ebaz.py`
  (it clears DBGVCR first) or `.\dev.ps1 jtag reset`.
- Use `tools\xvcd.py` as the XVC server, never the upstream `xvcd-pico.exe`.
- The board's services have no authentication; never route the board link to another network.
- The user's wiring is soldered: adapt firmware and software, do not ask to move wires.

## Conventions

- RTL blocks hang off the register bus in `platform/rtl/ebaz_pl.v` (`wr/wa/wd`, `rd` two cycles after
  `ra`); document registers in the file header and in `docs/registers.md`, mirror them in `apps/ebaz_pl.h`.
- New behaviour gets a self-checking test in `platform/sim/tb_ebaz_pl.v`.
- Board programs are C in `apps/`, compiled by `tools/ebaz.py` (Zig, static ARM musl).
- Keep docs factual: mark what is verified on hardware vs. only simulated vs. candidate.
