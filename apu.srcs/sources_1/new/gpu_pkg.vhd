----------------------------------------------------------------------------------
-- Company: 
-- Engineer: 
-- 
-- Create Date: 12/22/2026 08:50:22 AM
-- Design Name: 
-- Module Name: gpu_pkg - Behavioral
-- Project Name: 
-- Target Devices: 
-- Tool Versions: 
-- Description: 
-- 
-- Dependencies: 
-- 
-- Revision:
-- Revision 0.01 - File Created
-- Additional Comments:
-- 
----------------------------------------------------------------------------------


library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
use IEEE.NUMERIC_STD.ALL;
use work.config_pkg.all;  -- XLEN
use work.core_pkg.all;   -- opcode_t, funct3_t, funct7_t and the rv32i opcodes, shared with the cpu

package gpu_pkg is
    -- gpu internals (opcodes, register offsets, types) go here.
    -- the address map is in config_pkg.

    -- sizes: one sm, 4 warps of 4 lanes = 16 threads, one block at a time
    constant N_LANES : positive := 4;
    constant N_WARPS : positive := 4;
    subtype warp_id_t   is std_logic_vector(1 downto 0);          -- which warp
    subtype lane_mask_t is std_logic_vector(N_LANES-1 downto 0);  -- one bit per lane, bit i = lane i
    type lane_word_arr is array (0 to N_LANES-1) of unsigned(XLEN-1 downto 0);  -- one value per lane
        -- for warp scheduler
    type warp_state_t is (IDLE, READY, BUSY, AT_BARRIER, DONE);
    type pc_arr    is array (0 to N_WARPS-1) of unsigned(XLEN-1 downto 0);
    type mask_arr  is array (0 to N_WARPS-1) of lane_mask_t;
    type state_arr is array (0 to N_WARPS-1) of warp_state_t;
    
        -- shared window banks: word interleaved, bank = addr(3:2), row = addr(15:4)
    constant N_BANKS : positive := 4;
    type win_row_arr is array (0 to N_BANKS-1) of std_logic_vector(WINDOW_BITS-5 downto 0);  -- 12-bit row per bank
    type bank_we_arr is array (0 to N_BANKS-1) of std_logic_vector(3 downto 0);              -- byte enables per bank
    type bank_word_arr is array (0 to N_BANKS-1) of std_logic_vector(31 downto 0);            -- data word per bank

    -- standard instructions use the cpu encodings from core_pkg:
    --   OPCODE_OP     add sub slt or and mul
    --   OPCODE_OP_IMM addi andi slli srai
    --   OPCODE_LUI    lui
    --   OPCODE_LOAD   lw lbu
    --   OPCODE_STORE  sb sw
    --   OPCODE_BRANCH beq bne (uniform: all active lanes must agree)
    --   OPCODE_JAL    jal, OPCODE_JALR jalr (jalr: all active lanes must agree on the target)
    -- anything else is illegal on the gpu.

    -- which unit of the lane gives the result (the decoder picks it, wb writes it unless it is a load or jal / jalr)
    type GPU_EX_T is (EX_ALU, EX_MUL, EX_MULQ, EX_SREG);

    -- M extension, only mul (low 32 bits of the product)
    constant FUNCT7_OP_MUL : funct7_t := "0000001";   -- with FUNCT3_OP_ADD_SUB ("000")

    -- custom opcodes
    constant OPCODE_GPU  : opcode_t := "0001011";   -- custom-0: mulq sreg pred rstm barrier exit
    constant OPCODE_BANY : opcode_t := "0101011";   -- custom-1: bany (B-type, rs1 = rs2 = 0, funct3 000)

    -- funct3 under OPCODE_GPU
    constant FUNCT3_GPU_MULQ    : funct3_t := "000";   -- R: rd = bits 47:16 of signed rs1 * rs2 (q16.16)
    constant FUNCT3_GPU_SREG    : funct3_t := "001";   -- I: rd = special value imm, rs1 = 0
    constant FUNCT3_GPU_PRED    : funct3_t := "010";   -- I: mask = mask and (rs1 /= 0), rd = 0, imm = 0
    constant FUNCT3_GPU_RSTM    : funct3_t := "011";   -- mask = launch mask
    constant FUNCT3_GPU_BARRIER : funct3_t := "100";   -- wait for every warp of the block that has not exited
    constant FUNCT3_GPU_EXIT    : funct3_t := "101";   -- warp finished, whatever its mask
    constant FUNCT7_GPU_MULQ    : funct7_t := "0000000";
    constant FUNCT3_BANY        : funct3_t := "000";   -- branch if the mask is not empty

    -- sreg values: the low 3 bits of the immediate select one, the other 9 bits must be 0
    subtype sreg_t is std_logic_vector(2 downto 0);
    constant SREG_TID       : sreg_t := "000";   -- thread number in the block, 0 to BLOCK_DIM-1
    constant SREG_BLOCK_ID  : sreg_t := "001";   -- block number, 0 to GRID_DIM-1
    constant SREG_BLOCK_DIM : sreg_t := "010";   -- threads per block
    constant SREG_GRID_DIM  : sreg_t := "011";   -- blocks in the launch
    constant SREG_ARG_PTR   : sreg_t := "100";   -- address of the argument table
    constant SREG_GID       : sreg_t := "101";   -- BLOCK_ID * BLOCK_DIM + TID
end package gpu_pkg;


