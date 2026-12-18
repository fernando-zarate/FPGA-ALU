"""Fixed-size, big-endian DEBUG_UNIT wire format (no delimiter scanning).

Commands 00..06 are unchanged. Commands 07 (STATUS) and 08 (TELEMETRY) are
non-destructive queries added for the TUI; 08 auto-pauses and returns a stable
snapshot of controls, counters and the full data memory.
"""

from dataclasses import dataclass
import time

from .initial import validate_initial_registers


class ProtocolError(Exception):
    """Synchronization is no longer trustworthy; reconnect after checking board."""


class CommandRejected(Exception):
    """A complete, known NACK: the command failed but framing remains intact."""


INITIAL_NACKS = {
    0xE1: "Initial register index rejected (only x1..x31 are writable)",
    0xE2: "Initial state locked: RESET required before initialization; STEP/RUN closes the window",
}


@dataclass(frozen=True)
class Snapshot:
    """Legacy 05 dump: stage PCs, ID instruction, EX operands, WB result, registers."""
    pcs: tuple[int, ...]
    instruction: int
    operand_a: int
    operand_b: int
    rd_ex: int
    alu_mem: int
    rd_mem: int
    alu_wb: int
    rd_wb: int
    registers: tuple[int, ...]


@dataclass(frozen=True)
class Status:
    running: bool
    draining: bool
    halted: bool


@dataclass(frozen=True)
class Telemetry:
    """08 telemetry: control signals, hazard state, counters and data memory."""
    running: bool
    draining: bool
    halted: bool
    valid: tuple[bool, bool, bool, bool]      # ID, EX, MEM, WB
    stall: bool
    redirect: bool
    misaligned: bool
    forward_a: int                             # 0 = ID, 1 = MEM, 2 = WB
    forward_b: int
    bypass_a: bool                             # WB -> ID operand 1
    bypass_b: bool
    instr_if: int
    alu_func_ex: int
    alu_op_ex: int
    alu_src_ex: bool
    reg_write_ex: bool
    mem_write_ex: bool
    mem_to_reg_ex: bool
    mem_func_ex: int
    beq_ex: bool
    bne_ex: bool
    jal_ex: bool
    jalr_ex: bool
    target_ex: int
    operand_a: int
    operand_b: int
    load_data: int
    write_data: int
    store_data: int
    cycles: int
    stalls: int
    flushes: int
    forwards: int
    memory: bytes


def parse_dump(frame: bytes) -> Snapshot:
    if len(frame) != 337 or frame[0] != 0xDD or frame[-1] != 0xFF:
        raise ProtocolError("Invalid dump: expected exactly 337 bytes with DD/FF markers")
    if any(frame[offset] > 31 for offset in (61, 70, 79)):
        raise ProtocolError("Invalid destination register in dump")

    def integer(offset: int, size: int = 8) -> int:
        return int.from_bytes(frame[offset:offset + size], "big")

    return Snapshot(
        tuple(integer(offset) for offset in (1, 9, 17, 25, 33)),
        integer(41, 4), integer(45), integer(53), frame[61],
        integer(62), frame[70], integer(71), frame[79],
        tuple(integer(80 + index * 8) for index in range(32)),
    )


def parse_status(frame: bytes) -> Status:
    if len(frame) != 4 or frame[0] != 0xD7 or frame[1] != 0x01 or frame[3] != 0xFF:
        raise ProtocolError("Invalid status frame")
    flags = frame[2]
    return Status(running=bool(flags & 1), draining=bool(flags & 2), halted=bool(flags & 4))


def parse_telemetry(frame: bytes) -> Telemetry:
    if len(frame) != 1105 or frame[0] != 0xD8 or frame[1] != 0x01 or frame[-1] != 0xFF:
        raise ProtocolError("Invalid telemetry frame: expected 1105 bytes with D8/01/FF markers")
    flags = frame[2]
    # PIPELINE emits 616 bits as 77 bytes in concatenation order. Multi-byte
    # values are big-endian on the wire. Keep these offsets aligned with the
    # byte map in PIPELINE.v (CMD 08 v1).
    t = frame[3:80]

    def u32(off):
        return int.from_bytes(t[off:off + 4], "big")

    def u64(off):
        return int.from_bytes(t[off:off + 8], "big")

    return Telemetry(
        running=bool(flags & 1), draining=bool(flags & 2), halted=bool(flags & 4),
        valid=(bool(t[0] & 0x10), bool(t[0] & 0x08), bool(t[0] & 0x04), bool(t[0] & 0x02)),
        stall=bool(t[1] & 1), redirect=bool(t[1] & 2), misaligned=bool(t[1] & 4),
        forward_a=t[2] & 3, forward_b=(t[2] >> 2) & 3,
        bypass_a=bool(t[2] & 0x10), bypass_b=bool(t[2] & 0x20),
        instr_if=u32(73),
        alu_func_ex=(t[3] >> 2) & 7, alu_op_ex=t[3] & 3, alu_src_ex=bool(t[3] & 0x20),
        reg_write_ex=bool(t[4] & 1), mem_to_reg_ex=bool(t[4] & 2), mem_write_ex=bool(t[4] & 4),
        mem_func_ex=t[5] & 7,
        beq_ex=bool(t[4] & 8), bne_ex=bool(t[4] & 0x10), jal_ex=bool(t[4] & 0x20), jalr_ex=bool(t[4] & 0x40),
        target_ex=u64(28), operand_a=u64(36), operand_b=u64(44),
        load_data=u64(52), write_data=u64(60), store_data=u32(68),
        cycles=u32(12), stalls=u32(16), flushes=u32(20), forwards=u32(24),
        memory=bytes(frame[80:1104]),
    )


class UART:
    """Blocking operations; caller serializes transactions off the UI thread."""

    def __init__(self, port, timeout: float = 2.0):
        self.port = port
        self.timeout = timeout

    def read_exact(self, size: int, timeout: float | None = None) -> bytes:
        deadline = time.monotonic() + (self.timeout if timeout is None else timeout)
        data = bytearray()
        while len(data) < size:
            if time.monotonic() >= deadline:
                raise ProtocolError(f"UART timeout: received {len(data)}/{size} bytes")
            data.extend(self.port.read(size - len(data)))
        return bytes(data)

    def write(self, data: bytes) -> None:
        if self.port.write(data) != len(data):
            raise ProtocolError("Incomplete UART write")

    def command(self, command: int, payload: bytes = b"", ack: int | None = None) -> None:
        self.write(bytes([command]) + payload)
        expected = command if ack is None else ack
        actual = self.read_exact(1)[0]
        if command == 6 and actual in INITIAL_NACKS:
            raise CommandRejected(INITIAL_NACKS[actual])
        if actual != expected:
            raise ProtocolError(f"Unexpected ACK {actual:02X}; expected {expected:02X}")

    def initialize_register(self, index: int, value: int) -> None:
        value = validate_initial_registers({index: value})[index]
        self.command(6, bytes([index]) + value.to_bytes(8, "big"))

    def dump(self) -> Snapshot:
        self.write(b"\x05")
        # 337 bytes take ~0.35s at 9600 8N1; allow a bounded USB margin.
        return parse_dump(self.read_exact(337, max(4.0, self.timeout)))

    def status(self) -> Status:
        self.write(b"\x07")
        return parse_status(self.read_exact(4, max(2.0, self.timeout)))

    def telemetry(self) -> Telemetry:
        self.write(b"\x08")
        # 1105 bytes take ~1.15s at 9600 8N1; allow a bounded margin.
        return parse_telemetry(self.read_exact(1105, max(6.0, self.timeout)))
