----------------------------------------------------------------------------------
-- Company: 
-- Engineer: 
-- 
-- Create Date: 11/10/2026 03:08:24 PM
-- Design Name: 
-- Module Name: mmio - Behavioral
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
use IEEE.NUMERIC_STD.ALL;
use work.config_pkg.all;   -- address map
use work.gpu_pkg.all;
-- Uncomment the following library declaration if instantiating
-- any Xilinx leaf cells in this code.
--library UNISIM;
--use UNISIM.VComponents.all;

entity mmio is
    generic( -- default values for when the instance is not given any
        ADDR_WIDTH : positive := 14; -- not natural because cannot be negative
        CLK_FREQ : integer := 100000000;
        BAUD_RATE : integer := 115200;
        INIT_FILE : string := "test1.mem"
    );
    port (
        clk   : in  std_logic;
        rst : in std_logic;
        --bus interface
        re    : in  std_logic;
        we    : in  std_logic_vector(3 downto 0); -- byte addressed, one enable per byte
        addr  : in  std_logic_vector(31 downto 0);   -- word address
        wdata : in  std_logic_vector(31 downto 0);
        uart_rx : in std_logic := '1';
        
        uart_tx : out std_logic;
        rdata : out std_logic_vector(31 downto 0);
        clint_mtip : out std_logic;
        clint_msip : out std_logic;
        -- gpu
        gpu_regs_rdata : in  std_logic_vector(31 downto 0) := (others => '0'); --readback from gpu regs, 0 until the gpu is connected
        window_rdata   : in  std_logic_vector(31 downto 0) := (others => '0'); --readback from window, 0 until it is connected
        gpu_regs_we    : out std_logic_vector(3 downto 0);
        gpu_imem_we    : out std_logic_vector(3 downto 0);
        -- shared window
        --window_re      : out std_logic; --not needed, window is dual port and can read on every cycle
        window_we      : out std_logic_vector(3 downto 0)
    );
end mmio;

architecture Behavioral of mmio is
    signal sel_dmem_reg : std_logic;
    signal sel_clint_reg : std_logic;
    signal sel_uart_reg : std_logic;
    signal sel_gpu_regs_reg : std_logic;
    --signal sel_gpu_imem_reg : std_logic; not needed, imem is write only, no read mux
    signal sel_window_reg : std_logic;
    
    signal bus_rdata_dmem : std_logic_vector(31 downto 0);
    signal dmem_re : std_logic;
    signal dmem_we : std_logic_vector(3 downto 0);

    signal bus_rdata_clint : std_logic_vector(31 downto 0);
    signal clint_we : std_logic_vector(3 downto 0);
    
    signal bus_rdata_uart : std_logic_vector(31 downto 0);
    signal uart_we : std_logic_vector(3 downto 0);
    signal uart_re : std_logic;
    
    signal sel_clint_next : std_logic;
    signal sel_dmem_next : std_logic;
    signal sel_uart_next : std_logic;
    
    signal sel_gpu_regs_next: std_logic;
    signal sel_gpu_imem_next: std_logic;
    signal sel_window_next: std_logic;
    
begin
    instance_clint : entity work.clint
    port map(
        clk => clk,
        rst => rst,
        we_clint => clint_we,
        addr_clint => addr(15 downto 0),
        wdata_clint => wdata,
        rdata_clint => bus_rdata_clint,
        clint_mtip => clint_mtip,
        clint_msip => clint_msip
    );
        instance_dmem : entity work.dmem
        generic map (
            INIT_FILE  => INIT_FILE,
            ADDR_WIDTH => ADDR_WIDTH
             )
        port map(
        clk => clk,
        --rst => rst,
        re_dmem => dmem_re,
        we_dmem => dmem_we,
        addr_dmem => addr,
        wdata_dmem => wdata,
        rdata_dmem => bus_rdata_dmem
    );
        instance_uart_top : entity work.uart_top
        generic map(
            CLK_FREQ => CLK_FREQ,
            BAUD_RATE => BAUD_RATE
        )
        port map(
            clk => clk,
            rst => rst,
            addr_uart => addr(3 downto 0),
            we_uart => uart_we,
            re_uart => uart_re,
            wdata_uart => wdata,
            rdata_uart => bus_rdata_uart,
            uart_tx => uart_tx,
            uart_rx => uart_rx
        );

    -- exact regions, anything else selects nothing (and trapped by ex)
    sel_dmem_next  <= '1' when in_mem(addr, ADDR_WIDTH) else '0';
    sel_clint_next <= '1' when in_region(addr, CLINT_BASE, CLINT_BITS) else '0';
    sel_uart_next  <= '1' when in_region(addr, UART_BASE, UART_BITS) else '0';
  --in_region : from config_pkg.vhd
    sel_gpu_regs_next <= '1' when in_region(addr, GPU_REGS_BASE, GPU_REGS_BITS) else '0';
    sel_gpu_imem_next <= '1' when in_region(addr, GPU_IMEM_BASE, GPU_IMEM_BITS) else '0';
    sel_window_next   <= '1' when in_region(addr, WINDOW_BASE,   WINDOW_BITS)   else '0';

    -- select read and write enables depending on the signals above
    dmem_re  <= re when sel_dmem_next  = '1' else '0';
    dmem_we  <= we when sel_dmem_next  = '1' else "0000";
    clint_we <= we when sel_clint_next = '1' else "0000";
    uart_we <= we when sel_uart_next = '1' else "0000";
    uart_re <= re when sel_uart_next = '1' else '0';
    
    gpu_regs_we <= we when sel_gpu_regs_next = '1' else "0000";
    gpu_imem_we <= we when sel_gpu_imem_next = '1' else "0000";
    window_we   <= we when sel_window_next   = '1' else "0000";
    
    process(clk)
        begin 
        -- the address decode here does not need a reset, 
        --and the peripherals do resets on their own
       --clint_mtip <= '0'; -- already assigned
            -- 
  -- in short: 
       -- next decodes the current bus address and selects the current deivce. enables are 
       -- built from next in the same cycle
       --reg holds the previous next, needed because a device returns read data one clock
       -- after the read signal, so the rdata mux picks the device that is returning data now
       -- there is a mux only for reads because for writes every device has a write line with wr enable
        if rising_edge(clk) then
            if rst = '1' then
                sel_dmem_reg  <= '0';
                sel_clint_reg <= '0';
                sel_uart_reg  <= '0';
                sel_gpu_regs_reg <= '0';
                sel_window_reg <= '0';
            else
                sel_dmem_reg  <= sel_dmem_next;
                sel_clint_reg <= sel_clint_next;
                sel_uart_reg  <= sel_uart_next;
                sel_gpu_regs_reg <= sel_gpu_regs_next;
                sel_window_reg <= sel_window_next;
            end if;
        end if;
    end process;
     rdata <= bus_rdata_dmem  when sel_dmem_reg  = '1' else
              bus_rdata_clint when sel_clint_reg = '1' else
              bus_rdata_uart when sel_uart_reg = '1' else 
              -- no imem entry because cpu does not read gpu imem
              gpu_regs_rdata  when sel_gpu_regs_reg = '1' else
              window_rdata    when sel_window_reg   = '1' else
       (others => '0');                       -- unmapped address: reads 0
end Behavioral;
