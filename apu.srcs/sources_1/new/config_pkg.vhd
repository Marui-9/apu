----------------------------------------------------------------------------------
-- Company: 
-- Engineer: 
-- 
-- Create Date: 08/01/2026 09:29:54 AM
-- Design Name: 
-- Module Name: config_pkg - Behavioral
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
library work;
use IEEE.STD_LOGIC_1164.ALL;
use IEEE.MATH_REAL.ALL;

package config_pkg is 
    constant XLEN : integer := 32;
    constant SHAMT_W : integer := integer(ceil(log2(real(XLEN)))); 
    --log2 of real converts XLEN to a float and finds its log, then ceil rounds up to nearest integer
    -- that is for e.g. 27 bits -> 4,75 = 5 covers the whole range, then cast to integer
    constant RST_VEC : std_logic_vector(XLEN-1 downto 0) := x"80000000"; --8000 0000 for spike and smoke test from risc official
                                                                        --(needed to match jal and auipc results to spike)

    -- address map: mmio decodes it, ex raises access faults outside it.
    -- a region is 2**bits bytes at a base aligned to that size
    constant UART_BASE  : std_logic_vector(31 downto 0) := x"01000000";
    constant UART_BITS  : natural := 4;    -- 16 bytes
    constant CLINT_BASE : std_logic_vector(31 downto 0) := x"02000000";
    constant CLINT_BITS : natural := 16;   -- 64k bytes
    constant GPU_REGS_BASE : std_logic_vector(31 downto 0) := x"03000000";
    constant GPU_REGS_BITS : natural := 8;    -- 256 bytes
    constant GPU_IMEM_BASE : std_logic_vector(31 downto 0) := x"03010000";
    constant GPU_IMEM_BITS : natural := 12;   -- 4k bytes
    constant WINDOW_BASE   : std_logic_vector(31 downto 0) := x"90000000";
    constant WINDOW_BITS   : natural := 16;   -- 64k bytes, shared with the gpu
    -- imem and dmem: 2**mem_size words each, both at rst_vec

    function in_region(a, base : std_logic_vector(31 downto 0); bits : natural) return boolean;
    function in_mem(a : std_logic_vector(31 downto 0); mem_size : positive) return boolean;
    -- any region a load or store can reach
    function is_mapped(a : std_logic_vector(31 downto 0); mem_size : positive) return boolean;

end package config_pkg;

--if you need constant functions
--package body config_pkg is
 -- function/procedure implementations
--end pkg config_pkg;

package body config_pkg is
    function in_region(a, base : std_logic_vector(31 downto 0); bits : natural) return boolean is
        variable hit : boolean := true;
    begin
        for i in 0 to 31 loop
            if i >= bits and a(i) /= base(i) then
                hit := false;
            end if;
        end loop;
        return hit;
    end function;

    function in_mem(a : std_logic_vector(31 downto 0); mem_size : positive) return boolean is
    begin
        return in_region(a, RST_VEC, mem_size + 2);   -- +2: words to bytes
    end function;

    function is_mapped(a : std_logic_vector(31 downto 0); mem_size : positive) return boolean is
    begin
        return in_mem(a, mem_size)
            or in_region(a, UART_BASE,     UART_BITS)
            or in_region(a, CLINT_BASE,    CLINT_BITS)
            or in_region(a, GPU_REGS_BASE, GPU_REGS_BITS)
            or in_region(a, GPU_IMEM_BASE, GPU_IMEM_BITS)
            or in_region(a, WINDOW_BASE,   WINDOW_BITS);
    end function;
end package body config_pkg;