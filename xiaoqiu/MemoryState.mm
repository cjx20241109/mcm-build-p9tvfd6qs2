// 小秋 · 全局内核状态实现
#import "MemoryState.h"
#import "krw.h"
#import <mach/mach.h>
#import <mach-o/dyld_images.h>
#import <sys/sysctl.h>
#import <sys/utsname.h>
#import <string.h>

mach_port_t 任务端口 = MACH_PORT_NULL;
BOOL xq_kernel_ready = NO;
uint64_t xq_slide = 0;
NSString* xq_machine = @"";
NSString* xq_osbuild = @"";

static NSDictionary* xq_lara = nil;
static NSDictionary* xq_extra = nil;
static dispatch_once_t xq_init_once;

extern "C" {
    kern_return_t mach_vm_read_overwrite(vm_map_t target_task, mach_vm_address_t address, mach_vm_size_t size, mach_vm_address_t data, mach_vm_size_t *outsize);
    struct xq_dyld_image_info64 {
        mach_vm_address_t imageLoadAddress;
        mach_vm_address_t imageFilePath;
        mach_vm_size_t    imageFileModDate;
    };
    struct xq_dyld_all_image_infos64 {
        uint32_t            version;
        uint32_t            infoArrayCount;
        mach_vm_address_t   infoArray;
        dyld_image_notifier notification;
        bool                processDetachedFromSharedRegion;
        bool                libSystemInitialized;
        mach_vm_address_t   dyldImageLoadAddress;
        mach_vm_address_t   jitInfo;
        mach_vm_address_t   dyldVersion;
        mach_vm_address_t   errorMessage;
        uint64_t            terminationFlags;
        mach_vm_address_t   coreSymbolicationShmPage;
        uint64_t            systemOrderFlag;
        uint64_t            uuidArrayCount;
        mach_vm_address_t   uuidArray;
        mach_vm_address_t   dyldAllImageInfosAddress;
        uint64_t            initialImageCount;
        uint64_t            errorKind;
        mach_vm_address_t   errorClientOfDylibPath;
        mach_vm_address_t   errorTargetDylibPath;
        mach_vm_address_t   errorSymbol;
        uint64_t            sharedCacheSlide;
    };
}

static uint64_t xq_kread64(uint64_t addr) {
    uint64_t v = 0;
    if (krw_kreadbuf(addr, &v, sizeof(v)) != KRWStatusOK) return 0;
    return v;
}

static uint64_t xq_off(NSDictionary* d, NSString* key) {
    id v = d[key];
    if (!v) return 0;
    if ([v isKindOfClass:[NSNumber class]]) return [v unsignedLongLongValue];
    if ([v isKindOfClass:[NSString class]]) {
        NSScanner* sc = [NSScanner scannerWithString:v];
        unsigned int n = 0;
        if ([sc scanHexInt:&n]) return n;
        return [v longLongValue];
    }
    return 0;
}

static BOOL 小秋内核初始化(void) {
    if (xq_kernel_ready) return YES;
    if (krw_init(nil) != KRWStatusOK) return NO;
    xq_slide = krw_info().kernelSlide;

    struct utsname u;
    uname(&u);
    xq_machine = [NSString stringWithUTF8String:u.machine];
    char build[128] = {0};
    size_t buildLen = sizeof(build) - 1;
    if (sysctlbyname("kern.osversion", build, &buildLen, NULL, 0) != 0) return NO;
    xq_osbuild = [NSString stringWithUTF8String:build];

    NSString* url = [NSString stringWithFormat:@"https://lara-f2-profiles.pages.dev/v1/profile/%@/%@.json", xq_machine, xq_osbuild];
    NSData* data = [NSData dataWithContentsOfURL:[NSURL URLWithString:url] options:NSDataReadingMappedIfSafe error:nil];
    if (!data) return NO;
    NSDictionary* root = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    NSDictionary* prof = root[@"profile"];
    if (!prof) return NO;
    xq_lara = prof[@"lara_offsets"];
    xq_extra = prof[@"extra_db_offsets"];
    xq_kernel_ready = (xq_lara != nil && xq_extra != nil);
    return xq_kernel_ready;
}

static mach_port_t xq_task_port_for_proc(const char* procPrefix) {
    if (!xq_kernel_ready) return MACH_PORT_NULL;
    uint64_t allproc = xq_off(xq_extra, @"allproc") + xq_slide;
    uint64_t off_next    = xq_off(xq_lara, @"off_proc_p_list_le_next");
    uint64_t off_name    = xq_off(xq_lara, @"off_proc_p_name");
    uint64_t off_proc_ro = xq_off(xq_lara, @"off_proc_p_proc_ro");
    uint64_t off_pr_task = xq_off(xq_lara, @"off_proc_ro_pr_task");
    uint64_t off_itk     = xq_off(xq_lara, @"off_task_itk_space");
    uint64_t off_is_table= xq_off(xq_lara, @"off_ipc_space_is_table");
    uint64_t off_ie_obj  = xq_off(xq_lara, @"off_ipc_entry_ie_object");
    uint64_t off_kobj    = xq_off(xq_lara, @"off_ipc_port_ip_kobject");
    uint64_t entry_size  = xq_off(xq_lara, @"sizeof_ipc_entry");
    if (!allproc || !off_name || !off_pr_task || !off_itk || !off_is_table || !off_kobj) return MACH_PORT_NULL;
    if (entry_size == 0) entry_size = 24;

    uint64_t proc = allproc;
    for (int i = 0; i < 1024 && proc; i++) {
        uint64_t next = xq_kread64(proc + off_next);
        char name[32] = {0};
        if (krw_kreadbuf(proc + off_name, name, 16) == KRWStatusOK) {
            if (strncmp(name, procPrefix, strlen(procPrefix)) == 0) {
                uint64_t proc_ro = (off_proc_ro ? xq_kread64(proc + off_proc_ro) : 0);
                uint64_t task = proc_ro ? xq_kread64(proc_ro + off_pr_task) : 0;
                if (!task) task = xq_kread64(proc + off_pr_task);
                uint64_t space = task ? xq_kread64(task + off_itk) : 0;
                uint64_t table = space ? xq_kread64(space + off_is_table) : 0;
                if (table) {
                    for (uint32_t idx = 1; idx < 4096; idx++) {
                        uint64_t entry = xq_kread64(table + (uint64_t)idx * entry_size + off_ie_obj);
                        if (!entry) continue;
                        uint64_t kobj = xq_kread64(entry + off_kobj);
                        if (kobj == task) return (mach_port_t)(idx << 8);
                    }
                }
            }
        }
        proc = next;
    }
    return MACH_PORT_NULL;
}

void 小秋确保内核就绪(void) {
    dispatch_once(&xq_init_once, ^{
        if (小秋内核初始化()) {
            任务端口 = xq_task_port_for_proc("ShadowTrackerExt");
        }
    });
}

BOOL 小秋刷新游戏端口(void) {
    小秋确保内核就绪();
    if (!xq_kernel_ready) return NO;
    mach_port_t p = xq_task_port_for_proc("ShadowTrackerExt");
    if (p != MACH_PORT_NULL) 任务端口 = p;
    return 任务端口 != MACH_PORT_NULL;
}
