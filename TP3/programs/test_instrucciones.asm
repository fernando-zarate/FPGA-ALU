# Prueba compacta de las 32 instrucciones de la consigna + HALT.
# El ensamblador admite hasta 64 palabras; este programa usa 42.
# Ejecuta con reset y luego RUN hasta HALT.
# Resultados esperados principales:
#   x1=20, x2=3, x3=23, x4=17, x5=24, x6=3, x7=3
#   x8=3, x9=23, x10=21, x11=1, x12=1, x13=7, x14=5
#   x15=20, x16=0, x17=3, x18=5, x19=2, x20=3
#   x21=-2, x22=0x1000, x23=3, x24=20, x25=0x1000
#   x26=3, x27=20, x28=0x90, x29=0x70, x30=0x98
#   x31=0x78. Las escrituras incorrectas en saltos se descartan.
#   Memoria: byte 0 = 03, halfword en 2 = 0014,
#            word en 4 = 00001000 (little-endian).

# R-type: ADD, SUB, SLL, SRL, SRA, AND, OR, XOR, SLT, SLTU
ADDI x1, x0, 20
ADDI x2, x0, 3
ADD  x3, x1, x2
SUB  x4, x1, x2
SLL  x5, x2, x2
SRL  x6, x5, x2
SRA  x7, x5, x2
AND  x8, x1, x2
OR   x9, x1, x2
XOR  x10, x1, x2
SLT  x11, x2, x1
SLTU x12, x1, x2

# I-type aritméticas: ADDI, ANDI, ORI, XORI, SLTI, SLTIU, SLLI, SRLI, SRAI
ADDI x13, x0, -7
ANDI x14, x1, 7
ORI  x15, x0, 0x14
XORI x16, x1, 20
SLTI x17, x2, 4
SLTIU x18, x2, 5
SLLI x19, x2, 1
SRLI x20, x5, 3
SRAI x21, x13, 2
LUI  x22, 1

# S-type, load/store: SB, SH, SW, LB, LH, LW, LBU, LHU
SB   x2, 0(x0)
SH   x1, 2(x0)
SW   x22, 4(x0)
LB   x23, 0(x0)
LH   x24, 2(x0)
LW   x25, 4(x0)
LBU  x26, 0(x0)
LHU  x27, 2(x0)

# BEQ tomado salta el marcador; BNE tomado salta el segundo marcador.
BEQ  x1, x1, beq_ok
ADDI x31, x0, 99
beq_ok:
BNE  x1, x2, bne_ok
ADDI x31, x0, 98
bne_ok:

# JAL salta sobre el marcador y guarda PC+4 en x28.
JAL  x28, jal_ok
ADDI x31, x0, 97
jal_ok:

# JALR: base 0xA0 + 0x08 => destino 0xA8; guarda PC+4 en x30.
# La ruta incorrecta (PC 0x98 y 0x9C) se descarta.
ADDI x29, x0, 0xA0
JALR x30, 8(x29)
ADDI x31, x0, 96
ADDI x31, x0, 95
ADDI x31, x0, 94

# Destino JALR, confirma que la ejecución llegó y termina.
ADDI x31, x0, 0x78
HALT
