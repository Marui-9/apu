----------------------------------------------------------------------------------
-- Company: 
-- Engineer: 
-- 
-- Create Date: 10/19/2026 04:32:41 PM
-- Design Name: 
-- Module Name: soc_top - Behavioral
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
use IEEE.NUMERIC_STD.ALL;
use work.config_pkg.all;   -- WINDOW_BITS
use work.gpu_pkg.all;      -- win_row_arr, bank_we_arr, bank_word_arr

entity soc is
    --generic ( INIT_FILE : string := "test.mem";
    generic ( INIT_FILE : string := "test1.mem"; -- test.mem does not exist, test1.mem is in the project
              MEM_SIZE : positive := 14; -- substitutes ADDR_WIDTH
              CLK_FREQ : integer := 100000000;
              BAUD_RATE : integer := 115200
              ); 
    port (
        clk : in std_logic;
        rst : in std_logic;
        uart_rx : in std_logic := '1';
        --
        uart_tx : out std_logic
    );
end soc;

architecture Behavioral of soc is
    signal imem_addr  : unsigned(31 downto 0);
    signal imem_rdata : std_logic_vector(31 downto 0);
    --
    signal bus_re   : std_logic; 
    signal bus_we    : std_logic_vector(3 downto 0);
    signal bus_addr  : std_logic_vector(31 downto 0);
    signal bus_wdata : std_logic_vector(31 downto 0);
    signal bus_rdata : std_logic_vector(31 downto 0);
    --
    signal clint_mtip : std_logic; -- clint -> core, becomes mip bit 7
    signal clint_msip : std_logic; -- clint -> core, becomes mip bit 3
    signal gpu_irq : std_logic; -- gpu_top -> core, becomes mip bit 11 
    -- gpu devices on the bus: mmio gates the byte enables, addr and wdata come straight from the bus
    signal gpu_regs_we    : std_logic_vector(3 downto 0);
    signal gpu_imem_we    : std_logic_vector(3 downto 0);
    signal window_we      : std_logic_vector(3 downto 0);
    signal gpu_regs_rdata : std_logic_vector(31 downto 0);   -- gpu_top -> mmio
    signal window_rdata   : std_logic_vector(31 downto 0);
    -- gpu side of the window: gpu_top -> window_mem
    signal gpu_busy       : std_logic;                                 -- 1: the gpu owns the window banks
    signal win_row        : win_row_arr;
    signal win_we         : bank_we_arr;
    signal win_wdata      : bank_word_arr;
    signal win_rdata      : bank_word_arr;                             -- window_mem -> gpu_top

begin
    instance_core : entity work.core
        generic map ( MEM_SIZE => MEM_SIZE )
        port map (
            clk => clk, rst => rst,
            imem_rdata => imem_rdata, 
            imem_addr  => imem_addr,
            --peripheral bus drives
            bus_addr => bus_addr, 
            bus_wdata => bus_wdata, 
            bus_we => bus_we,
            bus_re => bus_re,
            bus_rdata => bus_rdata,
            --clint & interrupt lines
            clint_mtip => clint_mtip,
            clint_msip => clint_msip,
            ext_irq => gpu_irq -- from gpu_top
        );

    instance_imem : entity work.memory
        generic map (
            INIT_FILE  => INIT_FILE,
            ADDR_WIDTH => MEM_SIZE
             )
        port map (
            clk   => clk,
            en    =>  '1',  -- fetch every cycle  
            we    => "0000",                   -- read-only
            addr  => std_logic_vector(imem_addr),
            wdata => (others => '0'),
            rdata => imem_rdata 
        );
    instance_mmio : entity work.mmio
        generic map (
            INIT_FILE  => INIT_FILE,
            ADDR_WIDTH => MEM_SIZE
             )
        port map (
            clk => clk,
            rst => rst, 
            re => bus_re,
            we => bus_we,
            addr => bus_addr,
            wdata => bus_wdata, 
            rdata => bus_rdata,
            uart_tx => uart_tx,
            uart_rx => uart_rx,
            clint_mtip => clint_mtip,
            clint_msip => clint_msip,
            gpu_regs_rdata => gpu_regs_rdata,
            window_rdata   => window_rdata,
            gpu_regs_we    => gpu_regs_we,
            gpu_imem_we    => gpu_imem_we,
            window_we      => window_we
        );

    -- the gpu: two bus regions (regs, imem), addr and wdata straight from the bus, enables from mmio
    instance_gpu : entity work.gpu_top
        port map (
            clk        => clk,
            rst        => rst,
            regs_addr  => bus_addr(GPU_REGS_BITS-1 downto 0),
            regs_we    => gpu_regs_we,
            regs_wdata => bus_wdata,
            regs_rdata => gpu_regs_rdata,
            imem_addr  => bus_addr(GPU_IMEM_BITS-1 downto 0),
            imem_we    => gpu_imem_we,
            imem_wdata => bus_wdata,
            irq        => gpu_irq,
            busy       => gpu_busy,
            win_row    => win_row,
            win_we     => win_we,
            win_wdata  => win_wdata,
            win_rdata  => win_rdata
        );

    -- shared window: the cpu reaches it through mmio, the gpu through gpu_top
    instance_window : entity work.window_mem
        port map (
            clk          => clk,
            busy         => gpu_busy,
            cpu_addr     => bus_addr(WINDOW_BITS-1 downto 0),
            cpu_we       => window_we,
            cpu_wdata    => bus_wdata,
            window_rdata => window_rdata,
            gpu_row      => win_row,
            gpu_we       => win_we,
            gpu_wdata    => win_wdata,
            bank_rdata   => win_rdata
        );


end Behavioral;

