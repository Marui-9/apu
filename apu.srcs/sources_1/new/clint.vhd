----------------------------------------------------------------------------------
-- Company: 
-- Engineer: 
-- 
-- Create Date: 11/09/2026 09:31:57 PM
-- Design Name: 
-- Module Name: clint - Behavioral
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
use work.config_pkg.all;
--use work.core_pkg.all;
-- Uncomment the following library declaration if using
-- arithmetic functions with Signed or Unsigned values
use IEEE.NUMERIC_STD.ALL;

-- Uncomment the following library declaration if instantiating
-- any Xilinx leaf cells in this code.
--library UNISIM; 
--use UNISIM.VComponents.all;

entity clint is
  Port ( 
        clk   : in  std_logic;
        rst : in std_logic;
        addr_clint : in std_logic_vector(15 downto 0);
        wdata_clint : in std_logic_vector(31 downto 0); --software reads mtime, adds N for desired latency, then clint compares
        we_clint : in std_logic_vector(3 downto 0); -- memory is byte addressed
        --
        clint_mtip: out std_logic;
        clint_msip: out std_logic;   -- machine software interrupt pending, bit 0 of msip
        rdata_clint : out std_logic_vector(31 downto 0)
  ); 
end clint;

architecture Behavioral of clint is
    signal mtime : unsigned(63 downto 0); --free running counter 
    signal mtime_cmp : unsigned(63 downto 0); -- software written
    signal msip : std_logic; -- software written, one bit: the rest of the msip word reads as 0
    -- register offsets, only bits 15:2 are compared: a byte or half access inside a register still hits it
    constant OFF_MSIP    : std_logic_vector(15 downto 0) := x"0000"; -- hart 0
    constant OFF_CMP_LO : std_logic_vector(15 downto 0) := x"4000";
    constant OFF_CMP_HI  : std_logic_vector(15 downto 0) := x"4004";
    constant OFF_TIME_LO : std_logic_vector(15 downto 0) := x"BFF8";
    constant OFF_TIME_HI : std_logic_vector(15 downto 0) := x"BFFC";
    signal reg : std_logic_vector(15 downto 2);   -- word offset of the access
begin
    reg <= addr_clint(15 downto 2);
    -- msip is already a flip-flop, so it drives the pending bit directly (no compare like mtip)
    clint_msip <= msip;

    write_output : process(clk)
    begin
        if rising_edge(clk) then
                if rst = '1' then
                    mtime <= (others => '0');   -- reset to 0
                    mtime_cmp <= (others => '1');
                    clint_mtip <= '0';
                    msip <= '0';
                    rdata_clint <= (others => '0');
                else
                    mtime <= mtime + 1;          -- +1 every cycle
                    --mtime_cmp <= wdata; 
                    if we_clint /= "0000" then
                    --garbage is written into lower 16 bytes. It's fine since software only uses sw/lw, not sb or sh
                        --case addr_clint is
                        --    when x"4000" => mtime_cmp(31 downto 0) <= unsigned(wdata_clint);
                        --    when x"4004" => mtime_cmp(63 downto 32) <= unsigned(wdata_clint);
                        --    when x"BFF8" => mtime(31 downto 0) <= unsigned(wdata_clint); -- could be null for read only mtime
                        --    when x"BFFC" => mtime(63 downto 32) <= unsigned(wdata_clint);-- could be null for read only mtime
                        --    when others => null;
                        --end case;
                        -- one byte lane per write enable bit, so sb/sh change only their bytes
                        for b in 0 to 3 loop
                            if we_clint(b) = '1' then
                                if reg = OFF_CMP_LO(15 downto 2) then
                                    mtime_cmp(8*b+7 downto 8*b) <= unsigned(wdata_clint(8*b+7 downto 8*b));
                                elsif reg = OFF_CMP_HI(15 downto 2) then
                                    mtime_cmp(8*b+39 downto 8*b+32) <= unsigned(wdata_clint(8*b+7 downto 8*b));
                                elsif reg = OFF_TIME_LO(15 downto 2) then
                                    mtime(8*b+7 downto 8*b) <= unsigned(wdata_clint(8*b+7 downto 8*b));
                                elsif reg = OFF_TIME_HI(15 downto 2) then
                                    mtime(8*b+39 downto 8*b+32) <= unsigned(wdata_clint(8*b+7 downto 8*b));
                                end if;
                            end if;
                        end loop;
                        -- only bit 0 exists, and it lives in byte lane 0
                        if reg = OFF_MSIP(15 downto 2) and we_clint(0) = '1' then
                            msip <= wdata_clint(0);
                        end if;
                    else
                        --case addr_clint is
                        --    when x"4000" => rdata_clint <= std_logic_vector(mtime_cmp(31 downto 0));
                        --    when x"4004" => rdata_clint <= std_logic_vector(mtime_cmp(63 downto 32));
                        --    when x"BFF8" => rdata_clint <= std_logic_vector(mtime(31 downto 0));
                        --    when x"BFFC" => rdata_clint <= std_logic_vector(mtime(63 downto 32));
                        --    when others => rdata_clint <= (others => '0');
                        --end case;
                        -- whole word, wb_stage picks the byte or half out of it
                        if reg = OFF_MSIP(15 downto 2) then
                            rdata_clint <= (0 => msip, others => '0');
                        elsif reg = OFF_CMP_LO(15 downto 2) then
                            rdata_clint <= std_logic_vector(mtime_cmp(31 downto 0));
                        elsif reg = OFF_CMP_HI(15 downto 2) then
                            rdata_clint <= std_logic_vector(mtime_cmp(63 downto 32));
                        elsif reg = OFF_TIME_LO(15 downto 2) then
                            rdata_clint <= std_logic_vector(mtime(31 downto 0));
                        elsif reg = OFF_TIME_HI(15 downto 2) then
                            rdata_clint <= std_logic_vector(mtime(63 downto 32));
                        else
                            rdata_clint <= (others => '0');
                        end if;
                    end if;
                clint_mtip  <= '1' when mtime >= mtime_cmp else '0'; 
                    -- inside clock process so it has one cycle latency
                end if;  

        end if;
    end process;
end Behavioral;
