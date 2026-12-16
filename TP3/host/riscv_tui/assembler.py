"""Assembler and disassembler for the TP3 RV64 subset (32 instructions + HALT).

Two-pass: labels resolve to PC-relative byte displacements. Anything unsupported
raises ValueError with a source line number; nothing is silently encoded.
"""

from dataclasses import dataclass
import re

HALT_WORD = 0x0000000B  # TP3 custom-0 stop: .word 0x0000000b

MASK64 = (1 << 64) - 1


@dataclass(frozen=True)
class Instruction:
    line: int
    address: int
    word: int
    text: str


# ---- opcode / funct tables -------------------------------------------------

R_OP = {
    "add": 0b000, "sub": 0b000, "sll": 0b001, "slt": 0b010, "sltu": 0b011,
    "xor": 0b100, "srl": 0b101, "sra": 0b101, "or": 0b110, "and": 0b111,
}
R_FUNCT7 = {
    "add": 0b0000000, "sub": 0b0100000, "sll": 0b0000000, "slt": 0b0000000,
    "sltu": 0b0000000, "xor": 0b0000000, "srl": 0b0000000, "sra": 0b0100000,
    "or": 0b0000000, "and": 0b0000000,
}

I_ALU = {
    "addi": 0b000, "slli": 0b001, "slti": 0b010, "sltiu": 0b011,
    "xori": 0b100, "srli": 0b101, "srai": 0b101, "ori": 0b110, "andi": 0b111,
}
SHIFT_I = {"slli", "srli", "srai"}

LOAD = {"lb": 0b000, "lh": 0b001, "lw": 0b010, "lbu": 0b100, "lhu": 0b101}
STORE = {"sb": 0b000, "sh": 0b001, "sw": 0b010}
BRANCH = {"beq": 0b000, "bne": 0b001}


def _reg(name: str) -> int:
    if not re.fullmatch(r"x([0-9]|[12][0-9]|3[01])", name, re.I):
        raise ValueError(f"bad register {name!r}; expected x0..x31")
    return int(name[1:])


def _imm(token: str) -> int:
    try:
        if token.lower().startswith("0x"):
            value = int(token, 16)
        else:
            value = int(token, 10)
    except ValueError:
        raise ValueError(f"bad immediate {token!r}") from None
    return value


def _fit(value: int, bits: int, signed: bool, what: str) -> int:
    lo = -(1 << (bits - 1)) if signed else 0
    hi = (1 << (bits - 1)) - 1 if signed else (1 << bits) - 1
    if not lo <= value <= hi:
        raise ValueError(f"{what} {value} out of range ({lo}..{hi})")
    return value & ((1 << bits) - 1)


def _tokenize(line: str):
    text = re.split(r"#|;|//", line, maxsplit=1)[0].strip()
    if not text:
        return None, None, None
    label = None
    m = re.match(r"([A-Za-z_]\w*)\s*:\s*(.*)$", text)
    if m:
        label, rest = m.group(1), m.group(2).strip()
        if not rest:
            return label, None, None
        text = rest
    mnemonic = re.match(r"([A-Za-z]+)\s*(.*)$", text)
    if not mnemonic:
        raise ValueError(f"expected instruction, got {text!r}")
    return label, mnemonic.group(1).lower(), mnemonic.group(2).strip()


def _split_operands(rest: str) -> list[str]:
    return [p.strip() for p in rest.split(",")] if rest else []


def encode(word: int) -> int:
    return word & 0xFFFFFFFF


def _assemble_one(mnemonic, operands, labels, address, number):
    """Encode one instruction. `labels` maps name -> byte address (filled on pass 1)."""

    def branch_target(token):
        if token in labels:
            offset = labels[token] - address
            if offset % 2:
                raise ValueError(f"branch offset {offset} not aligned")
            return offset
        return _imm(token)

    if mnemonic == "halt":
        if operands:
            raise ValueError("HALT takes no operands")
        return HALT_WORD, "HALT"

    if mnemonic in R_OP:
        if len(operands) != 3:
            raise ValueError(f"{mnemonic} expects 3 operands")
        rd, rs1, rs2 = (_reg(o) for o in operands)
        return encode((R_FUNCT7[mnemonic] << 25) | (rs2 << 20) | (rs1 << 15)
                      | (R_OP[mnemonic] << 12) | (rd << 7) | 0x33), mnemonic

    if mnemonic in I_ALU:
        if len(operands) != 3:
            raise ValueError(f"{mnemonic} expects 3 operands")
        rd, rs1 = _reg(operands[0]), _reg(operands[1])
        imm = _imm(operands[2])
        if mnemonic in SHIFT_I:
            shamt = _fit(imm, 6, False, "shift amount")
            funct6 = 0b010000 if mnemonic == "srai" else 0b000000
            return encode((funct6 << 26) | (shamt << 20) | (rs1 << 15)
                          | (I_ALU[mnemonic] << 12) | (rd << 7) | 0x13), mnemonic
        # I-immediate is a 12-bit field; accept both -2048..2047 and 0..4095
        # (e.g. `ori x1,x0,-1` is the all-ones idiom for 0xFFF).
        if not -2048 <= imm <= 4095:
            raise ValueError(f"immediate {imm} out of range (-2048..4095)")
        return encode(((imm & 0xFFF) << 20) | (rs1 << 15) | (I_ALU[mnemonic] << 12)
                      | (rd << 7) | 0x13), mnemonic

    if mnemonic == "lui":
        if len(operands) != 2:
            raise ValueError("LUI expects 2 operands")
        rd = _reg(operands[0])
        imm = _imm(operands[1])
        if imm < 0:
            imm &= (1 << 20) - 1  # negative upper-immediate is its low 20 bits
        _fit(imm, 20, False, "upper immediate")
        return encode((imm << 12) | (rd << 7) | 0x37), mnemonic

    if mnemonic in LOAD:
        if len(operands) != 2:
            raise ValueError(f"{mnemonic} expects 2 operands")
        rd = _reg(operands[0])
        m = re.fullmatch(r"([+-]?(?:0[xX][0-9a-fA-F]+|[0-9]+))\s*\(\s*(x\d+)\s*\)", operands[1])
        if not m:
            raise ValueError(f"{mnemonic} expects offset(base)")
        offset = _fit(_imm(m.group(1)), 12, True, "offset")
        base = _reg(m.group(2))
        return encode((offset << 20) | (base << 15) | (LOAD[mnemonic] << 12)
                      | (rd << 7) | 0x03), mnemonic

    if mnemonic in STORE:
        if len(operands) != 2:
            raise ValueError(f"{mnemonic} expects 2 operands")
        src = _reg(operands[0])
        m = re.fullmatch(r"([+-]?(?:0[xX][0-9a-fA-F]+|[0-9]+))\s*\(\s*(x\d+)\s*\)", operands[1])
        if not m:
            raise ValueError(f"{mnemonic} expects offset(base)")
        offset = _fit(_imm(m.group(1)), 12, True, "offset")
        base = _reg(m.group(2))
        return encode((offset >> 5 << 25) | (src << 20) | (base << 15)
                      | (STORE[mnemonic] << 12) | ((offset & 0x1F) << 7) | 0x23), mnemonic

    if mnemonic in BRANCH:
        if len(operands) != 3:
            raise ValueError(f"{mnemonic} expects 3 operands")
        rs1, rs2 = _reg(operands[0]), _reg(operands[1])
        offset = branch_target(operands[2])
        off13 = _fit(offset, 13, True, "branch offset")
        if off13 & 1:
            raise ValueError(f"branch offset {offset} must be a multiple of 2")
        b = off13
        word = ((b >> 12 & 1) << 31) | ((b >> 5 & 0x3F) << 25) | (rs2 << 20) \
            | (rs1 << 15) | (BRANCH[mnemonic] << 12) | ((b >> 1 & 0xF) << 8) | ((b >> 11 & 1) << 7) | 0x63
        return encode(word), mnemonic

    if mnemonic == "jal":
        if len(operands) != 2:
            raise ValueError("JAL expects 2 operands")
        rd = _reg(operands[0])
        offset = branch_target(operands[1])
        off21 = _fit(offset, 21, True, "jump offset")
        if off21 & 1:
            raise ValueError(f"jump offset {offset} must be a multiple of 2")
        j = off21
        word = ((j >> 20 & 1) << 31) | ((j >> 1 & 0x3FF) << 21) | ((j >> 11 & 1) << 20) \
            | ((j >> 12 & 0xFF) << 12) | (rd << 7) | 0x6F
        return encode(word), mnemonic

    if mnemonic == "jalr":
        if len(operands) == 2:
            rd = _reg(operands[0])
            m = re.fullmatch(r"([+-]?(?:0[xX][0-9a-fA-F]+|[0-9]+))\s*\(\s*(x\d+)\s*\)", operands[1])
            if not m:
                raise ValueError("JALR expects rd, offset(base) or rd, rs1, offset")
            offset = _fit(_imm(m.group(1)), 12, True, "offset")
            base = _reg(m.group(2))
        elif len(operands) == 3:
            rd, base = _reg(operands[0]), _reg(operands[1])
            offset = _fit(_imm(operands[2]), 12, True, "offset")
        else:
            raise ValueError("JALR expects rd, offset(base) or rd, rs1, offset")
        return encode((offset << 20) | (base << 15) | (0b000 << 12) | (rd << 7) | 0x67), mnemonic

    raise ValueError(f"unsupported instruction {mnemonic!r}")


def assemble(source: str) -> list[Instruction]:
    lines = source.splitlines()
    # Pass 1: collect labels (byte address = word index * 4).
    labels: dict[str, int] = {}
    index = 0
    for number, line in enumerate(lines, 1):
        label, mnemonic, rest = _tokenize(line)
        if label:
            if label in labels:
                raise ValueError(f"Line {number}: duplicate label {label!r}")
            labels[label] = index * 4
        if mnemonic is not None:
            index += 1

    # Pass 2: encode.
    result: list[Instruction] = []
    index = 0
    for number, line in enumerate(lines, 1):
        label, mnemonic, rest = _tokenize(line)
        if mnemonic is None:
            continue
        if len(result) == 64:
            raise ValueError(f"Line {number}: IMEM holds at most 64 instructions")
        word, mnemonic = _assemble_one(mnemonic, _split_operands(rest), labels, index * 4, number)
        result.append(Instruction(number, index * 4, word, f"{mnemonic.upper()} {rest}".strip()))
        index += 1
    if not result:
        raise ValueError("Program is empty")
    return result


def disassemble(word: int) -> str | None:
    """Human-readable disassembly of one supported instruction, or None."""
    word &= 0xFFFFFFFF
    if word == HALT_WORD:
        return "HALT"
    opcode = word & 0x7F
    rd = word >> 7 & 31
    funct3 = word >> 12 & 7
    rs1 = word >> 15 & 31
    rs2 = word >> 20 & 31
    funct7 = word >> 25 & 127

    def s(v, b):
        return v - (1 << b) if v & (1 << (b - 1)) else v

    if opcode == 0x33:
        name = next((n for n, f in R_OP.items() if f == funct3 and R_FUNCT7[n] == funct7), None)
        return f"{name.upper()} x{rd}, x{rs1}, x{rs2}" if name else None
    if opcode == 0x13:
        if funct3 in (0, 2, 3, 4, 6, 7):
            name = next(n for n, f in I_ALU.items() if f == funct3 and n not in SHIFT_I)
            return f"{name.upper()} x{rd}, x{rs1}, {s(word >> 20, 12)}"
        if funct3 == 1 or funct3 == 5:
            name = "SRAI" if funct7 == 0b010000 else ("SRLI" if funct3 == 5 else "SLLI")
            return f"{name} x{rd}, x{rs1}, {word >> 20 & 0x3F}"
    if opcode == 0x37:
        return f"LUI x{rd}, 0x{word >> 12 & 0xFFFFF:X}"
    if opcode == 0x03:
        name = next((n for n, f in LOAD.items() if f == funct3), None)
        return f"{name.upper()} x{rd}, {s(word >> 20, 12)}(x{rs1})" if name else None
    if opcode == 0x23:
        name = next((n for n, f in STORE.items() if f == funct3), None)
        offset = (word >> 25 << 5) | (word >> 7 & 0x1F)
        return f"{name.upper()} x{rs2}, {s(offset, 12)}(x{rs1})" if name else None
    if opcode == 0x63:
        name = next((n for n, f in BRANCH.items() if f == funct3), None)
        offset = ((word >> 31 & 1) << 12) | ((word >> 25 & 0x3F) << 5) | ((word >> 8 & 0xF) << 1) | ((word >> 7 & 1) << 11)
        return f"{name.upper()} x{rs1}, x{rs2}, {s(offset, 13)}" if name else None
    if opcode == 0x6F:
        offset = ((word >> 31 & 1) << 20) | ((word >> 21 & 0x3FF) << 1) | ((word >> 20 & 1) << 11) | ((word >> 12 & 0xFF) << 12)
        return f"JAL x{rd}, {s(offset, 21)}"
    if opcode == 0x67:
        return f"JALR x{rd}, {s(word >> 20, 12)}(x{rs1})"
    return None
