// Standalone experiment. This file is never linked into AutoSub.
// No PID arguments: the only eligible source is this process's own synthetic child.
#import <AVFoundation/AVFoundation.h>
#import <CoreAudio/CoreAudio.h>
#import <CoreAudio/CATapDescription.h>
#import <CoreAudio/AudioHardwareTapping.h>
#import <Foundation/Foundation.h>
#include <algorithm>
#include <atomic>
#include <cmath>
#include <unistd.h>
#include <mach/mach_time.h>
extern "C" {
#include "AutoSubNative.h"
}
using ID = AudioObjectID;
constexpr ID hal = kAudioObjectSystemObject;
constexpr auto output = kAudioObjectPropertyScopeOutput;
constexpr auto input = kAudioObjectPropertyScopeInput;
constexpr auto global = kAudioObjectPropertyScopeGlobal;
constexpr float amplitude = 0.000025f; // -92 dBFS. Hardware volume is never touched.

template<class T> T get(ID object, UInt32 selector, T fallback, UInt32 scope = global) {
    AudioObjectPropertyAddress p{selector,scope,0};
    UInt32 bytes = sizeof(T);
    T result{};
    return AudioObjectGetPropertyData(object,&p,0,nullptr,&bytes,&result) == noErr ? result : fallback;
}
static NSString *uid(ID object, UInt32 key) {
    return CFBridgingRelease(get(object,key,(CFStringRef)nullptr));
}
static ID device() { return get(hal,kAudioHardwarePropertyDefaultOutputDevice,ID(0)); }
static int streamCount(ID object, UInt32 scope) {
    AudioObjectPropertyAddress q{kAudioDevicePropertyStreams,scope,0};
    UInt32 bytes = 0;
    if (AudioObjectGetPropertyDataSize(object,&q,0,nullptr,&bytes)) return -1;
    return int(bytes/sizeof(ID));
}
static bool stereo(ID object, UInt32 scope, double rate) {
    if (streamCount(object,scope) != 1) return false;
    auto fmt = get(object,kAudioDevicePropertyStreamFormat,AudioStreamBasicDescription{},scope);
    return fmt.mFormatID==kAudioFormatLinearPCM && fmt.mChannelsPerFrame==2 &&
        (fmt.mFormatFlags & kAudioFormatFlagIsFloat) && fmt.mBitsPerChannel==32 &&
        fmt.mBytesPerFrame==8 && fmt.mSampleRate==rate;
}
static ID audioObject(pid_t pid) {
    AudioObjectPropertyAddress p{kAudioHardwarePropertyTranslatePIDToProcessObject,global,0};
    ID result=0;
    UInt32 bytes=sizeof(result);
    if (pid <= 1 || AudioObjectGetPropertyData(hal,&p,sizeof(pid),&pid,&bytes,&result)) return 0;
    return result && get(result,kAudioProcessPropertyPID,pid_t(-1))==pid &&
        get(result,kAudioProcessPropertyIsRunningOutput,UInt32(0)) ? result : 0;
}
static int generator() {
    const auto parent = getppid();
    ID initial=device();
    AVAudioEngine *engine = [AVAudioEngine new];
    AVAudioPlayerNode *node = [AVAudioPlayerNode new];
    AVAudioFormat *f = [[AVAudioFormat alloc] initStandardFormatWithSampleRate:48000 channels:2];
    AVAudioPCMBuffer *b = [[AVAudioPCMBuffer alloc] initWithPCMFormat:f frameCapacity:48000];
    b.frameLength=48000;
    for (int i=0; i<48000; i++) {
        b.floatChannelData[0][i]=amplitude*sin(2*M_PI*317*i/48000);
        b.floatChannelData[1][i]=amplitude*0.5*sin(2*M_PI*557*i/48000);
    }
    [engine attachNode:node];
    [engine connect:node to:engine.mainMixerNode format:f];
    if (![engine startAndReturnError:nil]) return 2;
    [node scheduleBuffer:b atTime:nil options:AVAudioPlayerNodeBufferLoops completionHandler:nil];
    [node play];
    for (int i=0;i<600 && getppid()==parent;i++) usleep(50000);
    if (getppid()!=parent) {
        auto before=node.lastRenderTime.sampleTime;
        usleep(600000);
        auto after=node.lastRenderTime.sampleTime;
        printf("after renderer loss: same output=%d source active=%d advanced=%lld frames\n",
               device()==initial, audioObject(getpid())!=0,after-before);
    }
    [engine stop];
    return 0;
}
struct Stats {
    double l=0, r=0, mono=0, outL=0, outR=0;
    uint64_t n=0;
    bool report(const char *label,double expected) const {
        if (n<1600 || !l || !r || !mono) { printf("NO SIGNAL %s frames=%llu\n",label,n); return false; }
        double dl=10*log10(outL/l), dr=10*log10(outR/r);
        printf("%s frames=%llu left=%.3f dB right=%.3f dB ratio=%.3f rawMonoRMS=%.9f\n",
               label,n,dl,dr,sqrt(l/r),sqrt(mono/n));
        return fabs(dl-expected)<0.03 && fabs(dr-expected)<0.03 && fabs(sqrt(l/r)-2)<0.09;
    }
};
struct Session {
    ID tap=0, aggregate=0;
    AudioDeviceIOProcID proc=nullptr;
    ASRing *asr=ASRingCreate(65536);
    bool running=false;
    double rate=0;
    std::atomic<int> phase{0};
    std::atomic<bool> bad{false};
    std::atomic<unsigned> blocks{0};
    double delay=0;
    double gain=1;
    Stats stat[4];
    void close() {
        if (running) { if(AudioDeviceStop(aggregate,proc)) bad=true; running=false; }
        if (proc) { if(AudioDeviceDestroyIOProcID(aggregate,proc)) bad=true; proc=nullptr; }
        if (aggregate) { if(AudioHardwareDestroyAggregateDevice(aggregate)) bad=true; aggregate=0; }
        if (tap) { if(AudioHardwareDestroyProcessTap(tap)) bad=true; tap=0; }
    }
    ~Session() { close(); ASRingDestroy(asr); }
};
static OSStatus render(ID, const AudioTimeStamp*, const AudioBufferList *in, const AudioTimeStamp *start,
                       AudioBufferList *out, const AudioTimeStamp *end, void *opaque) {
    auto &s=*static_cast<Session*>(opaque);
    if (out) for (unsigned i=0;i<out->mNumberBuffers;i++) {
        auto &b=out->mBuffers[i];
        if (b.mData) memset(b.mData,0,b.mDataByteSize);
    }
    if (!in || !out || in->mNumberBuffers!=1 || out->mNumberBuffers!=1 ||
        in->mBuffers[0].mNumberChannels!=2 || out->mBuffers[0].mNumberChannels!=2 ||
        !in->mBuffers[0].mData || !out->mBuffers[0].mData ||
        in->mBuffers[0].mDataByteSize!=out->mBuffers[0].mDataByteSize ||
        in->mBuffers[0].mDataByteSize > 4096*8) { s.bad=true; return noErr; }
    auto *src=static_cast<const float*>(in->mBuffers[0].mData);
    auto *dst=static_cast<float*>(out->mBuffers[0].mData);
    const auto n=in->mBuffers[0].mDataByteSize/8;
    float mono[4096];
    int phase=s.phase.load(std::memory_order_relaxed);
    constexpr double floorGain=0.35481338923357547; // -9 dB
    double goal=phase==2 ? floorGain : 1;
    double step=(1-floorGain)/(s.rate*(phase==2 ? .055 : .240));
    for (UInt32 i=0; i<n; i++) {
        float l=src[2*i],r=src[2*i+1];
        if (!(fabs(l)<0.0001 && fabs(r)<0.0001)) { s.bad=true; return noErr; }
        s.gain+=std::clamp(goal-s.gain,-step,step);
        mono[i]=(l+r)*.5f;
        float a=dst[2*i]=float(l*s.gain),b=dst[2*i+1]=float(r*s.gain);
        if (phase && s.gain==goal) {
            auto &v=s.stat[phase];
            v.l+=l*l; v.r+=r*r; v.mono+=mono[i]*mono[i]; v.outL+=a*a; v.outR+=b*b; v.n++;
        }
    }
    ASRingWrite(s.asr,mono,n);
    if (start && end && end->mHostTime>start->mHostTime) s.delay=double(end->mHostTime-start->mHostTime);
    s.blocks.fetch_add(1,std::memory_order_relaxed);
    return noErr;
}

struct Child {
    NSTask *task=[NSTask new];
    ~Child() { if (task.running) { [task terminate]; [task waitUntilExit]; } }
};
static int probe(NSString *mode) {
    ID main=device();
    double rate=get(main,kAudioDevicePropertyNominalSampleRate,0.);
    printf("preflight output=%d input=%d channels=%u rate=%.0f\n",streamCount(main,output),streamCount(main,input),
           get(main,kAudioDevicePropertyStreamFormat,AudioStreamBasicDescription{},output).mChannelsPerFrame,rate);
    if (!main || (rate!=48000 && rate!=44100) || streamCount(main,input)!=0 || !stereo(main,output,rate)) {
        puts("BLOCKED: requires a stereo output-only Float32 device"); return 2;
    }
    Child generatorTask;
    NSTask *child=generatorTask.task;
    child.executableURL=[NSURL fileURLWithPath:NSProcessInfo.processInfo.arguments.firstObject];
    child.arguments=@[@"--generator"];
    if (![child launchAndReturnError:nil]) return 3;
    pid_t pid=child.processIdentifier;
    ID object=0;
    for (int i=0;i<100 && child.running && !object;i++) {
        usleep(30000);
        object=audioObject(pid);
    }
    if (!object || !child.running || ASParentPID(pid)!=getpid()) return 4;
    CATapDescription *desc=[[CATapDescription alloc] initStereoMixdownOfProcesses:@[@(object)]];
    desc.name=@"AutoSub synthetic player only";
    desc.privateTap=YES;
    desc.muteBehavior=CATapMutedWhenTapped;
    if (desc.exclusive || desc.processes.count!=1 || desc.processes.firstObject.unsignedIntValue!=object) return 5;
    puts("verified test child, stereo include list size 1, private, no hardware inputs");
    if ([mode isEqualToString:@"--preflight"]) return 0;
    Session s;
    if (!s.asr) return 6;
    s.rate=rate;
    NSString *hardware=uid(main,kAudioDevicePropertyDeviceUID);
    if (!hardware || !child.running || audioObject(pid)!=object || device()!=main) return 7;
    OSStatus status=AudioHardwareCreateProcessTap(desc,&s.tap);
    printf("create tap status=%d\n",status);
    if (status) return 8;
    NSString *tap=uid(s.tap,kAudioTapPropertyUID);
    if (!tap) return 9;
    NSDictionary *spec=@{
        @kAudioAggregateDeviceNameKey:@"AutoSub isolated stereo check",
        @kAudioAggregateDeviceUIDKey:NSUUID.UUID.UUIDString,
        @kAudioAggregateDeviceIsPrivateKey:@YES,
        @kAudioAggregateDeviceMainSubDeviceKey:hardware,
        @kAudioAggregateDeviceSubDeviceListKey:@[@{@kAudioSubDeviceUIDKey:hardware}],
        @kAudioAggregateDeviceTapAutoStartKey:@YES,
        @kAudioAggregateDeviceTapListKey:@[@{@kAudioSubTapUIDKey:tap,@kAudioSubTapDriftCompensationKey:@YES}]
    };
    status=AudioHardwareCreateAggregateDevice((__bridge CFDictionaryRef)spec,&s.aggregate);
    printf("aggregate status=%d\n",status);
    if (status) return 10;
    for(int j=0;j<40 && (!stereo(s.aggregate,input,rate)||!stereo(s.aggregate,output,rate));j++) usleep(25000);
    if (!stereo(s.aggregate,input,rate)||!stereo(s.aggregate,output,rate)) {
        puts("BLOCKED: unexpected aggregate format"); return 11;
    }
    status=AudioDeviceCreateIOProcID(s.aggregate,render,&s,&s.proc);
    if (status || device()!=main || !child.running || audioObject(pid)!=object || streamCount(main,input)!=0) return 12;
    status=AudioDeviceStart(s.aggregate,s.proc);
    printf("start status=%d\n",status);
    if (status) return 13;
    s.running=true;
    float samples[4096];
    double peak=0;
    ID expected=main;
    auto check=[&](int ms) {
        for(int i=0;i<ms;i+=10) {
            usleep(10000);
            if (s.bad || !child.running || device()!=expected || get(main,kAudioDevicePropertyNominalSampleRate,0.)!=rate) return false;
            UInt32 count=ASRingRead(s.asr,samples,4096);
            for (UInt32 j=0;j<count;j++) peak=std::max(peak,fabs(double(samples[j])));
        }
        return true;
    };
    for (int j=0;j<150 && peak<1e-9;j++) if (!check(100)) break;
    printf("warmup blocks=%u monoPeak=%.9f formatError=%d\n",s.blocks.load(),peak,int(s.bad.load()));
    if (s.bad || peak<1e-9) { puts("BLOCKED: no usable test samples"); return 14; }
    s.phase=1;
    if (!check(550)) return 15;
    if ([mode isEqualToString:@"--source-exit"]) {
        [child terminate]; [child waitUntilExit];
        if (check(50)) return 16;
        s.close();
        printf("source exit: stop and destroy=%s\n",s.bad ? "FAIL":"OK"); return s.bad?17:0;
    }
    NSURL *url=[NSURL fileURLWithPath:@"build/fixtures/voice-nano4-olga.wav"];
    AVAudioPlayer *player=[[AVAudioPlayer alloc] initWithContentsOfURL:url error:nil];
    player.volume=amplitude;
    if (![player play]) return 18;
    s.phase=2;
    if (!check(750) || !player.playing) return 19;
    if ([mode isEqualToString:@"--abrupt"]) { puts("simulated renderer loss during attenuation"); _exit(26); }
    if ([mode isEqualToString:@"--device-change"]) {
        expected=0; // Inject route mismatch, never write a HAL device property.
        if (check(50)) return 22;
        s.close();
        [player stop];
        bool ok=!s.bad && device()==main && audioObject(pid)==object;
        printf("simulated output mismatch: teardown and child still active=%d\n",int(ok));
        return ok?0:23;
    }
    [player stop];
    s.phase=3;
    if (!check(850)) return 20;
    s.close();
    mach_timebase_info_data_t tb;
    mach_timebase_info(&tb);
    printf("callback timestamp offset_ms=%.2f blocks=%u dropped=%llu closeError=%d\n",
           s.delay*tb.numer/tb.denom/1e6,s.blocks.load(),ASRingDropped(s.asr),int(s.bad.load()));
    bool ok=s.stat[1].report("normal",0) && s.stat[2].report("voice",-9) && s.stat[3].report("restored",0);
    double ratio=s.stat[1].n && s.stat[2].n && s.stat[1].mono ?
        sqrt(s.stat[2].mono/s.stat[2].n*s.stat[1].n/s.stat[1].mono) : 0;
    bool stable=device()==main && audioObject(pid)==object && !s.bad && !ASRingDropped(s.asr);
    printf("same output and child alive=%d ASR ratio=%.4f\n",int(stable),ratio);
    return ok && stable && fabs(ratio-1)<.02 ? 0:21;
}
int main(int argc, char **argv) {
    @autoreleasepool {
        setbuf(stdout,nullptr);
        if(argc!=2) return 1;
        NSString *mode=@(argv[1]);
        if ([mode isEqualToString:@"--generator"]) return generator();
        if (![@[@"--live",@"--source-exit",@"--preflight",@"--device-change",@"--abrupt"] containsObject:mode]) return 1;
        return probe(mode);
    }
}
