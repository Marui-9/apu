# gpu.inc: custom gpu instructions for the GNU assembler.
# include at the top of every kernel:   .include "gpu.inc"
# the encodings must match apu.srcs/sources_1/new/gpu_pkg.vhd.
#
# standard instructions the gpu accepts (same encodings as the cpu):
#   add sub slt or and mul   addi andi slli srai   lui   lw sb sw   beq bne
# anything else stops the gpu with an error.
# beq and bne are uniform: every active lane must agree, or the gpu stops.
# beq x0, x0, label is the unconditional jump.

# ---- custom-0 (opcode 0x0B) ----

# rd = bits 47:16 of signed rs1 * rs2 (q16.16 multiply)
.macro mulq rd, rs1, rs2
    .insn r 0x0B, 0, 0, \rd, \rs1, \rs2
.endm

# rd = special value n (one of the names below)
.macro sreg rd, n
    .insn i 0x0B, 1, \rd, x0, \n
.endm

# mask = mask and (rs1 != 0): lanes where rs1 is 0 switch off
.macro pred rs1
    .insn i 0x0B, 2, x0, \rs1, 0
.endm

# mask = launch mask
.macro rstm
    .insn i 0x0B, 3, x0, x0, 0
.endm

# wait until every warp of the block that has not exited reaches a barrier
.macro barrier
    .insn i 0x0B, 4, x0, x0, 0
.endm

# this warp is finished, whatever its mask
.macro exit
    .insn i 0x0B, 5, x0, x0, 0
.endm

# ---- custom-1 (opcode 0x2B) ----

# branch if any lane of the warp is active
.macro bany label
    .insn b 0x2B, 0, x0, x0, \label
.endm

# ---- values for sreg ----
.equ TID,       0   # thread number in the block, 0 to BLOCK_DIM-1
.equ BLOCK_ID,  1   # block number, 0 to GRID_DIM-1
.equ BLOCK_DIM, 2   # threads per block
.equ GRID_DIM,  3   # blocks in the launch
.equ ARG_PTR,   4   # address of the argument table
.equ GID,       5   # BLOCK_ID * BLOCK_DIM + TID
