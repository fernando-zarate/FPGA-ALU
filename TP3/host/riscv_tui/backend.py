"""Board transactions and a synthetic but architecturally faithful pipeline model.

The Demo reproduces the TP3 RV64 semantics (forwarding, one load-use stall,
two-slot flush, HALT drain, byte-addressed little-endian memory) so the TUI can
demonstrate hazards without hardware. It is not timing/RTL validation.
"""

import time

import serial

from .assembler import HALT_WORD, assemble, disassemble
from .initial import MASK, validate_initial_registers
from .protocol import (CommandRejected, INITIAL_NACKS, Snapshot, Status,
                       Telemetry, UART)

SAMPLE = ("# Forwarding, store, load-use, taken branch and HALT\n"
          "ADDI x1, x0, 7\n"
          "ADDI x2, x0, 5\n"
          "ADD  x3, x1, x2\n"
          "SW   x3, 0(x0)\n"
          "LW   x4, 0(x0)\n"
          "ADDI x4, x4, 1\n"
          "BEQ  x0, x0, done\n"
          "ADDI x5, x0, 99\n"
          "done:\n"
          "ADD  x6, x4, x1\n"
          "HALT\n")


def validate_words(words: list[int]) -> None:
    if not 1 <= len(words) <= 64 or any(
            not 0 <= word <= 0xFFFFFFFF or disassemble(word) is None for word in words):
        raise ValueError("Upload requires 1..64 valid RV64 instruction words")


class Board:
    def __init__(self, port: str, baud: int = 9600, allow_upload: bool = False):
        self.port_name = port
        self.baud = baud
        self.allow_upload = allow_upload
        self.uart: UART | None = None
        self.running: bool | None = None

    def connect(self) -> None:
        self.uart = UART(serial.Serial(
            self.port_name, self.baud, bytesize=serial.EIGHTBITS,
            parity=serial.PARITY_NONE, stopbits=serial.STOPBITS_ONE,
            timeout=0.1, write_timeout=2,
        ))
        self.running = None  # Opening a port sends no debug commands.

    def snapshot(self) -> Snapshot:
        self.uart.command(0)
        self.running = False
        return self.uart.dump()

    def step(self) -> Snapshot:
        self.uart.command(0)
        self.running = False
        self.uart.command(3)
        return self.uart.dump()

    def status(self) -> Status:
        return self.uart.status()

    def telemetry(self) -> Telemetry:
        return self.uart.telemetry()

    def run(self) -> None:
        self.uart.command(4)
        self.running = True

    def reset(self) -> Snapshot:
        self.uart.command(1)
        self.running = False
        return self.snapshot()

    def require_hardware_writes(self) -> None:
        if not self.allow_upload:
            raise ValueError("Hardware writes blocked: physical board validation pending; experimental opt-in required")

    def initialize(self, initial: dict[int, int]) -> Snapshot:
        initial = validate_initial_registers(initial)
        self.require_hardware_writes()
        self.uart.command(0)
        self.running = False
        self.uart.command(1)
        for index, value in initial.items():
            self.uart.initialize_register(index, value)
        return self.snapshot()

    def upload(self, words: list[int], initial: dict[int, int] | None = None) -> Snapshot:
        validate_words(words)  # Entire program must pass before any command/write.
        initial = validate_initial_registers(initial)
        self.require_hardware_writes()
        self.uart.command(0)
        self.running = False
        self.uart.command(1)
        for index in range(64):
            word = words[index] if index < len(words) else 0
            self.uart.command(2, bytes([index * 4]) + word.to_bytes(4, "big"), ack=0xAA)
        self.uart.command(1)  # Last reset MUST precede every initial register write.
        for index, value in initial.items():
            self.uart.initialize_register(index, value)
        return self.snapshot()

    def close(self, pause: bool = True) -> None:
        if self.uart is not None:
            try:
                if pause:
                    self.uart.command(0)
            finally:
                self.uart.port.close()
                self.uart = None
                self.running = None


# ---------------------------------------------------------------------------
# Synthetic but architecturally faithful five-stage model.
# ---------------------------------------------------------------------------

def _decode(word: int) -> dict | None:
    word &= 0xFFFFFFFF
    if word == HALT_WORD:
        return {"halt": True}
    op = word & 0x7F
    rd = word >> 7 & 31
    f3 = word >> 12 & 7
    rs1 = word >> 15 & 31
    rs2 = word >> 20 & 31
    f7 = word >> 25 & 127

    def s(v, b):
        return v - (1 << b) if v & (1 << (b - 1)) else v

    def imm_i():
        return s(word >> 20, 12)

    def imm_s():
        return s((f7 << 5) | (rd & 0x1F), 12)

    def imm_b():
        o = ((word >> 31 & 1) << 12) | ((word >> 25 & 0x3F) << 5) | ((word >> 8 & 0xF) << 1) | ((word >> 7 & 1) << 11)
        return s(o, 13)

    def imm_u():
        return (word >> 12 & 0xFFFFF) << 12

    def imm_j():
        o = ((word >> 31 & 1) << 20) | ((word >> 12 & 0xFF) << 12) | ((word >> 20 & 1) << 11) | ((word >> 21 & 0x3FF) << 1)
        return s(o, 21)

    d = {"halt": False, "rd": rd, "rs1": rs1, "rs2": rs2, "f3": f3, "f7": f7,
         "uses_rs1": False, "uses_rs2": False, "alu_src": False, "reg_write": False,
         "mem_write": False, "mem_to_reg": False, "is_load": False, "is_branch": False,
         "jal": False, "jalr": False, "lui": False, "imm": 0, "alu_func": f3,
         "op": "add"}
    if op == 0x33:
        d.update(uses_rs1=True, uses_rs2=True, reg_write=True, op=("sub" if f7 == 0x20 and f3 == 0 else
               "sll" if f3 == 1 else "srl" if f3 == 5 and f7 == 0 else "sra" if f3 == 5 else
               "slt" if f3 == 2 else "sltu" if f3 == 3 else "xor" if f3 == 4 else
               "or" if f3 == 6 else "and" if f3 == 7 else "add"))
        return d
    if op == 0x13:
        d.update(uses_rs1=True, reg_write=True, alu_src=True, imm=imm_i())
        if f3 == 0: d["op"] = "add"
        elif f3 == 1: d["op"] = "sll"; d["imm"] &= 0x3F
        elif f3 == 2: d["op"] = "slt"
        elif f3 == 3: d["op"] = "sltu"
        elif f3 == 4: d["op"] = "xor"
        elif f3 == 5: d["op"] = "sra" if f7 == 0x20 else "srl"; d["imm"] &= 0x3F
        elif f3 == 6: d["op"] = "or"
        elif f3 == 7: d["op"] = "and"
        else: return None
        return d
    if op == 0x37:
        d.update(reg_write=True, alu_src=True, lui=True, imm=imm_u(), op="add")
        return d
    if op == 0x03:
        if f3 not in (0, 1, 2, 4, 5): return None
        d.update(uses_rs1=True, reg_write=True, alu_src=True, is_load=True, mem_to_reg=True,
                 imm=imm_i(), ld=("lb" if f3 == 0 else "lh" if f3 == 1 else "lw" if f3 == 2 else
                                   "lbu" if f3 == 4 else "lhu"))
        return d
    if op == 0x23:
        if f3 not in (0, 1, 2): return None
        d.update(uses_rs1=True, uses_rs2=True, alu_src=True, mem_write=True, imm=imm_s(),
                 st=("sb" if f3 == 0 else "sh" if f3 == 1 else "sw"))
        return d
    if op == 0x63:
        if f3 not in (0, 1): return None
        d.update(uses_rs1=True, uses_rs2=True, is_branch=True, imm=imm_b(), op=("beq" if f3 == 0 else "bne"))
        return d
    if op == 0x6F:
        d.update(reg_write=True, jal=True, imm=imm_j(), op="add")
        return d
    if op == 0x67:
        if f3 != 0: return None
        d.update(uses_rs1=True, reg_write=True, jalr=True, alu_src=True, imm=imm_i(), op="add")
        return d
    return None


def _alu(op: str, a: int, b: int) -> tuple[int, bool]:
    a &= MASK
    b &= MASK
    if op == "add": r = (a + b) & MASK
    elif op == "sub": r = (a - b) & MASK
    elif op == "sll": r = (a << (b & 0x3F)) & MASK
    elif op == "srl": r = a >> (b & 0x3F)
    elif op == "sra":
        shift = b & 0x3F
        r = a >> shift
        if a >> 63:
            r |= ((1 << shift) - 1) << (64 - shift) if shift else 0
    elif op == "slt": r = 1 if (a - (1 << 64) if a >> 63 else a) < (b - (1 << 64) if b >> 63 else b) else 0
    elif op == "sltu": r = 1 if a < b else 0
    elif op == "xor": r = a ^ b
    elif op == "or": r = a | b
    elif op == "and": r = a & b
    else: r = (a + b) & MASK
    return r, r == 0


class Demo:
    allow_upload = True

    def __init__(self):
        self.running = False
        self.started = 0.0
        self.imem = [w for w in (item.word for item in assemble(SAMPLE))] + [0] * (64 - len(assemble(SAMPLE)))
        self._reset()
        self.registers[1:3] = [7, 5]

    def _reset(self):
        self.registers = [0] * 32
        self.memory = bytearray(1024)
        self.pc = 0
        self.pcs = [0] * 5
        self.if_id = None
        self.id_ex = None
        self.ex_mem = None
        self.mem_wb = None
        self.stop_requested = False
        self.draining = False
        self.halted = False
        self.cycles = 0
        self.stalls = 0
        self.flushes = 0
        self.forwards = 0
        self.forward_a = 0
        self.forward_b = 0
        self.bypass_a = False
        self.bypass_b = False
        self.stall = False
        self.redirect = False
        self.misaligned = False
        self.initial_window = True

    def connect(self): self.running = False

    def _forward(self, rs, use):
        """EX/MEM then MEM/WB forwarding for one source; (value, source) or (None, 0)."""
        if not use:
            return None, 0
        if (self.ex_mem and self.ex_mem["reg_write"] and self.ex_mem["rd"] == rs
                and self.ex_mem["rd"] != 0 and not self.ex_mem.get("mem_to_reg")):
            return self.ex_mem["alu_result"], 1
        if (self.mem_wb and self.mem_wb["reg_write"] and self.mem_wb["rd"] == rs
                and self.mem_wb["rd"] != 0):
            return self.mem_wb["wb_data"], 2
        return None, 0

    def _cycle(self):
        self.initial_window = False
        if self.halted:
            return
        self.cycles += 1

        wb = self.mem_wb
        d = _decode(self.if_id[1]) if self.if_id else None
        id_pc = self.if_id[0] if self.if_id else 0

        # Load-use hazard: a load in EX whose rd the ID instruction uses.
        load_ex = bool(self.id_ex and self.id_ex.get("mem_to_reg") and self.id_ex["rd"] != 0)
        self.stall = bool(load_ex and d and not d["halt"] and
                          ((d.get("uses_rs1") and d["rs1"] == self.id_ex["rd"]) or
                           (d.get("uses_rs2") and d["rs2"] == self.id_ex["rd"])))

        # WB -> ID bypass (operand visible the same edge it commits).
        self.bypass_a = bool(wb and wb["reg_write"] and d and d.get("uses_rs1") and wb["rd"] == d["rs1"] != 0)
        self.bypass_b = bool(wb and wb["reg_write"] and d and d.get("uses_rs2") and wb["rd"] == d["rs2"] != 0)
        wb_val = wb["wb_data"] if wb else 0

        # WB commit.
        if wb and wb["reg_write"] and wb["rd"] != 0:
            self.registers[wb["rd"]] = wb["wb_data"]
        self.registers[0] = 0

        # MEM stage.
        new_mem_wb = None
        if self.ex_mem:
            e = self.ex_mem
            if e.get("mem_write"):
                self._store(e["alu_result"], e["store_data"], e["st"])
            load_data = self._load(e["alu_result"], e["ld"]) if e.get("mem_to_reg") else 0
            new_mem_wb = {"pc": e["pc"], "rd": e["rd"], "reg_write": e["reg_write"],
                          "mem_to_reg": e.get("mem_to_reg"),
                          "wb_data": load_data if e.get("mem_to_reg") else e["alu_result"]}

        # EX stage.
        redirect = False
        misaligned = False
        target = 0
        new_ex_mem = None
        self.forward_a = 0
        self.forward_b = 0
        if self.id_ex:
            e = self.id_ex
            rs1 = e.get("rs1")
            rs2 = e.get("rs2")
            a = self.registers[rs1] if rs1 is not None else 0
            b = self.registers[rs2] if rs2 is not None else 0
            if e.get("uses_rs1") and self.bypass_a:
                a = wb_val
                self.forward_a = 2
            if e.get("uses_rs2") and self.bypass_b:
                b = wb_val
                self.forward_b = 2
            fa, sa = self._forward(rs1, e.get("uses_rs1") and not self.bypass_a)
            fb, sb = self._forward(rs2, e.get("uses_rs2") and not self.bypass_b)
            if fa is not None:
                a = fa
                self.forward_a = sa
                self.forwards += 1
            if fb is not None:
                b = fb
                self.forward_b = sb
                self.forwards += 1
            jump = e.get("jal") or e.get("jalr")
            op_a = e["pc"] if jump else a
            op_b = 4 if jump else (e["imm"] if e["alu_src"] else b)
            alu_result, _ = _alu(e["op"], op_a, op_b)
            e["alu_result"] = alu_result
            e["operand_a"] = a
            e["operand_b"] = b
            store_data = b & 0xFFFFFFFF
            if e.get("is_branch"):
                take = (a == b) if e["op"] == "beq" else (a != b)
                if take:
                    target = (e["pc"] + e["imm"]) & MASK
                    redirect = True
            elif e.get("jal"):
                target = (e["pc"] + e["imm"]) & MASK
                redirect = True
            elif e.get("jalr"):
                target = ((a + e["imm"]) & MASK) & ~1
                redirect = True
            if redirect and target & 3:
                misaligned = True
                redirect = False
            new_ex_mem = {"pc": e["pc"], "rd": e["rd"], "reg_write": e["reg_write"] and not misaligned,
                          "mem_to_reg": e.get("mem_to_reg"), "mem_write": e.get("mem_write"),
                          "alu_result": alu_result, "store_data": store_data,
                          "operand_a": a, "operand_b": b,
                          "ld": e.get("ld"), "st": e.get("st")}
        self.redirect = redirect
        self.misaligned = misaligned
        if redirect:
            self.flushes += 1

        # Advance latches (EX/MEM and MEM/WB always advance on enabled cycle).
        self.mem_wb = new_mem_wb
        self.ex_mem = new_ex_mem

        # ID -> EX and IF -> ID.
        if self.stall:
            self.stalls += 1
            self.id_ex = None
            # front end holds: if_id unchanged, pc unchanged
        else:
            if redirect or misaligned:
                # both younger slots squashed
                self.id_ex = None
                self.if_id = None
            else:
                if self.if_id and d and not d["halt"]:
                    self.id_ex = {"pc": id_pc, "rd": d["rd"],
                                  "rs1": d["rs1"] if d.get("uses_rs1") else None,
                                  "rs2": d["rs2"] if d.get("uses_rs2") else None,
                                  "uses_rs1": d.get("uses_rs1"), "uses_rs2": d.get("uses_rs2"),
                                  "op": d["op"], "alu_src": d["alu_src"], "imm": d["imm"],
                                  "reg_write": d["reg_write"], "mem_to_reg": d.get("mem_to_reg"),
                                  "mem_write": d.get("mem_write"), "is_load": d.get("is_load"),
                                  "is_branch": d.get("is_branch"), "jal": d.get("jal"),
                                  "jalr": d.get("jalr"), "ld": d.get("ld"), "st": d.get("st")}
                else:
                    self.id_ex = None
                # HALT acceptance consumes ID and stops fetch.
                if self.if_id and d and d["halt"]:
                    self.stop_requested = True
                    self.if_id = None
                    self.pc = id_pc
            # fetch next instruction (unless redirected above).
            if redirect:
                self.pc = target
            elif not self.stop_requested and not misaligned:
                self.if_id = (self.pc, self.imem[(self.pc >> 2) & 63])
                self.pc = (self.pc + 4) & MASK
            elif not self.stop_requested and misaligned:
                self.if_id = (self.pc, self.imem[(self.pc >> 2) & 63])
                self.pc = (self.pc + 4) & MASK

        # Display PCs.
        self.pcs = [self.pc,
                    self.if_id[0] if self.if_id else 0,
                    self.id_ex["pc"] if self.id_ex else 0,
                    self.ex_mem["pc"] if self.ex_mem else 0,
                    self.mem_wb["pc"] if self.mem_wb else 0]

        self.draining = self.stop_requested
        self.halted = self.stop_requested and not (self.if_id or self.id_ex or self.ex_mem or self.mem_wb)

    def _store(self, addr, data, size):
        n = {"sb": 1, "sh": 2, "sw": 4}[size]
        if addr + n > 1024:
            return
        for i in range(n):
            self.memory[addr + i] = (data >> (8 * i)) & 0xFF

    def _load(self, addr, size):
        n = {"lb": 1, "lh": 2, "lw": 4, "lbu": 1, "lhu": 2}[size]
        if addr + n > 1024:
            return 0
        raw = int.from_bytes(bytes(self.memory[addr:addr + n]), "little")
        signed = size in ("lb", "lh", "lw")
        if signed and n < 8 and raw & (1 << (8 * n - 1)):
            raw |= (MASK ^ ((1 << (8 * n)) - 1))
        return raw

    def _catch_up(self):
        if self.running:
            count = int((time.monotonic() - self.started) * 10)
            for _ in range(count):
                self._cycle()
                if self.halted:
                    break
            self.started += count / 10

    def snapshot(self) -> Snapshot:
        self._catch_up()
        self.running = False
        return Snapshot(tuple(self.pcs), self.if_id[1] if self.if_id else 0,
                        self.ex_mem["operand_a"] if self.ex_mem else 0,
                        self.ex_mem["operand_b"] if self.ex_mem else 0,
                        self.ex_mem["rd"] if self.ex_mem else 0,
                        self.ex_mem["alu_result"] if self.ex_mem else 0,
                        self.ex_mem["rd"] if self.ex_mem else 0,
                        self.mem_wb["wb_data"] if self.mem_wb else 0,
                        self.mem_wb["rd"] if self.mem_wb else 0,
                        tuple(self.registers))

    def status(self) -> Status:
        self._catch_up()
        return Status(running=self.running, draining=self.draining, halted=self.halted)

    def telemetry(self) -> Telemetry:
        self._catch_up()
        return Telemetry(running=self.running, draining=self.draining, halted=self.halted,
                         valid=(bool(self.if_id), bool(self.id_ex), bool(self.ex_mem), bool(self.mem_wb)),
                         stall=self.stall, redirect=self.redirect, misaligned=self.misaligned,
                         forward_a=self.forward_a, forward_b=self.forward_b,
                         bypass_a=self.bypass_a, bypass_b=self.bypass_b,
                         instr_if=self.if_id[1] if self.if_id else 0,
                         alu_func_ex=0, alu_op_ex=0, alu_src_ex=bool(self.id_ex and self.id_ex["alu_src"]),
                         reg_write_ex=bool(self.id_ex and self.id_ex["reg_write"]),
                         mem_write_ex=bool(self.id_ex and self.id_ex.get("mem_write")),
                         mem_to_reg_ex=bool(self.id_ex and self.id_ex.get("mem_to_reg")),
                         mem_func_ex=0,
                         beq_ex=False, bne_ex=False, jal_ex=False, jalr_ex=False,
                         target_ex=0,
                         operand_a=self.ex_mem["operand_a"] if self.ex_mem else 0,
                         operand_b=self.ex_mem["operand_b"] if self.ex_mem else 0,
                         load_data=self.ex_mem.get("load_data", 0) if self.ex_mem else 0,
                         write_data=self.mem_wb["wb_data"] if self.mem_wb else 0,
                         store_data=self.ex_mem.get("store_data", 0) if self.ex_mem else 0,
                         cycles=self.cycles, stalls=self.stalls, flushes=self.flushes, forwards=self.forwards,
                         memory=bytes(self.memory))

    def step(self) -> Snapshot:
        self.snapshot()
        self._cycle()
        return self.snapshot()

    def run(self):
        self.initial_window = False
        if not self.running and not self.halted:
            self.started = time.monotonic()
            self.running = True

    def reset(self) -> Snapshot:
        self._reset()
        return self.snapshot()

    def initialize_register(self, index: int, value: int) -> None:
        value = validate_initial_registers({index: value})[index]
        if self.running or not self.initial_window:
            raise CommandRejected(INITIAL_NACKS[0xE2])
        self.registers[index] = value

    def initialize(self, initial: dict[int, int]) -> Snapshot:
        initial = validate_initial_registers(initial)
        self._reset()
        for index, value in initial.items():
            self.initialize_register(index, value)
        return self.snapshot()

    def upload(self, words: list[int], initial: dict[int, int] | None = None) -> Snapshot:
        validate_words(words)
        initial = validate_initial_registers(initial)
        self._reset()
        self.imem = words + [0] * (64 - len(words))
        return self.initialize(initial)

    def close(self, pause: bool = True) -> None:
        self.snapshot()
