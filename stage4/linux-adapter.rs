//! Test-only Linux RV32 binding for the board engine. Built as a freestanding object.
#![no_std]
mod engine;
use engine::{Bus, FRAMES, Mode, Reg};

unsafe extern "C" {
    fn s31_clock_us() -> u32;
    fn s31_wait(us:u32);
    fn s31_copy(playback:u32,offset:usize,pcm:*mut i16) -> i32;
    fn s31_get(window:u32,off:usize) -> u32;
    fn s31_put(window:u32,off:usize,value:u32);
    fn s31_fence();
}

struct Linux(u32);

impl Bus for Linux {
    fn dma_base(&self)->u32 {self.0}
    fn rd(&self,reg:Reg,off:usize)->u32 {
        // SAFETY: the Linux binding bounds each register and coherent offset.
        unsafe{s31_get(reg as u32,off)}
    }
    fn wr(&self,reg:Reg,off:usize,val:u32){
        // SAFETY: the current ioctl exclusively owns the mapped controller.
        unsafe{s31_put(reg as u32,off,val)}
    }
    fn fence(&self){
        // SAFETY: hardware ordering only.
        unsafe{s31_fence()}
    }
    fn now_us(&self)->u32{
        // SAFETY: ktime is available in this syscall.
        unsafe{s31_clock_us()}
    }
    fn delay(&self,us:u32){
        // SAFETY: called in sleepable context, never under a spinlock.
        unsafe{s31_wait(us)}
    }
    fn pcm(&mut self,tx:bool,i:usize,block:&mut [i16;FRAMES])->bool{
        // SAFETY: Linux copies exactly one 800-byte period synchronously.
        unsafe{s31_copy(u32::from(tx),i*FRAMES,block.as_mut_ptr())==0}
    }
}

/// # Safety
/// The caller holds the device mutex. The complete request is a unique
/// initialized kernel array. The mapped DMA allocation lives until shutdown.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn s31_run(dma:u32,request:*mut [u32;16]) {
    // SAFETY: s31_ioctl passes a validated 64-byte stack record.
    let req=unsafe{&mut *request};
    let mode=match req[0] {0=>Mode::Probe,1=>Mode::Capture,2=>Mode::Playback,_=>Mode::Wire};
    engine::run(&mut Linux(dma),mode,req[2] as usize,req);
}
