// 小秋 · iOS 27 内核内存读取层
// 基于 Terminus (ANE HWX) 内核读写 + lara-f2-profiles 在线偏移
// 保留原源码的 获取进程ID / 获取模块地址 / Vm_Read_OverWrite / 读取<T> 接口

#import <Foundation/Foundation.h>
#import <mach/mach.h>
#import <mach-o/dyld_images.h>
#import <sys/sysctl.h>
#import <sys/utsname.h>
#import <libgen.h>
#import <string.h>
#import "krw.h"

extern "C" {
    kern_return_t mach_vm_read(vm_map_t target_task, mach_vm_address_t address, mach_vm_size_t size, vm_offset_t *data, mach_msg_type_number_t *dataCnt);
    kern_return_t mach_vm_read_overwrite(vm_map_t target_task, mach_vm_address_t address, mach_vm_size_t size, mach_vm_address_t data, mach_vm_size_t *outsize);
    kern_return_t mach_vm_write(vm_map_t target_task, mach_vm_address_t address, vm_offset_t data, mach_msg_type_number_t dataCnt);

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
};

static mach_port_t 任务端口 = MACH_PORT_NULL;
static NSDictionary* xq_lara = nil;
static NSDictionary* xq_extra = nil;
static uint64_t xq_slide = 0;
static BOOL xq_kernel_ready = NO;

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

// 运行时按机型 + build 自动拉取对应内核偏移 profile（与皮卡丘同源）
static BOOL 小秋内核初始化(void) {
    if (xq_kernel_ready) return YES;
    if (krw_init(nil) != KRWStatusOK) return NO;
    xq_slide = krw_info().kernelSlide;

    struct utsname u;
    uname(&u);
    NSString* machine = [NSString stringWithUTF8String:u.machine];
    char build[128] = {0};
    size_t buildLen = sizeof(build) - 1;
    if (sysctlbyname("kern.osversion", build, &buildLen, NULL, 0) != 0) return NO;
    NSString* osbuild = [NSString stringWithUTF8String:build];

    NSString* url = [NSString stringWithFormat:@"https://lara-f2-profiles.pages.dev/v1/profile/%@/%@.json", machine, osbuild];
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

// 从内核 allproc 链找到目标进程，取出其 task port（无需 root / task_for_pid）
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
                        if (kobj == task) {
                            return (mach_port_t)(idx << 8);
                        }
                    }
                }
            }
        }
        proc = next;
    }
    return MACH_PORT_NULL;
}

static dispatch_once_t xq_init_once;
static void 小秋确保内核就绪(void) {
    dispatch_once(&xq_init_once, ^{
        if (小秋内核初始化()) {
            任务端口 = xq_task_port_for_proc("ShadowTrackerExt");
        }
    });
}

static pid_t 获取进程ID(NSString* 进程字符) {
    小秋确保内核就绪();
    if (任务端口 == MACH_PORT_NULL) return -1;
    // 端口已指向 ShadowTrackerExt，返回其 pid 供后续逻辑使用
    size_t 进程列表长度 = 0;
    static const int 系统参数列表[] = {CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0};
    int 返回结果 = sysctl((int*)系统参数列表, (sizeof(系统参数列表) / sizeof(*系统参数列表)) - 1, nullptr, &进程列表长度, nullptr, 0);
    if (返回结果 == 0 && 进程列表长度 > 0) {
        static kinfo_proc* 进程列表 = (struct kinfo_proc*)malloc(进程列表长度);
        if (进程列表 == nullptr) return -1;
        返回结果 = sysctl((int*)系统参数列表, (sizeof(系统参数列表) / sizeof(*系统参数列表)) - 1, 进程列表, &进程列表长度, nullptr, 0);
        if (返回结果 == 0) {
            int 进程总数 = (int)进程列表长度 / sizeof(struct kinfo_proc);
            pid_t 进程ID = -1;
            for (int Index = 0; Index < 进程总数; Index++) {
                NSString* 当前进程字符 = [NSString stringWithUTF8String:进程列表[Index].kp_proc.p_comm];
                if ([当前进程字符 containsString:进程字符]) {
                    进程ID = 进程列表[Index].kp_proc.p_pid;
                    break;
                }
            }
            free(进程列表);
            return 进程ID;
        }
        free(进程列表);
    }
    return -1;
}

static long 获取模块地址(pid_t 进程ID, NSString* 模块字符) {
    小秋确保内核就绪();
    if (任务端口 == MACH_PORT_NULL) return -1;

    task_dyld_info_data_t Task_Dyld_Info_Data_T;
    mach_msg_type_number_t Mach_Msg_Type_Number_T = TASK_DYLD_INFO_COUNT;
    kern_return_t 返回结果 = task_info(任务端口, TASK_DYLD_INFO, (task_info_t)&Task_Dyld_Info_Data_T, &Mach_Msg_Type_Number_T);
    if (返回结果 != KERN_SUCCESS) return -1;

    struct xq_dyld_all_image_infos64 Dyld_All_Image_Infos64;
    mach_vm_size_t Mach_Vm_Size_T = sizeof(Dyld_All_Image_Infos64);
    返回结果 = mach_vm_read_overwrite(任务端口, Task_Dyld_Info_Data_T.all_image_info_addr, Mach_Vm_Size_T, (mach_vm_address_t)&Dyld_All_Image_Infos64, &Mach_Vm_Size_T);
    if (返回结果 != KERN_SUCCESS) return -1;

    mach_vm_address_t InfoArray = Dyld_All_Image_Infos64.infoArray;
    mach_msg_type_number_t InfoArrayCount = (uint32_t)Dyld_All_Image_Infos64.infoArrayCount * sizeof(struct xq_dyld_image_info64);
    void* InfoBuffer = malloc(InfoArrayCount);
    if (!InfoBuffer) return -1;
    mach_vm_size_t outInfoBytes = 0;
    返回结果 = mach_vm_read_overwrite(任务端口, InfoArray, InfoArrayCount, (mach_vm_address_t)InfoBuffer, &outInfoBytes);
    if (返回结果 != KERN_SUCCESS) { free(InfoBuffer); return -1; }

    long result = -1;
    struct xq_dyld_image_info64* Array = (struct xq_dyld_image_info64*)InfoBuffer;
    for (uint32_t Index = 0; Index < Dyld_All_Image_Infos64.infoArrayCount; Index++) {
        char _PATH_MAX[PATH_MAX] = {0};
        mach_vm_size_t Count = 0;
        if (mach_vm_read_overwrite(任务端口, Array[Index].imageFilePath, MAXPATHLEN, (mach_vm_address_t)_PATH_MAX, &Count) == KERN_SUCCESS) {
            if ([模块字符 isEqual:[NSString stringWithUTF8String:basename((char*)_PATH_MAX)]]) {
                result = (long)Array[Index].imageLoadAddress;
                break;
            }
        }
    }
    free(InfoBuffer);
    return result;
}

static bool 无效地址判断(long 内存地址) {
    if (内存地址 < 0x100000000 || 内存地址 > 0x300000000) return true;
    return false;
}

static bool Vm_Read_OverWrite(long 内存地址, void* 内存值, int 读取长度) {
    小秋确保内核就绪();
    if (任务端口 == MACH_PORT_NULL) return false;
    vm_size_t 内存长度 = 0;
    kern_return_t 返回结果 = mach_vm_read_overwrite(任务端口, (mach_vm_address_t)内存地址, (mach_vm_size_t)读取长度, (mach_vm_address_t)内存值, (mach_vm_size_t*)&内存长度);
    return (返回结果 == KERN_SUCCESS && (int)内存长度 == 读取长度);
}

static bool Vm_Write(long 内存地址, void* 内存值, int 写入长度) {
    小秋确保内核就绪();
    if (任务端口 == MACH_PORT_NULL) return false;
    kern_return_t 返回结果 = mach_vm_write(任务端口, (mach_vm_address_t)内存地址, (vm_offset_t)内存值, (mach_msg_type_number_t)写入长度);
    return (返回结果 == KERN_SUCCESS);
}

template<typename 数据类型> 数据类型 读取(long 内存地址) {
    数据类型 内存值 = {};
    Vm_Read_OverWrite(内存地址, reinterpret_cast<void*>(&内存值), sizeof(数据类型));
    return 内存值;
}

template<typename 数据类型> void 写入(long 内存地址, 数据类型 内存值) {
    Vm_Write(内存地址, &内存值, sizeof(数据类型));
}
