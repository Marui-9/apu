----------------------------------------------------------------------------------
-- Company: 
-- Engineer: 
-- 
-- Create Date: 12/24/2026 09:35:55 AM
-- Design Name: 
-- Module Name: gpu_regfile - Behavioral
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
use work.core_pkg.all;     --
use work.gpu_pkg.all;     

-- regs of all 16 threads: 32 per thread, 4 warps x 4 lanes.
--(lane=partition of warp address space by existing threads)
-- one bank per lane (bank = a single memory holding one thread per warp)
-- bank 0 : threads 0, 4, 8, 12, bank 1 : threads 1, 5, 9, 13 [...]  so that each warp touches 4 independent banks (so 1 cycle latency for the entire warp)
 -- lane i holds the threads 4*w + i, one per warp,
--so a register's address inside a bank is warp and register number (2 + 5 = 7 bits, 128 entries).
-- 2 asynchronous read ports (one warp, all lanes), 1 synchronous write port with a write enable per lane.
-- no write-through bypass: regs are never read and written in the same cycle, and different warps never share an address.
entity gpu_regfile is
    port (
        clk        : in  std_logic;
        -- read port :from  the issuing warp, the same two registers in every lane
        read_warp  : in  warp_id_t;
        rs1        : in  reg_addr;
        rs2        : in  reg_addr;
        -- write port : the retiring warp, only writes allowed by the mask go through
        write_warp : in  warp_id_t;
        rd         : in  reg_addr;
        lane_we    : in  lane_mask_t;
        wdata      : in  lane_word_arr;
        --
        rs1_data   : out lane_word_arr;
        rs2_data   : out lane_word_arr
    );
end gpu_regfile;

architecture Behavioral of gpu_regfile is
    constant DEPTH : positive := N_WARPS * 32;   --entries per lane bank
    type bank_t is array (0 to DEPTH-1) of unsigned(XLEN-1 downto 0);

    signal raddr1, raddr2, waddr : natural range 0 to DEPTH-1;
begin
    --warp in the high bits, register in the low bits: the same address in every lane 
    -- std_logic_vector'( ) says which "&" to use: gpu_pkg also has arrays of std_logic_vector, so the type would be ambiguous
    raddr1 <= to_integer(unsigned(std_logic_vector'(read_warp  & rs1)));
    raddr2 <= to_integer(unsigned(std_logic_vector'(read_warp  & rs2)));
    waddr  <= to_integer(unsigned(std_logic_vector'(write_warp & rd)));

    lanes : for l in 0 to N_LANES-1 generate
        signal bank : bank_t := (others => (others => '0'));
    begin
        write_port : process(clk)
        begin
            if rising_edge(clk) then
                if lane_we(l) = '1' then
                    -- writes to x0 land, but the read side forces x0 to 0
                    bank(waddr) <= wdata(l);
                end if;
            end if;
        end process;

        rs1_data(l) <= (others => '0') when unsigned(rs1) = 0 else bank(raddr1);
        rs2_data(l) <= (others => '0') when unsigned(rs2) = 0 else bank(raddr2);
    end generate;
end Behavioral;
