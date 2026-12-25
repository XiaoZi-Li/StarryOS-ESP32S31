/* RV32 Linux and StarryOS command-line client for /dev/s31pcm.
 * Signed little-endian 16 kHz mono frames, no WAV header. */
#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/socket.h>
#include <sys/time.h>
#include <unistd.h>

enum { PROBE, CAPTURE, PLAYBACK, WIRE, FRAMES=400, PERIODS=80, MAX_PERIODS=240 };
#define REQUEST _IOWR('S',0x31,uint32_t[16])
_Static_assert(sizeof(void *)==4 && REQUEST==0xc0405331u, "S31 RV32 ABI");

static int fd;
static int16_t *pcm;

static int full(int s, void *buf, size_t size, int sending) {
    unsigned char *p=buf;
    while(size) {
        ssize_t n=sending?write(s,p,size):read(s,p,size);
        if(n<0 && errno==EINTR)continue;
        if(n<=0)return -1;
        size-=(size_t)n;
        p+=n;
    }
    return 0;
}

static int stream(unsigned mode, unsigned periods) {
    uint32_t r[16]={mode,(uintptr_t)pcm,periods};
    int rc=ioctl(fd,REQUEST,r),err=errno;
    printf("S31 mode=%u id=%04x code=%x rc=%d errno=%d rx=%u tx=%u us=%u dma=%02x/%02x i2s=%x desc=%x/%x state=%x peaks=%u/%u\n",
        mode,r[4],r[3],rc,rc?err:0,r[5],r[6],r[7],r[8],r[9],r[10],r[11],r[12],r[13],r[14],r[15]);
    if(rc || r[3] || r[4]!=0x8311)return 1;
    if(mode==PROBE)return 0;
    uint32_t want=(periods+(mode==CAPTURE?8:mode==WIRE?1:0))*25000u;
    if(r[7]+30000u<want || r[7]>want+80000u || (r[8]&0xfc) || (r[9]&0x74) || (r[10]&12))return 2;
    if(r[5]!=(mode==PLAYBACK?0:periods) || r[6]!=(mode==CAPTURE?0:periods+(mode==WIRE)))return 3;
    return 0;
}

static int signal_stats(unsigned n) {
    unsigned changes=0,peak=0,clip=0;
    uint32_t hash=2166136261u;
    int32_t sum=0; uint32_t sq=0,rem=0;
    for(unsigned i=0;i<n;i++) {
        int x=pcm[i];
        changes+=i && pcm[i]!=pcm[i-1];
        if((unsigned)abs(x)>peak)peak=(unsigned)abs(x);
        clip+=abs(x)>=32767;
        hash=(hash^(uint16_t)x)*16777619u;
        sum+=x;rem+=(uint32_t)(x*x);sq+=rem/n;rem%=n;
    }
    int mean=sum/(int)n;
    unsigned variance=sq-(unsigned)(mean*mean);
    printf("MIC samples=%u bytes=%u mean=%d var=%u peak=%u changes=%u clip=%u hash=%08x\n",
        n,n*2,mean,variance,peak,changes,clip,hash);
    return changes<n/10 || peak<3 || variance<1 || clip>n/100;
}

static int wire(void) {
    enum { count=40 };
    int rc=stream(WIRE,count);
    if(rc)return rc;
    /* The first WS edge may precede RX synchronization. Locate a constant
       alignment once, then require every interior sample to agree. */
    unsigned best=count*FRAMES;
    int lag=0;
    for(int k=-32;k<=32;k++) {
        unsigned bad=0;
        for(int i=FRAMES;i<(count-1)*FRAMES;i++)
            bad+=pcm[i]!=(((i+k)*37+103)%8192)-4096;
        if(bad<best){best=bad;lag=k;}
    }
    printf("WIRE checked=%u mismatches=%u lag=%d head=%d,%d,%d,%d\n",
        (count-2)*FRAMES,best,lag,pcm[400],pcm[401],pcm[402],pcm[403]);
    return best!=0;
}

static int tone(void) {
    static const int16_t wav[]={0,1383,1956,1383,0,-1383,-1956,-1383};
    memset(pcm,0,PERIODS*FRAMES*2);
    for(int i=1600;i<30400;i++) {
        if(i>14000 && i<17200)continue;
        pcm[i]=wav[(i/(i<14000?3:2))%8];
    }
    return stream(PLAYBACK,PERIODS);
}

static int record(unsigned n) {
    int rc=stream(CAPTURE,n);
    return rc?rc:signal_stats(n*FRAMES);
}

static int file_op(const char *name,int save) {
    if(save && record(PERIODS))return 1;
    int f=open(name,save?O_WRONLY|O_CREAT|O_TRUNC:O_RDONLY,0600);
    if(f<0)return 1;
    int rc=full(f,pcm,PERIODS*FRAMES*2,save);
    close(f);
    return rc?1:(save?0:stream(PLAYBACK,PERIODS));
}

/* Single request on the direct board-to-PC link. No API secret on board.
 * Request magic followed by LE byte length and PCM. Reply is framed likewise. */
static int assistant(int synthetic) {
    unsigned bytes=0;
    if(!synthetic) {
        puts("SPEAK 2 seconds");
        if(record(PERIODS))return 1;
        bytes=PERIODS*FRAMES*2;
    }
    int s=socket(AF_INET,SOCK_STREAM,0);
    if(s<0)return 2;
    struct sockaddr_in addr={.sin_family=AF_INET,.sin_port=htons(15931)};
    inet_pton(AF_INET,"192.168.1.50",&addr.sin_addr);
    struct timeval timeout={.tv_sec=45};
    setsockopt(s,SOL_SOCKET,SO_RCVTIMEO,&timeout,sizeof timeout);
    setsockopt(s,SOL_SOCKET,SO_SNDTIMEO,&timeout,sizeof timeout);
    int rc=3;
    if(connect(s,(struct sockaddr*)&addr,sizeof addr))goto end;
    rc=4;
    char magic[4];
    if(full(s,synthetic?"DEMO":"MIC1",4,1) || full(s,&bytes,4,1) || full(s,pcm,bytes,1))goto end;
    puts("SENT");
    rc=5;
    if(full(s,magic,4,0) || memcmp(magic,"PCM1",4) || full(s,&bytes,4,0) ||
       bytes==0 || bytes>MAX_PERIODS*FRAMES*2 || bytes%(FRAMES*2))goto end;
    rc=6;
    if(full(s,pcm,bytes,0))goto end;
    printf("REPLY bytes=%u\n",bytes);
    rc=stream(PLAYBACK,bytes/(2*FRAMES));
    if(full(s,rc?"FAIL":"DONE",4,1))rc=7;
end:
    close(s);
    return rc;
}

int main(int argc,char **argv) {
    if(argc<2) {
        puts("s31voice probe|tone|wire|echo|test|record FILE|play FILE|ask|demo");
        return 2;
    }
    setvbuf(stdout,NULL,_IONBF,0);
    fd=open("/dev/s31pcm",O_RDWR);
    if(fd<0){perror("open pcm");return 2;}
    pcm=malloc(MAX_PERIODS*FRAMES*2);
    if(!pcm)return 3;
    const char *op=argv[1];
    int rc=2;
    if(!strcmp(op,"probe"))rc=stream(PROBE,1);
    else if(!strcmp(op,"wire"))rc=wire();
    else if(!strcmp(op,"tone"))rc=tone();
    else if(!strcmp(op,"echo"))rc=record(PERIODS)||stream(PLAYBACK,PERIODS);
    else if(!strcmp(op,"test"))rc=wire()||record(PERIODS)||stream(PLAYBACK,PERIODS);
    else if(!strcmp(op,"record") && argc==3)rc=file_op(argv[2],1);
    else if(!strcmp(op,"play") && argc==3)rc=file_op(argv[2],0);
    else if(!strcmp(op,"demo") || !strcmp(op,"ask"))rc=assistant(!strcmp(op,"demo"));
    printf("VOICE %s %s rc=%d\n",op,rc?"FAIL":"PASS",rc);
    free(pcm);close(fd);return rc;
}
