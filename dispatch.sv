`default_nettype none
`timescale 1ns/1ns

module dispatch #(
    parameter int NUM_CORES = 2,
    parameter int THREADS_PER_BLOCK = 4,
    parameter int PRIORITY_BITS = 2
) (
    input  wire clk,
    input  wire reset,
    input  wire start,

    input  wire [7:0] thread_count,

    input  wire [NUM_CORES-1:0] core_done,
    output reg  [NUM_CORES-1:0] core_start,
    output reg  [NUM_CORES-1:0] core_reset,
    output reg  [7:0] core_block_id      [NUM_CORES-1:0],
    output reg  [$clog2(THREADS_PER_BLOCK):0] core_thread_count [NUM_CORES-1:0],

    output reg done
);

    // total blocks
    wire [7:0] total_blocks;
    assign total_blocks = (thread_count + THREADS_PER_BLOCK - 1) / THREADS_PER_BLOCK;

    // priority queue storage
    reg [PRIORITY_BITS-1:0] block_priority [0:255];
    reg [7:0]               block_order    [0:255];
    reg [7:0]               queue_head;

    // LFSR
    reg [7:0] lfsr;

    // counters
    reg [7:0] blocks_dispatched;
    reg [7:0] blocks_done;

    // States 
    typedef enum logic [1:0] {
        IDLE     = 2'b00,
        BUILDING = 2'b01,
        RUNNING  = 2'b10
    } state_t;
    state_t state;

    // Declare loop/temp variables. 
    int head_next;
    int disp_next;
    int done_next;
    int i, j;
    reg [7:0]               key_block;
    reg [PRIORITY_BITS-1:0] key_pri;
    reg [7:0]               lfsr_tmp;

    // Build queue with blocking assignments (combinational array writes).
    task automatic build_priority_queue;
        begin
            lfsr_tmp = lfsr;

            // init order + random priorities
            for (i = 0; i < total_blocks; i++) begin
                lfsr_tmp = {lfsr_tmp[6:0], (lfsr_tmp[7] ^ lfsr_tmp[5] ^ lfsr_tmp[4] ^ lfsr_tmp[3])};
                block_priority[i] = lfsr_tmp[PRIORITY_BITS-1:0];
                block_order[i]    = i[7:0];
            end

            // insertion sort (descending priority)
            for (i = 1; i < total_blocks; i++) begin
                key_block = block_order[i];
                key_pri   = block_priority[key_block];
                j = i;

                while (j > 0 && block_priority[block_order[j-1]] < key_pri) begin
                    block_order[j] = block_order[j-1];
                    j--;
                end
                block_order[j] = key_block;
            end

            lfsr = lfsr_tmp;
        end
    endtask

    always @(posedge clk) begin
        if (reset) begin
            done              <= 1'b0;
            blocks_dispatched <= 8'd0;
            blocks_done       <= 8'd0;
            queue_head        <= 8'd0;
            lfsr              <= 8'hAC;
            state             <= IDLE;

            for (int c = 0; c < NUM_CORES; c++) begin
                core_start[c]        <= 1'b0;
                core_reset[c]        <= 1'b1;
                core_block_id[c]     <= 8'd0;
                core_thread_count[c] <= THREADS_PER_BLOCK[$clog2(THREADS_PER_BLOCK):0];
            end

        end else begin

            for (int c = 0; c < NUM_CORES; c++)
                core_start[c] <= 1'b0;

            case (state)

                IDLE: begin
                    if (start) begin
                        done              <= 1'b0;
                        blocks_dispatched <= 8'd0;
                        blocks_done       <= 8'd0;
                        queue_head        <= 8'd0;

                        // Build Priority queue
                        build_priority_queue();

                        for (int c = 0; c < NUM_CORES; c++) begin
                            core_reset[c] <= 1'b1;
                            core_start[c] <= 1'b0;
                        end

                        state <= BUILDING;
                    end
                end

                BUILDING: begin
                    state <= RUNNING;
                end

                RUNNING: begin

                    if (!start) begin
                        state <= IDLE;
                    end else begin

                        // Accumulate head + dispatched updates in one cycle
                        head_next = queue_head;
                        disp_next = blocks_dispatched;

                        // dispatch onto cores coming out of reset
                        for (int c = 0; c < NUM_CORES; c++) begin
                            if (core_reset[c]) begin
                                core_reset[c] <= 1'b0;

                                if (disp_next < total_blocks) begin
                                    automatic logic [7:0] bid;
                                    bid = block_order[head_next];

                                    core_start[c]    <= 1'b1;
                                    core_block_id[c] <= bid;
                                    if (bid == total_blocks - 8'd1)
                                        core_thread_count[c] <=
                                            ($clog2(THREADS_PER_BLOCK)+1)'(
                                                thread_count -
                                                (16'(bid) * 16'(THREADS_PER_BLOCK))
                                            );
                                    else
                                        core_thread_count[c] <=
                                            THREADS_PER_BLOCK[$clog2(THREADS_PER_BLOCK):0];

                                    head_next++;
                                    disp_next++;
                                end
                            end
                        end

                        queue_head        <= head_next[7:0];
                        blocks_dispatched <= disp_next[7:0];

                        // completion handling
                        done_next = blocks_done;

                        for (int c = 0; c < NUM_CORES; c++) begin
                            if (!core_reset[c] && !core_start[c] && core_done[c]) begin
                                core_reset[c] <= 1'b1;
                                done_next++;
                            end
                        end

                        blocks_done <= done_next[7:0];

                        if (done_next == total_blocks)
                            done <= 1'b1;

                    end // start
                end // RUNNING

                default: state <= IDLE;

            endcase
        end
    end

endmodule