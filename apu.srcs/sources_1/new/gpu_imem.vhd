----------------------------------------------------------------------------------
-- Company: 
-- Engineer: 
-- 
-- Create Date: 12/26/2026 09:41:45 AM
-- Design Name: 
-- Module Name: gpu_imem - Behavioral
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
-- Uncomment the following library declaration if using
-- arithmetic functions with Signed or Unsigned values
use IEEE.NUMERIC_STD.ALL;

-- Uncomment the following library declaration if instantiating
-- any Xilinx leaf cells in this code.
--library UNISIM;

-- at GPU_IMEM_BASE (0x0301_0000) 1024 words = 4KiB
-- filled by the cpu with the kernel instruction with sw, read by sm fetch stage
-- one port is enough because the two never use it at the same time:
--   busy = 0 : the address is the cpu's, cpu writes go through
--   busy = 1 : the address is the gpu fetch pc, cpu writes are dropped
-- the cpu cannot read it because not connected to mmio.

entity gpu_imem is
    generic (
        INIT_FILE : string := "gpu_empty.mem" -- a kernel can be preloaded for simulation
    );
    port (
        clk : in  std_logic;
        busy : in  std_logic; -- STATUS.BUSY from gpu_ctrl_regs (busy or start pulse)
        -- cpu side, from mmio
        cpu_addr : in  std_logic_vector(GPU_IMEM_BITS-1 downto 0); -- byte offset in the region
        cpu_we : in  std_logic_vector(3 downto 0); -- gpu_imem_we from mmio
        cpu_wdata : in  std_logic_vector(31 downto 0);
        -- gpu side, from / to the sm fetch stage
        fetch_pc : in  unsigned(XLEN-1 downto 0);   -- byte address in gpu imem, bits 11:2 are used
        instr : out std_logic_vector(31 downto 0)
    );
end gpu_imem;

architecture Behavioral of gpu_imem is
    signal addr_s : std_logic_vector(31 downto 0);
    signal we_s : std_logic_vector(3 downto 0);
begin
    -- memory takes a byte address and uses bits ADDR_WIDTH+1 downto 2 = 11:2
    addr_s <= std_logic_vector(resize(fetch_pc(GPU_IMEM_BITS-1 downto 0), 32)) when busy = '1' else
              std_logic_vector(resize(unsigned(cpu_addr), 32));
    -- the kernel cannot change if gpu is running
    we_s   <= cpu_we when busy = '0' else "0000";

    instance_mem : entity work.memory
        generic map (
            ADDR_WIDTH => GPU_IMEM_BITS - 2,-- 10 bits of word index = 1024 words
            INIT_FILE  => INIT_FILE
        )
        port map (
            clk   => clk,
            en    => '1',
            we    => we_s,
            addr  => addr_s,
            wdata => cpu_wdata,
            rdata => instr
        );
end Behavioral;
