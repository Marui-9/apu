----------------------------------------------------------------------------------
-- Company: 
-- Engineer: 
-- 
-- Create Date: 12/28/2026 06:06:03 PM
-- Design Name: 
-- Module Name: gpu_lane - Behavioral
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
use work.config_pkg.all;   
use work.core_pkg.all;    
use work.gpu_pkg.all;     

-- gpu_lane is basically the ex stage of a single thread
-- purely combinational: the pipeline registers around it are in sm_top.
-- all 4 lanes get the same controls from decode, only rs1_data / rs2_data and the LANE generic differ.
-- the lane computes even when it is masked off: the mask only blocks the register write, stores and the branch check, later.

entity gpu_lane is
    generic (
        LANE : natural range 0 to N_LANES-1 := 0-- position in the warp, for TID
    );
    Port (
        rs1_data : in unsigned(XLEN-1 downto 0);
        rs2_data : in unsigned(XLEN-1 downto 0);
        -- shared, from decode (through the rr / ex register)
        pc       : in unsigned(XLEN-1 downto 0);
        imm      : in unsigned(XLEN-1 downto 0);
        alu_src_a : in ALU_SRC_A_T;
        alu_src_b : in ALU_SRC_B_T;
        aluop     : in ALU_OP;
        ex_sel    : in GPU_EX_T;
        sreg_sel  : in sreg_t;
        -- shared, per block (for sreg)
        warp     : in  warp_id_t;
        gid_base : in  unsigned(XLEN-1 downto 0);
        block_id : in  unsigned(XLEN-1 downto 0);
        block_dim : in  unsigned(4 downto 0);
        grid_dim : in  unsigned(XLEN-1 downto 0);
        arg_ptr  : in  unsigned(XLEN-1 downto 0);
        -- 
        result  : out unsigned(XLEN-1 downto 0);-- alu / mul / mulq / sreg output, or the load / store address and jalr target
        rs1_nz  : out std_logic;    -- rs1 /= 0, new mask bit for pred
        rs1_eq  : out std_logic;    -- rs1 = rs2, for beq / bne in the branch unit
        store_data : out unsigned(XLEN-1 downto 0) -- rs2, for loads and stores
    );
end gpu_lane;

architecture Behavioral of gpu_lane is
    signal op_a, op_b : unsigned(XLEN-1 downto 0);
    signal alu_res    : unsigned(XLEN-1 downto 0);
    signal product    : signed(2*XLEN-1 downto 0); -- f64 bit signed product
    signal tid        : unsigned(XLEN-1 downto 0);
    signal sreg_val   : unsigned(XLEN-1 downto 0);
begin

    -- operand muxes, same as in cpu
    with alu_src_a select op_a <=
            rs1_data        when SRC_A_RS1,
            pc              when SRC_A_PC,
            (others => '0') when SRC_A_ZERO;   

    with alu_src_b select op_b <=
            rs2_data when SRC_B_RS2,
            imm      when SRC_B_IMM;

    instance_alu : entity work.alu --cpu alu instantiated again
        port map (
            op => aluop,
            R  => op_a,
            S  => op_b,
            F  => alu_res
        );

    -- multiplier: always rs1 * rs2, signed (will use a dsp)
    -- mul takes bits 31:0, mulq takes bits 47:16 (q16.16 * q16.16 = q32.32, drop 16 fraction bits and the top 16)
    product <= signed(rs1_data) * signed(rs2_data);

    -- special registers
    -- TID = 4*warp + LANE: warp in the upper bits, lane in the lower 2
    tid <= to_unsigned(N_LANES * to_integer(unsigned(warp)) + LANE, XLEN);

    with sreg_sel select sreg_val <=
        tid                     when SREG_TID,
        block_id                when SREG_BLOCK_ID,
        resize(block_dim, XLEN) when SREG_BLOCK_DIM,
        grid_dim                when SREG_GRID_DIM,
        arg_ptr                 when SREG_ARG_PTR,
        gid_base + tid          when SREG_GID,
        (others => '0')         when others;   

    -- result mux
    with ex_sel select result <=
        alu_res                          when EX_ALU,
        unsigned(product(XLEN-1 downto 0)) when EX_MUL,
        unsigned(product(XLEN+15 downto 16)) when EX_MULQ,
        sreg_val                        when EX_SREG;

    -- flags for the warp-wide units
    rs1_nz <= '1' when rs1_data /= 0 else '0';
    rs1_eq <= '1' when rs1_data = rs2_data else '0';

    store_data <= rs2_data;

end Behavioral;
