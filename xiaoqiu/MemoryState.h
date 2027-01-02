// 小秋 · 全局内核状态（单一编译单元，跨 TU 共享）
#import <Foundation/Foundation.h>
#import <mach/mach.h>

extern mach_port_t 任务端口;
extern BOOL xq_kernel_ready;
extern uint64_t xq_slide;
extern NSString* xq_machine;
extern NSString* xq_osbuild;
extern NSString* xq_kernel_log;

// 线程安全地初始化 Terminus 内核读写并获取 ShadowTrackerExt 的 task port
void 小秋确保内核就绪(void);
// 进程运行中重新获取游戏 task port（游戏重启后仍需能连上）
BOOL 小秋刷新游戏端口(void);
// 内核初始化失败后允许重试
void 小秋重置内核初始化(void);
