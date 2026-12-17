----------------------------------------------------------------------------------
-- Company: 
-- Engineer: 
-- 
-- Create Date: 11/12/2026 08:45:35 AM
-- Design Name: 
-- Module Name: uart_top - Behavioral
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

-- Uncomment the following library declaration if instantiating
-- any Xilinx leaf cells in this code.
--library UNISIM;
--use UNISIM.VComponents.all;

entity uart_top is
  Generic(
        CLK_FREQ : integer := 100000000;
        BAUD_RATE : integer := 115200
  );
  Port ( 
        clk: in std_logic;
        rst : in  std_logic;
        uart_rx : in std_logic := '1';
        addr_uart : in std_logic_vector(3 downto 0);
        re_uart : in std_logic := '0';
        we_uart : in std_logic_vector(3 downto 0);
        wdata_uart : in std_logic_vector(31 downto 0);
        --
        rdata_uart : out std_logic_vector(31 downto 0);
        uart_tx : out std_logic
  );
end uart_top;

architecture Behavioral of uart_top is
    signal tx_stb : std_logic := '0';
    signal tx_busy : std_logic := '0';
    signal tx_data : std_logic_vector(7 downto 0) := (others => '0');
    
    signal rx_stb : std_logic := '0';
    signal rx_busy : std_logic := '0';   -- receiver mid-frame; not read by software yet
    signal rx_valid : std_logic := '0';
    signal rx_hold : std_logic_vector(7 downto 0):= (others => '0');
    signal rx_data : std_logic_vector(7 downto 0) := (others => '0');

    signal tx_hold      : std_logic_vector(7 downto 0) := (others => '0'); -- byte waiting for the transmitter
    signal tx_hold_full : std_logic := '0';
    signal wr_txdata    : std_logic;   -- write to TXDATA this cycle
    signal rd_rxdata    : std_logic;   -- read of RXDATA this cycle
    signal rx_ferr      : std_logic := '0';   -- from uart_rx, with rx_stb
    signal rx_overrun   : std_logic := '0';   -- a byte arrived before the previous one was read
    signal rx_frame_err : std_logic := '0';   -- a byte arrived with a bad stop bit


begin
    instance_uart_tx :entity  work.uart_tx
        generic map(
            CLK_FREQ => CLK_FREQ,
            BAUD_RATE => BAUD_RATE
        )
        port map(
            clk => clk,
            rst => rst,
            din => tx_data,
            stb => tx_stb,
            busy => tx_busy,
            tx => uart_tx
        ); 
    instance_uart_rx :entity  work.uart_rx
        generic map(
            CLK_FREQ => CLK_FREQ,
            BAUD_RATE => BAUD_RATE
        )
        port map(
            clk => clk,
            rst => rst,
            dout => rx_data,
            stb => rx_stb,
            busy => rx_busy,
            ferr => rx_ferr,
            rx => uart_rx
        );
    --tx strobe pulses when write enabled and the selected addr_uart is 0000
    -- a write goes to the holding register, the transmitter takes it from there when idle
    wr_txdata <= '1' when we_uart(0) = '1' and addr_uart = x"0" else '0';
    rd_rxdata <= '1' when re_uart = '1' and addr_uart = x"8" else '0';
    tx_stb  <= tx_hold_full and not tx_busy;
    tx_data <= tx_hold;
    process(clk) is
    begin
        if rising_edge(clk) then
            if rst = '1' then
                rdata_uart <= (others => '0');
                rx_valid <='0';
                rx_hold <= (others => '0');
                tx_hold_full <= '0';
                rx_overrun <= '0';
                rx_frame_err <= '0';
            else
                case addr_uart is
                    when "0100" => --status reg checked by software:
                                   --sw reads when rx valid is w and writes when tx_busy is 0
                        -- bit 0: a write now would be lost, bit 4: a byte is still being sent
                        rdata_uart <= (0 => tx_hold_full, 1 => rx_valid, 2 => rx_overrun,
                                       3 => rx_frame_err, 4 => tx_busy or tx_hold_full, others => '0');

                    when "1000" => -- if rx_valid =1, meaning a byte has been received, sw reads it from 0x0100_0008
                        if (re_uart ='1') then
                            rdata_uart <= std_logic_vector(resize(unsigned(rx_hold), 32));
                            rx_valid <= '0';
                            rx_overrun <= '0';     -- the error flags belong to the byte just read
                            rx_frame_err <= '0';
                        else
                            rdata_uart <= (others => '0');
                        end if;
                when others =>
                    rdata_uart <= (others => '0');
                end case;
                if (rx_stb ='1') then
                    rx_valid <= '1';
                    rx_hold <= rx_data;
                    -- the old byte is lost, unless it is being read in this same cycle
                    if rx_valid = '1' and rd_rxdata = '0' then
                        rx_overrun <= '1';
                    end if;
                    if rx_ferr = '1' then
                        rx_frame_err <= '1';
                    end if;
                end if;
                -- tx holding register: emptied when the transmitter takes the byte,
                -- filled by a write if it is empty or being emptied now (a write to a full one is dropped)
                if tx_stb = '1' then
                    tx_hold_full <= '0';
                end if;
                if wr_txdata = '1' and (tx_hold_full = '0' or tx_stb = '1') then
                    tx_hold <= wdata_uart(7 downto 0);
                    tx_hold_full <= '1';
                end if;
            end if;
        end if;
    end process;
    
end Behavioral;
