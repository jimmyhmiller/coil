@ Minimal crt0 for qemu-system-arm -M versatilepb. No libc, OS, or firmware. It runs
@ riscv32/answer.coil, and ends QEMU by semihosting.
.arch armv5t
.arm
.section .text.boot, "ax"
.globl _start
_start:
    @ An ARM7TDMI reads an unaligned word turned round and says nothing. This one is told
    @ to fault instead, so the program does not get as far as saying that it is right.
    mrc p15, 0, r0, c1, c0, 0
    orr r0, r0, #2
    mcr p15, 0, r0, c1, c0, 0
    ldr sp, =_stack_top
    ldr r0, =__bss_start
    ldr r1, =__bss_end
    mov r2, #0
1:
    cmp r0, r1
    strlo r2, [r0], #4
    blo 1b

    mov r0, #6
    ldr r4, =esp32c3_smoke.answer   @ whose last bit says that it is Thumb's
    mov lr, pc
    bx r4
    cmp r0, #42
    ldreq r4, =success
    ldrne r4, =failure
    ldreq r5, =0x20026      @ ADP_Stopped_ApplicationExit: QEMU exits with 0
    ldrne r5, =0x20023      @ ADP_Stopped_RunTimeErrorUnknown: with 1

    ldr r6, =0x101f1000     @ the PL011's data register
2:
    ldrb r0, [r4], #1
    cmp r0, #0
    strne r0, [r6]
    bne 2b

    mov r0, #0x18           @ SYS_EXIT
    mov r1, r5
    svc 0x123456
3:
    b 3b

.section .rodata
success: .asciz "coil armv4t: ok\n"
failure: .asciz "coil armv4t: fail\n"
