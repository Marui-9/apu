----------------------------------------------------------------------------------
-- Company: 
-- Engineer: 
-- 
-- Create Date: 11/10/2026 02:31:20 PM
-- Design Name: 
-- Module Name: dmem - Behavioral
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

-- Uncomment the following library declaration if using
-- arithmetic functions with Signed or Unsigned values
--use IEEE.NUMERIC_STD.ALL;

-- Uncomment the following library declaration if instantiating
-- any Xilinx leaf cells in this code.
--library UNISIM;
--use UNISIM.VComponents.all;


library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
use IEEE.NUMERIC_STD.ALL;
use std.textio.all;
use ieee.std_logic_textio.all; 

entity dmem is
    generic( -- default values for when the instance is not given any
        ADDR_WIDTH : positive := 14; -- not natural because cannot be negative
        INIT_FILE : string := "test1.mem"
    );
    port (
        clk   : in  std_logic;
        --bus interface
        re_dmem    : in  std_logic;
        we_dmem    : in  std_logic_vector(3 downto 0); -- byte addressed, one enable per byte
        addr_dmem  : in  std_logic_vector(31 downto 0);   -- word address
        wdata_dmem : in  std_logic_vector(31 downto 0);
        rdata_dmem : out std_logic_vector(31 downto 0)
    );
end dmem;
-- to instantiate at the same elvel as core, under a top_soc module
architecture Behavioral of dmem is
    constant DEPTH : positive := 2**ADDR_WIDTH;
    type mem_t is array (0 to DEPTH-1) of std_logic_vector(31 downto 0);

impure function load_hex(fname : string) return mem_t is
    file     f : text open read_mode is fname;   -- file opened at func call and closed when done
    variable l : line;                            -- onw text line from file
    variable m : mem_t := (others => (others => '0'));   -- unused words stay zero
    variable i : natural := 0;   -- next word to fill
    variable w : std_logic_vector(31 downto 0);   -- word parsed from the line
    variable ok : boolean;                        -- the line starts with a hex word
begin
    while not endfile(f) loop
        readline(f, l);
       -- empty and comment lines do not start with a hex word, so ok is false and they are skipped
      -- hread : reads hexadecimal text from a file line and converts it to a binary vector
        hread(l, w, ok);
        if ok then
        -- i advances only when a word is actually read
            assert i < DEPTH report "init file " & fname & " is larger than the memory" severity failure;
            exit when i = DEPTH;
            m(i) := w;
            i := i + 1;
        end if;
    end loop;
    return m;      -- the whole array becomes the initial value
end function;

    signal mem : mem_t := load_hex(INIT_FILE);
    signal idx : natural range 0 to DEPTH-1;
begin
    idx <= to_integer(unsigned(addr_dmem(ADDR_WIDTH+1 downto 2)));  
    process(clk)
    begin
        if rising_edge(clk) then
            if re_dmem = '1' then
                -- no loop, byte enables only matter for writes
                rdata_dmem <= mem(idx); 
            elsif we_dmem /= "0000" then  
                for b in 0 to 3 loop
                    if we_dmem(b) = '1' then
                        mem(idx)(8*b+7 downto 8*b) <= wdata_dmem(8*b+7 downto 8*b);
                    end if;
                end loop;
            end if;
        end if;
    end process;
end Behavioral;

