#!/usr/bin/env python3
"""Synthetic DWARF 5 verification for ENTRY-REGISTER (7), AT-ENTRY-REGISTER (8),
and DW_TAG_call_site / DW_TAG_call_site_parameter in Coil's DWARF emitter.

Builds a small Loom test driver against src/compiler, feeds synthetic Traced
location tables (how = 7 and how = 8, with bare register, byte offset, vector
register, retell steps, and loclist transitions) plus CallSite / CallParam
entries to rewrite.debuginfo::debug_sections, writes real Mach-O arm64 and
ELF x86_64 objects, and verifies them with llvm-dwarfdump.

    dwarf-entry-values.py [COMPILER]
"""
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[2]
PACKAGE = ROOT / "src" / "compiler"
COMPILER = Path(sys.argv[1] if len(sys.argv) > 1 else ROOT / "src/compiler/build/release/rewrite").resolve()
DWARFDUMP = os.environ.get("DWARFDUMP") or (
    "/opt/homebrew/opt/llvm/bin/llvm-dwarfdump"
    if Path("/opt/homebrew/opt/llvm/bin/llvm-dwarfdump").is_file()
    else shutil.which("llvm-dwarfdump")
)

DRIVER = r"""
use rewrite.debuginfo as debuginfo;
use rewrite.lower *;
use rewrite.model *;
use rewrite.types *;
use rewrite.diag *;
use rewrite.macho as macho;
use rewrite.elf as elf;
use rewrite.native (unit_image);
use rewrite.host (write_bytes_file);
use native.cir as cir;
use native-backend.rt.image as image;
use dwarf.rt as dw;
use object.rt as objects;

fn push_row(located: List[i64], mark: i64, from_byte: i64, bytes: i64, start_pc: i64, end_pc: i64, how: i64, where_: i64, plus: i64) {
  located.push(mark);
  located.push(from_byte);
  located.push(bytes);
  located.push(start_pc);
  located.push(end_pc);
  located.push(how);
  located.push(where_);
  located.push(plus);
}

fn make_var(name: Text, ty: Type, param: bool) -> DebugVar {
  DebugVar {
    name: name, arrives: -1, ty: ty, slot: -1, at: loom::null_syntax(),
    start: 0, end: -1, param: param, follow: -1, constant: None, outer: -1, body: -1
  }
}

fn make_lowered(sym: i64, name: Text, at: Syntax, vars: List[DebugVar]) -> Lowered {
  Lowered {
    symbol: sym, body: loom::raw(`cir/Func::new`()), name: name, results: List[i64](),
    machine: "", returns: true, trampoline: None, inline: "", section: "",
    at: at, vars: vars, result_flags: 0, c_results: Map[i64, i64](),
    nonnull: Map[i64, bool](), nonnull_calls: Map[i64, List[i64]](),
    follow: List[i64](), trail: no_trail(), convention: "C",
    conventions: Map[i64, CallConvention](), thread_local: -1
  }
}

fn emit_synthetic(arch: Text, os: Text, format: Text, out_path: Text) {
  let u = new_unit();
  u.arch = arch;
  u.os = os;
  u.debug = true;
  u.unwound = false;
  u.debug_name = "synthetic.coil";
  u.debug_dir = "/tmp";
  let sid = add_source(u.sources, "synthetic.coil", "(callee)\n(caller)\n");
  let forms = match read_located(u.sources, sid) { Ok(xs) => xs, Err(_) => List[Syntax]() };
  let callee_at = forms[0];
  let caller_at = forms[1];

  let callee_sym = symbol_id(u, "synthetic.callee") as i64;
  let caller_sym = symbol_id(u, "synthetic.caller") as i64;
  u.external.set_at(callee_sym, false);
  u.external.set_at(caller_sym, false);

  let i64_ty = TInt(64, true);
  let i32_ty = TInt(32, true);
  let f64_ty = TFloat(64);

  // Callee parameters covering ENTRY-REGISTER (7) and AT-ENTRY-REGISTER (8) variants:
  //   0: bare_entry      - how=7, reg=1, plus=0 (DW_OP_entry_value(DW_OP_reg...), DW_OP_stack_value)
  //   1: shifted_entry   - how=7, reg=2, plus=4 (DW_OP_entry_value(DW_OP_reg...), DW_OP_constu 0x20, DW_OP_shr, DW_OP_stack_value)
  //   2: vec_entry       - how=7, reg=32, plus=0 (DW_OP_entry_value(DW_OP_regx 64 / DW_OP_reg17), DW_OP_stack_value)
  //   3: stepped_entry   - how=7 | (1 << 8), reg=0, steps=[1, 1, 42] (+42)
  //   4: mem_entry       - how=8, reg=3, plus=0 (DW_OP_entry_value(DW_OP_reg...))
  //   5: mem_entry_plus  - how=8, reg=7, plus=16 (DW_OP_entry_value(DW_OP_reg...), DW_OP_consts +16, DW_OP_plus)
  //   6: range_entry     - loclist: [0, 8) how=1 reg=0, [8, 16) how=7 reg=0
  let callee_vars = List[DebugVar]();
  callee_vars.push(make_var("bare_entry", i64_ty, true));
  callee_vars.push(make_var("shifted_entry", i32_ty, true));
  callee_vars.push(make_var("vec_entry", f64_ty, true));
  callee_vars.push(make_var("stepped_entry", i64_ty, true));
  callee_vars.push(make_var("mem_entry", i64_ty, true));
  callee_vars.push(make_var("mem_entry_plus", i64_ty, true));
  callee_vars.push(make_var("range_entry", i64_ty, true));
  let callee_l = make_lowered(callee_sym, "synthetic.callee", callee_at, callee_vars);
  u.funcs.push(callee_l);

  let caller_vars = List[DebugVar]();
  caller_vars.push(make_var("x", i64_ty, true));
  let caller_l = make_lowered(caller_sym, "synthetic.caller", caller_at, caller_vars);
  u.funcs.push(caller_l);

  // Synthetic located table for callee (code size = 16 bytes)
  let steps = List[i64]();
  // step run at index 0 (referenced as steps_of = 1): 1 step, PLUS (1) by 42
  steps.push(1);
  steps.push(1);
  steps.push(42);

  let located = List[i64]();
  let m0 = origin_mark(callee_sym, local_mark | 0);
  let m1 = origin_mark(callee_sym, local_mark | 1);
  let m2 = origin_mark(callee_sym, local_mark | 2);
  let m3 = origin_mark(callee_sym, local_mark | 3);
  let m4 = origin_mark(callee_sym, local_mark | 4);
  let m5 = origin_mark(callee_sym, local_mark | 5);
  let m6 = origin_mark(callee_sym, local_mark | 6);

  push_row(located, m0, 0, 8, 0, 16, 7, 1, 0);
  push_row(located, m1, 0, 4, 0, 16, 7, 2, 4);
  push_row(located, m2, 0, 8, 0, 16, 7, 32, 0);
  push_row(located, m3, 0, 8, 0, 16, 7 | (1 << 8), 0, 0);
  push_row(located, m4, 0, 8, 0, 16, 8, 3, 0);
  push_row(located, m5, 0, 8, 0, 16, 8, 7, 16);
  push_row(located, m6, 0, 8, 0, 8, 1, 0, 0);
  push_row(located, m6, 0, 8, 8, 16, 7, 0, 0);

  let callee_df = debuginfo::DebugFunction {
    lowered: callee_l, address: 0, size: 16,
    row_at: List[i64](), row_place: List[i64](),
    mark_value: List[i64](), mark_at: List[i64](), offsets: List[i64](),
    places: debuginfo::Places { follow: List[i64](), at: List[i64](), what: List[i64]() },
    frame: List[u8](),
    traced: Some(debuginfo::Traced {
      inlined: List[i64](), located: located, steps: steps,
      calls: List[debuginfo::CallSite]()
    })
  };

  // Synthetic calls for caller (code size = 24 bytes at address 16):
  //   1. Direct call to callee at pc=8 with a call_site_parameter (reg=0, value = entry_reg(0) + 10)
  //   2. External call at pc=16 (no call_origin)
  //   3. Tail call to callee at pc=20
  let caller_calls = List[debuginfo::CallSite]();
  let val_expr = List[u8]();
  unsafe {
    dw::entry_reg!(loom::lent(val_expr), 0);
    dw::plus!(loom::lent(val_expr), 10);
  }
  let call_params = List[debuginfo::CallParam]();
  call_params.push(debuginfo::CallParam { reg: 0, value: val_expr });
  caller_calls.push(debuginfo::CallSite { pc: 8, callee: callee_sym, tail: false, params: call_params });
  caller_calls.push(debuginfo::CallSite { pc: 16, callee: -1, tail: false, params: List[debuginfo::CallParam]() });
  caller_calls.push(debuginfo::CallSite { pc: 20, callee: callee_sym, tail: true, params: List[debuginfo::CallParam]() });

  let caller_df = debuginfo::DebugFunction {
    lowered: caller_l, address: 16, size: 24,
    row_at: List[i64](), row_place: List[i64](),
    mark_value: List[i64](), mark_at: List[i64](), offsets: List[i64](),
    places: debuginfo::Places { follow: List[i64](), at: List[i64](), what: List[i64]() },
    frame: List[u8](),
    traced: Some(debuginfo::Traced {
      inlined: List[i64](), located: List[i64](), steps: List[i64](),
      calls: caller_calls
    })
  };

  let fns = List[debuginfo::DebugFunction]();
  fns.push(callee_df);
  fns.push(caller_df);

  // Build minimal image with two dummy code blobs (16 bytes + 24 bytes).
  let own im = unit_image(u);
  let code0 = List[u8]();
  for _ in 0..16 { code0.push(0 as u8); }
  let code1 = List[u8]();
  for _ in 0..24 { code1.push(0 as u8); }
  let empty = List[i64]();
  unsafe {
    image::add_function!(loom::at(im), callee_sym, loom::items(code0), loom::items(empty), loom::items(empty), loom::items(empty), 4);
    image::add_function!(loom::at(im), caller_sym, loom::items(code1), loom::items(empty), loom::items(empty), loom::items(empty), 4);
  }

  let sections = debuginfo::debug_sections(u.sources, u, fns, u.debug_name, u.debug_dir, format);
  let own out_bytes = unsafe {
    let bytes = if format == "elf" {
      objects::piece!(sections, objects::CODE, callee_sym, 0, 4, ".text.");
      objects::piece!(sections, objects::CODE, caller_sym, 16, 4, ".text.");
      objects::divide!(sections, loom::value(im));
      elf::write(loom::value(im), loom::deref(sections), loom::heap())
    } else {
      macho::write(loom::value(im), loom::deref(sections), loom::heap())
    };
    own loom::bytes_of(bytes)
  };
  let _ = write_bytes_file(out_path, out_bytes);
}

fn main() -> i64 {
  emit_synthetic("aarch64", "darwin", "macho", "__OUT_A64__");
  emit_synthetic("x86_64", "linux", "elf", "__OUT_X64__");
  0
}
"""


def run_dwarfdump(obj: Path, expected: list[str], label: str) -> str:
    assert DWARFDUMP, "llvm-dwarfdump not found"
    verified = subprocess.run([DWARFDUMP, "--verify", str(obj)], capture_output=True, text=True, check=False)
    print(f"=== verify {label} ({obj}) ===")
    print(verified.stdout, end="")
    if verified.stderr:
        print(verified.stderr, end="")
    assert verified.returncode == 0, f"{label}: llvm-dwarfdump --verify failed"

    dumped = subprocess.run(
        [DWARFDUMP, "--debug-info", "--debug-loclists", str(obj)],
        capture_output=True, text=True, check=True,
    )
    text = dumped.stdout
    missing = [pat for pat in expected if pat not in text]
    if missing:
        print(text)
        raise AssertionError(f"{label}: missing expected DWARF patterns:\n  " + "\n  ".join(missing))
    return text


def main() -> None:
    env = dict(os.environ, COIL_STDLIB=str(ROOT / "src" / "stdlib"))
    with tempfile.TemporaryDirectory(prefix="coil-dwarf-ev-") as tmp:
        driver = Path(tmp) / "dwarf_synth_test.loom"
        exe = Path(tmp) / "dwarf_synth_test"
        out_a64 = Path(tmp) / "coil_synth_a64.o"
        out_x64 = Path(tmp) / "coil_synth_x64.o"
        driver.write_text(DRIVER.replace("__OUT_A64__", str(out_a64)).replace("__OUT_X64__", str(out_x64)))
        built = subprocess.run(
            [str(COMPILER), "build", str(driver), "-o", str(exe)],
            cwd=PACKAGE, env=env, capture_output=True, text=True, timeout=600,
        )
        assert built.returncode == 0, f"failed to build driver:\n{built.stdout}{built.stderr}"
        ran = subprocess.run([str(exe)], capture_output=True, text=True, timeout=120)
        assert ran.returncode == 0, f"driver failed:\n{ran.stdout}{ran.stderr}"

        a64_out = run_dwarfdump(
            out_a64,
            [
                "DW_OP_entry_value(DW_OP_reg1 W1), DW_OP_stack_value",
                "DW_OP_entry_value(DW_OP_reg2 W2), DW_OP_constu 0x20, DW_OP_shr, DW_OP_stack_value",
                "DW_OP_entry_value(DW_OP_regx B0), DW_OP_stack_value",
                "DW_OP_entry_value(DW_OP_reg0 W0), DW_OP_consts +42, DW_OP_plus, DW_OP_stack_value",
                "DW_AT_location\t(DW_OP_entry_value(DW_OP_reg3 W3))",
                "DW_AT_location\t(DW_OP_entry_value(DW_OP_reg7 W7), DW_OP_consts +16, DW_OP_plus)",
                "[0x0000000000000000, 0x0000000000000008): DW_OP_reg0 W0",
                "[0x0000000000000008, 0x0000000000000010): DW_OP_entry_value(DW_OP_reg0 W0), DW_OP_stack_value",
                "DW_AT_call_all_calls\t(true)",
                "DW_TAG_call_site",
                "DW_TAG_call_site_parameter",
                "DW_AT_call_value\t(DW_OP_entry_value(DW_OP_reg0 W0), DW_OP_consts +10, DW_OP_plus)",
                "DW_AT_call_tail_call\t(true)",
            ],
            "aarch64-apple-darwin Mach-O",
        )
        x64_out = run_dwarfdump(
            out_x64,
            [
                "DW_OP_entry_value(DW_OP_reg2 RCX), DW_OP_stack_value",
                "DW_OP_entry_value(DW_OP_reg1 RDX), DW_OP_constu 0x20, DW_OP_shr, DW_OP_stack_value",
                "DW_OP_entry_value(DW_OP_reg17 XMM0), DW_OP_stack_value",
                "DW_OP_entry_value(DW_OP_reg0 RAX), DW_OP_consts +42, DW_OP_plus, DW_OP_stack_value",
                "DW_AT_location\t(DW_OP_entry_value(DW_OP_reg3 RBX))",
                "DW_AT_location\t(DW_OP_entry_value(DW_OP_reg5 RDI), DW_OP_consts +16, DW_OP_plus)",
                "[0x0000000000000000, 0x0000000000000008): DW_OP_reg0 RAX",
                "[0x0000000000000008, 0x0000000000000010): DW_OP_entry_value(DW_OP_reg0 RAX), DW_OP_stack_value",
                "DW_AT_call_all_calls\t(true)",
                "DW_TAG_call_site",
                "DW_TAG_call_site_parameter",
                "DW_AT_call_value\t(DW_OP_entry_value(DW_OP_reg0 RAX), DW_OP_consts +10, DW_OP_plus)",
                "DW_AT_call_tail_call\t(true)",
            ],
            "x86_64-unknown-linux-gnu ELF",
        )
        print("=== arm64 llvm-dwarfdump ===")
        print(a64_out)
        print("=== x86_64 llvm-dwarfdump ===")
        print(x64_out)
        print("dwarf-entry-values: PASS")


if __name__ == "__main__":
    main()
