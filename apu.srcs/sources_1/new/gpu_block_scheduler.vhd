----------------------------------------------------------------------------------
-- Company: 
-- Engineer: 
-- 
-- Create Date: 12/25/2026 09:14:11 AM
-- Design Name: 
-- Module Name: gpu_block_scheduler - Behavioral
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
use work.config_pkg.all;   -- XLEN

-- gives blocks to the sm one at a time and waits for each to finish before giving the next.
-- a block is only its number (block_id) and the gid of its first thread (gid_base = block_id * block_dim)
-- it connects to sm and to gpu_regfile only
--state machine:
--   IDLE  --start-->  ISSUE  --block_ready-->  WAIT  --block_done, was not last-->  ISSUE
--                                                    --block_done, was last----->  IDLE (grid_done pulse)
--   abort from any state -> IDLE

entity gpu_block_scheduler is
    port (
        clk         : in  std_logic;
        rst         : in  std_logic;
        -- from gpu_ctrl_regs (not the same as gpu_regfile!!)
        start       : in  std_logic; -- 1 cycle pulse
        abort       : in  std_logic;   -- stop now
        grid_dim    : in  unsigned(XLEN-1 downto 0);-- both dims are constants
        block_dim   : in  unsigned(4 downto 0); -- 1 to 16
        -- from sm
        block_ready : in  std_logic;  
        block_done  : in  std_logic;  
        -- to gpu_ctrl_regs
        busy        : out std_logic; -- STATUS.BUSY bit
        grid_done   : out std_logic; -- 1 cycle pulse, gpu_ctrl_regs sets STATUS.DONE bit
        -- to sm
        block_valid : out std_logic;                  
        block_id    : out unsigned(XLEN-1 downto 0);
        gid_base    : out unsigned(XLEN-1 downto 0)
    );
end gpu_block_scheduler;

architecture Behavioral of gpu_block_scheduler is
    type state_t is (IDLE, ISSUE, WAIT_FOR_DONE);
    signal state    : state_t := IDLE;
    signal id_r     : unsigned(XLEN-1 downto 0) := (others => '0');
    signal base_r   : unsigned(XLEN-1 downto 0) := (others => '0');
    signal done_r   : std_logic := '0';
    signal last_s   : std_logic;
begin
    -- check if the block now running is the last one of the grid
    last_s <= '1' when id_r = grid_dim - 1 else '0';

    process(clk)
    begin
        if rising_edge(clk) then
            done_r <= '0'; --pulse =high only in the cycle it is set
            if rst = '1' or abort = '1' then
                state  <= IDLE;
                id_r   <= (others => '0');
                base_r <= (others => '0');
            else
                case state is
                    when IDLE =>
                        if start = '1' then
                            id_r   <= (others => '0');
                            base_r <= (others => '0');
                            state  <= ISSUE;
                        end if;

                    when ISSUE =>
                        --valid and ready in the same cycle: the sm takes the block
                        if block_ready = '1' then
                            state <= WAIT_FOR_DONE;
                        end if;

                    when WAIT_FOR_DONE =>
                        if block_done = '1' then
                            if last_s = '1' then
                                done_r <= '1';
                                state  <= IDLE;
                            else
                                --next block: gid_base grows by block_dim
                                id_r   <= id_r + 1;
                                base_r <= base_r + block_dim;
                                state  <= ISSUE;
                            end if;
                        end if;
                end case;
            end if;
        end if;
    end process;

    block_valid <= '1' when state = ISSUE else '0';
    block_id    <= id_r;
    gid_base    <= base_r;
    busy        <= '0' when state = IDLE else '1';
    grid_done   <= done_r;
end Behavioral;
