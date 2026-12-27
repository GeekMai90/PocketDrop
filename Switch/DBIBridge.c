// 独立进程隔离 MTP 会话。标准输出仅传递简单的进度记录，不输出用户文件名。
#include <libmtp.h>
#include <libusb.h>
#include <fcntl.h>
#include <unistd.h>
#include <signal.h>
#include <sys/stat.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

static volatile sig_atomic_t interrupted;
static void stop(int signalNumber) { (void)signalNumber; interrupted=1; }
static int progress(uint64_t sent, uint64_t total, const void *context) {
    static uint64_t last;
    uint64_t now = clock_gettime_nsec_np(CLOCK_MONOTONIC);
    if (now-last>150000000 || sent>=total) {
        printf("PD bytes %llu %llu\n",sent,total);
        last=now;
    }
    return interrupted;
}
static int target(const char *desc) {
    if (!desc) return 0;
    if (!strcasecmp(desc,"5: SD Card install") || !strcasecmp(desc,"SD Card install")) return 5;
    if (!strcasecmp(desc,"6: NAND install") || !strcasecmp(desc,"NAND install")) return 6;
    return 0;
}
static int allowed(const char *name){
    const char *ext=strrchr(name,'.');
    return name[0]!='.' && ext && (!strcasecmp(ext,".nsp")||!strcasecmp(ext,".nsz")||
        !strcasecmp(ext,".xci")||!strcasecmp(ext,".xcz"));
}
// 按总线和设备地址定位，只打开指定的 Switch，不探测手机等无关设备。
static int findSwitch(LIBMTP_raw_device_t *raw) {
    libusb_context *ctx=NULL;
    if(libusb_init(&ctx)<0) return 12;
    libusb_device **devices=NULL;
    ssize_t count=libusb_get_device_list(ctx,&devices);
    int found=0;
    for(ssize_t i=0;i<count;i++){
        struct libusb_device_descriptor desc;
        if(libusb_get_device_descriptor(devices[i],&desc) || desc.idVendor!=0x057e || desc.idProduct!=0x201d) continue;
        found++;
        raw->bus_location=libusb_get_bus_number(devices[i]);
        raw->devnum=libusb_get_device_address(devices[i]);
    }
    if(devices)libusb_free_device_list(devices,1);
    libusb_exit(ctx);
    if(found!=1) return found ? 11 : 10;
    LIBMTP_device_entry_t *entries=NULL;
    int n=0;
    LIBMTP_Get_Supported_Devices_List(&entries,&n);
    for(int i=0;i<n;i++){
        if(entries[i].vendor_id==0x057e && entries[i].product_id==0x201d){
            raw->device_entry=entries[i];
            return 0;
        }
    }
    return 12;
}
static int sendOne(LIBMTP_mtpdevice_t *device, uint32_t store, char *path, uint64_t expected) {
    const char *name=strrchr(path,'/');
    if(!name || !allowed(++name) || !store) return 15;
    int fd=open(path,O_RDONLY|O_NOFOLLOW|O_NONBLOCK);
    if(fd<0)return 15;
    struct stat st;
    if(fstat(fd,&st) || !S_ISREG(st.st_mode) || st.st_size<=0 || (uint64_t)st.st_size!=expected){
        close(fd);return 15;
    }
    LIBMTP_file_t *file=LIBMTP_new_file_t();
    if(!file){close(fd);return 12;}
    file->filename=strdup(name);
    file->filesize=expected;
    file->filetype=LIBMTP_FILETYPE_UNKNOWN;
    file->storage_id=store;
    file->parent_id=LIBMTP_FILES_AND_FOLDERS_ROOT;
    LIBMTP_Clear_Errorstack(device);
    int result=LIBMTP_Send_File_From_File_Descriptor(device,fd,file,progress,NULL);
    close(fd);
    LIBMTP_destroy_file_t(file);
    if(interrupted)return 20;
    if(result){
        LIBMTP_Dump_Errorstack(device);
        // DBI 的虚拟安装目录可能在接收后立即移除对象，禁止自动重传。
        for(LIBMTP_error_t *e=LIBMTP_Get_Errorstack(device);e;e=e->next)
            if(e->error_text && strstr(e->error_text,"Could not retrieve updated metadata"))return 19;
        return 18;
    }
    return 0;
}
static int run(LIBMTP_mtpdevice_t *device,int argc,char **argv){
    int wanted=argc>2 ? atoi(argv[2]) : 0;
    uint32_t storage=0;
    int matches=0;
    for(LIBMTP_devicestorage_t *s=device->storage;s;s=s->next){
        int kind=target(s->StorageDescription);
        if(!kind || !s->id || s->AccessCapability!=0)continue;
        printf("PD target %d %llu %llu\n",kind,s->FreeSpaceInBytes,s->MaxCapacity);
        if(kind==wanted){storage=s->id;matches++;}
    }
    if(argc==2)return 0;
    if((wanted!=5 && wanted!=6)||matches!=1)return 14;
    for(int i=3;i<argc;i+=2){
        if(interrupted)return 20;
        int index=(i-3)/2;
        printf("PD start %d\n",index);
        int result=sendOne(device,storage,argv[i+1],strtoull(argv[i],NULL,10));
        if(result)return result;
        printf("PD sent %d\n",index);
    }
    return 0;
}
int main(int argc,char **argv) {
    if(!((argc==2 && !strcmp(argv[1],"list")) || (argc>=5 && argc%2 && !strcmp(argv[1],"send"))))return 15;
    signal(SIGINT,stop);
    setvbuf(stdout,NULL,_IOLBF,0);
    LIBMTP_Init();
    LIBMTP_raw_device_t raw={0};
    int code=findSwitch(&raw);
    if(code)return code;
    LIBMTP_mtpdevice_t *device=LIBMTP_Open_Raw_Device_Uncached(&raw);
    if(!device)return 13;
    code=run(device,argc,argv);
    LIBMTP_Release_Device(device);
    return code;
}
