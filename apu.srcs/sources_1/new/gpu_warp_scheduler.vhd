----------------------------------------------------------------------------------
-- Company: 
-- Engineer: 
-- 
-- Create Date: 12/27/2026 10:19:17 PM
-- Design Name: 
-- Module Name: gpu_warp_scheduler - Behavioral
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
use work.gpu_pkg.all;      

-- Uncomment the following library declaration if using
-- arithmetic functions with Signed or Unsigned values
--use IEEE.NUMERIC_STD.ALL;

-- Uncomment the following library declaration if instantiating
-- any Xilinx leaf cells in this code.
--library UNISIM;
--use UNISIM.VComponents.all;

--overall workflow: it's essentially managing 4 instances of the same warp state machine 
                  --which is done by acting on the internal registers here:
                  -- warp_state, warp_pc, mask, launch mask

-- remember a warp is 4 threads that execute the same instruction at once on different data.
--warp scheduler is responsible for taking a block and commanding the execution lanes. 
--Each warp gets a pc and a mask and a state (READY)
--The warp scheduler holds ready warps in a table of 4 (since block dim=16)
--At every cycle a ready warp from the table is picked and issued to the execution units. 
--Result is written back to shared window, write back updates the regfile.
--Instruction reports back to warp scheduler and retires. 
--Once all 4 (or less) warps are done, the block is done. a block done signal is passed to the top scheduler, which can then offer another block.


-- warp state machine:
--   IDLE  --start-->  READY(in table) --issued-->  BUSY  --retire ordinary instr -->  READY , update pc
--                                                        --retire exit instr  ----->  DONE
                                                          --retire barrier instr ---> AT_BARRIER
--   AT_BARRIER --no warp READY or BUSY (all AT_BARRIER, DONE or IDLE)-->  READY
--   abort from any state -> IDLE

--bitmask 
--is a write enable for the lanes. They still execute anyway (they get the control signals), 
-- but anything that would have an effect (mem, wb, branch) is blocked.
--preventing execution altogether would need separate control or clock gating for each lane. 
-- bitmask gets updated on pred and rstm instructions only

--PC
--The block gives the start and when it begins, every warp's PC is set to KERNEL_PC. 
--From then on, each warp moves its own PC forward: +4 for most, +imm for beq / bne / bany taken, jal, +(rs1 + imm) and not 1 for jalr

--the managing of the state machine is done with three processes: summary, pick  (both combinatorial) and table (clocked)
    -- summary just reads the current warp states and edits informative variables
    -- pick is just round robin scheduler: it takes the warp after the last one (last_w), then the one after that (iter over k), wrapping around (mod)
    -- table is the one that issues the controls:
        -- if rst/abort, set state to idle, pc and mask are overwritten anyway so they don't need reset
        -- block start: pick kernel pc and masks (launch mask = which lanes hold a real thread, set once, mask = active lanes, can change while running)
        -- "normal" cycle where several warp state transitions can happen (barrier, issue, retire)

entity gpu_warp_scheduler is
    port (
        clk  : in  std_logic;
        rst  : in  std_logic;
        abort  : in  std_logic;                     
        -- from gpu_ctrl_regs (constant while busy)
        kernel_pc    : in  unsigned(XLEN-1 downto 0);
        block_dim  : in  unsigned(4 downto 0);          
        -- block handshake with gpu_block_scheduler
        block_valid : in  std_logic;
        block_ready    : out std_logic;   -- all warps idle
        block_done     : out std_logic;  -- pulse
        -- issue: to fetch
        issue_ready : in  std_logic;   -- pipeline can take an instruction this cycle
        -- retire: from wb
        retire_valid : in  std_logic;
        retire_warp  : in  warp_id_t;
        retire_pc    : in  unsigned(XLEN-1 downto 0);  -- next pc: pc+4, branch / jal / jalr target
        retire_mask  : in  lane_mask_t;  -- new mask (pred), or the old one passed through
        retire_rstm  : in  std_logic;   -- rstm: mask <= launch_mask
        retire_barrier : in  std_logic;
        retire_exit    : in  std_logic;
        --
        issue_valid    : out std_logic;   -- a warp is ready
        issue_warp     : out warp_id_t;
        issue_pc       : out unsigned(XLEN-1 downto 0);
        issue_mask     : out lane_mask_t;
        instr_issued   : out std_logic -- to gpu_ctrl_regs INSTRS counter
    );
end gpu_warp_scheduler;

architecture Behavioral of gpu_warp_scheduler is
    -- the warp table: 4 entries of each field, plain registers
    signal pc_t     : pc_arr    := (others => (others => '0'));
    signal mask_t   : mask_arr  := (others => (others => '0'));
    signal launch_t : mask_arr  := (others => (others => '0')); -- lanes that hold a real thread
    signal state_t  : state_arr := (others => IDLE);

    signal last_w   : integer range 0 to N_WARPS-1 := N_WARPS-1; -- last warp issued, round robin starts after it
    signal pick_w   : integer range 0 to N_WARPS-1;
    signal pick_ok  : std_logic;
    signal fire     : std_logic; -- issue happens this cycle

    signal all_idle    : std_logic;
    signal done_s      : std_logic;
    signal release_s   : std_logic;
    signal start_s     : std_logic;
begin
    -- variables that make reading the table easier from the current states
    summary : process(all)
        variable any_run  : boolean;-- = some warp READY or BUSY
        variable any_done : boolean;
        variable all_off  : boolean;-- = every warp IDLE (vhdl case unsensitive, so "idle" would hide IDLE)
        variable finished      : boolean;-- = every warp DONE or IDLE
    begin
        any_run := false; 
        any_done := false; 
        all_off := true; 
        finished := true;
        for w in 0 to N_WARPS-1 loop
            if state_t(w) = READY or state_t(w) = BUSY then any_run := true; end if;
            if state_t(w) = DONE then any_done := true; end if;
            if state_t(w) /= IDLE then all_off := false; end if;
            if state_t(w) /= DONE and state_t(w) /= IDLE then finished := false; end if;
        end loop;
        all_idle  <= '1' when all_off else '0';
        -- "any_done" so it does not fire while nothing is running
        done_s    <= '1' when finished and any_done else '0';
        -- if nobody can run, the only warps left are at the barrier (or finished): let them go
        release_s <= '0' when any_run else '1';
    end process;

    start_s <= block_valid and all_idle;

    -- round robin: look at last_w+1, last_w+2, ... and take the first READY warp
    pick : process(all)
        variable w : integer range 0 to N_WARPS-1;
    begin
        pick_ok <= '0';
        pick_w  <= 0;
        for k in 1 to N_WARPS loop
            w := (last_w + k) mod N_WARPS;
            if state_t(w) = READY then
                pick_ok <= '1';
                pick_w  <= w;
                exit;
            end if;
        end loop;
    end process;

    fire <= pick_ok and issue_ready;

    table : process(clk)
        variable r : integer range 0 to N_WARPS-1;
    begin
        if rising_edge(clk) then
            if rst = '1' or abort = '1' then
                state_t <= (others => IDLE);
                last_w  <= N_WARPS-1; -- reset last warp to 4 so thread 0 gets picked 

            elsif start_s = '1' then
                -- new block: thread number of lane i in warp w is 4w+i
                for w in 0 to N_WARPS-1 loop
                    pc_t(w) <= kernel_pc;
                    for i in 0 to N_LANES-1 loop
                        if to_unsigned(N_LANES*w + i, 5) < block_dim then
                            launch_t(w)(i) <= '1';
                            mask_t(w)(i)   <= '1';
                        else
                            launch_t(w)(i) <= '0';
                            mask_t(w)(i)   <= '0';
                        end if;
                    end loop;
                    -- a warp with at least lane 0 used is launched
                    if to_unsigned(N_LANES*w, 5) < block_dim then
                        state_t(w) <= READY;
                    else
                        state_t(w) <= IDLE;
                    end if;
                end loop;
                last_w <= N_WARPS-1;   -- so warp 0 goes first

            else
                -- barrier release and block end look at the old states, so they never clash with issue / retire
                for w in 0 to N_WARPS-1 loop
                    if release_s = '1' and state_t(w) = AT_BARRIER then
                        state_t(w) <= READY;
                    end if;
                    if done_s = '1' and state_t(w) = DONE then
                        state_t(w) <= IDLE;
                    end if;
                end loop;

                -- issue: the picked warp is READY, so it can not be the one retiring
                if fire = '1' then
                    state_t(pick_w) <= BUSY;
                    last_w          <= pick_w;
                end if;

                -- retire: only a BUSY warp can retire (ignores leftovers after an abort)
                r := to_integer(unsigned(retire_warp));
                if retire_valid = '1' and state_t(r) = BUSY then
                    pc_t(r) <= retire_pc;
                    if retire_rstm = '1' then
                        mask_t(r) <= launch_t(r);
                    else
                        mask_t(r) <= retire_mask;
                    end if;
                    if retire_exit = '1' then
                        state_t(r) <= DONE;
                    elsif retire_barrier = '1' then
                        state_t(r) <= AT_BARRIER;
                    else
                        state_t(r) <= READY;
                    end if;
                end if;
            end if;
        end if;
    end process;

    block_ready  <= all_idle;
    block_done   <= done_s;

    issue_valid  <= pick_ok;
    issue_warp   <= std_logic_vector(to_unsigned(pick_w, 2));
    issue_pc     <= pc_t(pick_w);
    issue_mask   <= mask_t(pick_w);
    instr_issued <= fire;
end Behavioral;
