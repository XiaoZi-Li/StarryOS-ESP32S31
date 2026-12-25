// SPDX-License-Identifier: GPL-2.0-only
/* Linux 7.3.7 CoreBoard-1 comparison fixture. The standard device tree
 * reserves a coherent SRAM pool and leaves I2S and AHB GDMA unclaimed. */
#include <linux/delay.h>
#include <linux/dma-mapping.h>
#include <linux/dma-map-ops.h>
#include <linux/fs.h>
#include <linux/init.h>
#include <linux/io.h>
#include <linux/ktime.h>
#include <linux/miscdevice.h>
#include <linux/mutex.h>
#include <linux/uaccess.h>

#define PERIOD 400
#define ALLOC_SIZE SZ_16K
static DEFINE_MUTEX(owner);
static const phys_addr_t bases[] = {
    0x20582000,0x20583000,0x20587000,0x20589000,0x20387000,0x20343000,
};
static void __iomem *pages[ARRAY_SIZE(bases)];
static void *sram;
static dma_addr_t dma;
static s16 __user *samples;
extern void s31_run(u32 address, u32 *r);
u32 s31_get(u32 win,u32 off);
void s31_put(u32 win,u32 off,u32 val);
u32 s31_clock_us(void);
void s31_fence(void);
void s31_wait(u32 us);
int s31_copy(u32 tx,u32 off,s16 *buf);

u32 s31_get(u32 win,u32 off)
{
    if (win==6 && off<=ALLOC_SIZE-4) return READ_ONCE(*(u32 *)(sram+off));
    if (win<ARRAY_SIZE(pages) && off<=4092) return readl(pages[win]+off);
    return 0;
}
void s31_put(u32 win,u32 off,u32 val)
{
    if (win==6 && off<=ALLOC_SIZE-4) WRITE_ONCE(*(u32 *)(sram+off),val);
    else if (win<ARRAY_SIZE(pages) && off<=4092) writel(val,pages[win]+off);
}
u32 s31_clock_us(void) {return div_u64(ktime_get_ns(),1000);}
void s31_fence(void) {mb();}
void s31_wait(u32 us)
{
    if (us>=1000) usleep_range(us,us+250);
    else udelay(us);
}
int s31_copy(u32 tx,u32 off,s16 *buf)
{
    if (tx) return copy_from_user(buf,samples+off,PERIOD*2);
    return copy_to_user(samples+off,buf,PERIOD*2);
}

static long pcm_ioctl(struct file *file,unsigned int cmd,unsigned long arg)
{
    u32 req[16];
    if (cmd!=0xc0405331) return -ENOTTY;
    if (copy_from_user(req,(void __user *)arg,sizeof(req))) return -EFAULT;
    if (req[0]>3 || !req[2] || req[2]>400 || (req[1]&1) ||
        (req[0] && (!req[1] || !access_ok((void __user *)req[1],req[2]*PERIOD*2))))
        return -EINVAL;
    if (!mutex_trylock(&owner)) return -EAGAIN;
    samples=(s16 __user *)req[1];
    s31_run((u32)dma,req);
    samples=NULL;
    mutex_unlock(&owner);
    if (copy_to_user((void __user *)arg,req,sizeof(req)) || req[3]==8) return -EFAULT;
    return req[3]?-EIO:0;
}
static const struct file_operations pcm_ops={.unlocked_ioctl=pcm_ioctl};
static struct miscdevice pcm={.minor=MISC_DYNAMIC_MINOR,.name="s31pcm",.fops=&pcm_ops,.mode=0600};

static int __init pcm_init(void)
{
    int i,rc;
    for(i=0;i<ARRAY_SIZE(pages);i++){
        pages[i]=ioremap(bases[i],SZ_4K);
        if(!pages[i]){rc=-ENOMEM;goto unwind;}
    }
    rc=misc_register(&pcm);
    if(rc) goto unwind;
    pcm.this_device->dma_mask=&pcm.this_device->coherent_dma_mask;
    rc=dma_set_mask_and_coherent(pcm.this_device,DMA_BIT_MASK(32));
    if(rc)goto unreg;
    sram=dma_alloc_from_global_coherent(pcm.this_device,ALLOC_SIZE,&dma);
    if(!sram){rc=-ENOMEM;goto unreg;}
    if (dma<0x2f040000 || dma>0x2f04e000-ALLOC_SIZE) {
        dma_release_from_global_coherent(get_order(ALLOC_SIZE),sram);
        rc=-ERANGE;goto unreg;
    }
    pr_info("s31pcm: 16k mono GDMA SRAM %pad\n",&dma);
    return 0;
unreg:
    misc_deregister(&pcm);
unwind:
    while(i) iounmap(pages[--i]);
    pr_err("s31pcm: init failed %d\n",rc);
    return rc;
}
late_initcall(pcm_init);
