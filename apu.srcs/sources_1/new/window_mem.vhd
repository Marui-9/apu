----------------------------------------------------------------------------------
-- Company: 
-- Engineer: 
-- 
-- Create Date: 12/27/2026 08:18:10 AM
-- Design Name: 
-- Module Name: window_mem - Behavioral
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
use work.config_pkg.all;   -- WINDOW_BITS
use work.gpu_pkg.all;      -- N_BANKS, win_row_arr, bank_we_arr

-- Uncomment the following library declaration if instantiating
-- any Xilinx leaf cells in this code.
--library UNISIM;
--use UNISIM.VComponents.all;

--shared window is 64KiB and starts at 0x9000_0000 = WINDOW_BASE
-- the memory only looks at the 0x0000 lower 16 bits, which is enough to address the 64kKiB (like all other modules connected to the bus)
-- 16-bit window offset = | row: 15:4 (12 bits) | bank: 3:2 | byte: 1:0 |
-- since all 4 lanes need to be able to access it in parallel, it is 4 instances
-- of memory.vhd for a total of 4 read and 4 write ports, with ADDR_WIDTH = 12
-- no need for more since gpu and cpu will not be writing it at the same time
    -- (one could have done a dual-port new memory vhdl entity to let both cpu and gpu access it, 
    -- but I am lazy, so instead of that I made the rule that they don't use it at the same time
    -- hence only a mux is needed, and the cpu can still write single bytes through the bus
    --thank you for coming to my ted talk).
-- bank addr width is 14 because 64kib / 4 = 16 kib = 2^14 bytes (4096 words each)
-- reads and writes to this memory by the cpu happen through the bus
-- the bus passes to window a 32 bit rdata and a 4-bit write enable
entity window_mem is
    generic (
        INIT_FILE : string := "gpu_empty.mem"   -- memory.vhd needs a file; this one is empty
    );
    port (
        clk       : in  std_logic;
        busy      : in  std_logic; -- if 1, then gpu owns the banks and cpu cannot write
                                -- cpu technically CAN read while GPU is working, but it shouldn't
                                -- (it would see whatever data the gpu is working on)
        -- cpu side, from mmio, to write
        cpu_addr  : in  std_logic_vector(WINDOW_BITS-1 downto 0); -- byte offset in the window
        cpu_we    : in  std_logic_vector(3 downto 0);             -- window_we from mmio
        cpu_wdata : in  std_logic_vector(31 downto 0);            -- bus wdata, already in byte position
        -- for cpu to read through bus
        window_rdata : out std_logic_vector(31 downto 0); 
        -- gpu side, from the lsu crossbar: one row, byte enables and word per bank
        gpu_row   : in  win_row_arr;
        gpu_we    : in  bank_we_arr;
        gpu_wdata : in  bank_word_arr;
        -- every bank's word, 1 cycle after the address (the cpu read mux and the lsu pick from it)
        bank_rdata : out bank_word_arr
    );
end window_mem;

architecture Behavioral of window_mem is
    --addr(3:2)  picks the bank
    --addr(15:4) picks the row
    --addr(1:0)  is the byte inside the word, handled by the byte enable window_we

    type bank_addr_arr is array (0 to N_BANKS-1) of std_logic_vector(WINDOW_BITS-3 downto 0);  -- 14-bit byte address
    -- cpu_ = input
    signal cpu_row   : std_logic_vector(WINDOW_BITS-5 downto 0);   -- addr(15:4)
    signal cpu_bank  : natural range 0 to N_BANKS-1;              -- addr(3:2)
    --bank signals address all 4 at once
    signal bank_addr : bank_addr_arr;   -- to memory.vhd: row & "00", it drops bits 1:0 again
    signal bank_we   : bank_we_arr;
    signal bank_wdata : bank_word_arr;
    -- for the cpu to read from any bank through the bus
    signal cpu_bank_sel : natural range 0 to N_BANKS-1;
begin
    cpu_row  <= cpu_addr(WINDOW_BITS-1 downto 4);
    cpu_bank <= to_integer(unsigned(cpu_addr(3 downto 2)));
    
    process(clk)
    begin
        if rising_edge(clk) then
        -- since read responds one cycle later, remember which bank was asked in prev cycle
            cpu_bank_sel <= cpu_bank;
        end if;
    end process;
    window_rdata <= bank_rdata(cpu_bank_sel);

    bank_mux : process(all)
    begin
        for b in 0 to N_BANKS-1 loop
            if busy = '1' then
                -- each bank gets the row the crossbar chose for it
                bank_addr(b)  <= gpu_row(b) & "00";
                bank_we(b)    <= gpu_we(b);
                bank_wdata(b) <= gpu_wdata(b);
            else
                -- all 4 banks see the cpu row, only the one picked by addr(3:2) is written
                bank_addr(b)  <= cpu_row & "00";
                bank_wdata(b) <= cpu_wdata;
                -- cpu byte enables only reach the bank that holds the word; cpu writes are dropped while busy
                if cpu_bank = b then
                    bank_we(b) <= cpu_we;
                else
                    bank_we(b) <= "0000";
                end if;
            end if;
        end loop;
    end process;

    -- 4 banks of 4096 words, memory.vhd takes a byte address and uses bits ADDR_WIDTH+1 downto 2
    bank0 : entity work.memory
        generic map ( 
            ADDR_WIDTH => WINDOW_BITS-4, 
            INIT_FILE => INIT_FILE 
        )
        port map (
            clk   => clk,
            en    => '1',
            we    => bank_we(0),
            addr  => std_logic_vector(resize(unsigned(bank_addr(0)), 32)),
            wdata => bank_wdata(0),
            rdata => bank_rdata(0)
        );

    bank1 : entity work.memory
        generic map ( 
            ADDR_WIDTH => WINDOW_BITS-4, 
            INIT_FILE => INIT_FILE 
        )
        port map (
            clk   => clk,
            en    => '1',
            we    => bank_we(1),
            addr  => std_logic_vector(resize(unsigned(bank_addr(1)), 32)),
            wdata => bank_wdata(1),
            rdata => bank_rdata(1)
        );

    bank2 : entity work.memory
        generic map ( 
            ADDR_WIDTH => WINDOW_BITS-4, 
            INIT_FILE => INIT_FILE 
        )
        port map (
            clk   => clk,
            en    => '1',
            we    => bank_we(2),
            addr  => std_logic_vector(resize(unsigned(bank_addr(2)), 32)),
            wdata => bank_wdata(2),
            rdata => bank_rdata(2)
        );

    bank3 : entity work.memory
        generic map ( 
            ADDR_WIDTH => WINDOW_BITS-4, 
            INIT_FILE => INIT_FILE 
        )
        port map (
            clk   => clk,
            en    => '1',
            we    => bank_we(3),
            addr  => std_logic_vector(resize(unsigned(bank_addr(3)), 32)),
            wdata => bank_wdata(3),
            rdata => bank_rdata(3)
        );


end Behavioral;
