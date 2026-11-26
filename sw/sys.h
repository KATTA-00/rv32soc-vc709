/* System call numbers (a7) shared by kernel and user code. */
#ifndef SYS_H
#define SYS_H
#define SYS_EXIT    0   /* (code)                     -> no return            */
#define SYS_WRITE   1   /* (buf, len)                 -> len or -1            */
#define SYS_GETC    2   /* ()                         -> char (blocks)        */
#define SYS_SLEEP   3   /* (ticks)                    -> 0                    */
#define SYS_YIELD   4   /* ()                         -> 0                    */
#define SYS_GETPID  5   /* ()                         -> pid                  */
#define SYS_UPTIME  6   /* ()                         -> ticks since boot     */
#define SYS_SPAWN   7   /* (name, arg, background)    -> pid, -1 unknown, -2 full */
#define SYS_WAIT    8   /* (pid)                      -> exit code (blocks)   */
#define SYS_KILL    9   /* (pid)                      -> 0 or -1              */
#define SYS_PS      10  /* ()                         -> 0, prints task table */
#define SYS_HALT    11  /* (code)                     -> no return            */

#define TICK_HZ 100
#endif
