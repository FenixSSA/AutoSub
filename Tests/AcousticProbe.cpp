// Offline experiment only. The target has no capture device or playback code.
// Input: known synthetic wav fixtures converted to mono LEI16 with afconvert.
#include <onnxruntime_c_api.h>
#include <rnnoise.h>
#include <Accelerate/Accelerate.h>
#include <cmath>
#include <cstdio>
#include <fstream>
#include <vector>
#include <chrono>
#include <random>
#include <string>
#include <numeric>
#include <algorithm>
#include <sys/resource.h>
using namespace std;
using Samples=vector<float>;
auto now(){return chrono::steady_clock::now();}
double ms(chrono::steady_clock::time_point t){return chrono::duration<double,milli>(now()-t).count();}
Samples readAudio(string name) {
    ifstream f("probes/"+name+".wav",ios::binary);
    string data((istreambuf_iterator<char>(f)),{});
    auto p=data.find("data");
    if(p==string::npos) exit(3);
    unsigned len; memcpy(&len,data.data()+p+4,4);
    Samples out;
    for(size_t i=p+8;i+1<data.size() && i<p+8+len;i+=2){
        int16_t x; memcpy(&x,data.data()+i,2); out.push_back(x/32768.f);
    }
    return out;
}
void mixing(){
    const int sr=48000;
    auto speech=readAudio("speech");
    int n=(speech.size()/480-1)*480;
    Samples bed(n),mix(n),estimated(n+480);
    double gain=pow(10.,-9./20);
    mt19937 rng(682);
    normal_distribution<float> noise(0,0.008);
    double error=0;
    for(int i=0;i<n;i++){
        double s=i/double(sr);
        bed[i]=0.04*sin(2*M_PI*197*s)+noise(rng)+0.16*exp(-fmod(s,0.62)*53)*sin(2*M_PI*930*s);
        mix[i]=speech[i]+bed[i];
        double a=clamp(min((s-.25)/.055,(1.65-s)/.24),0.,1.);
        double g=1-(1-gain)*a;
        double left=speech[i]+bed[i],right=speech[i]-bed[i];
        double l=left*g,r=right*g;
        error=max(error,abs(l*right-r*left));
        if((s<.25 || s>1.65) && (l!=left || r!=right))exit(1);
        if(i==sr)printf("stereo level=%0.3f dB attack=55ms release=240ms\n",20*log10(abs(l/left)));
    }
    printf("stereo ratio error=%g, bypass exact\n",error);
    auto t=now();
    auto state=rnnoise_create(nullptr);
    for(int i=0;i<=n;i+=480){
        float v[480]={};
        if(i<n)for(int j=0;j<480;j++) v[j]=mix[i+j]*32768;
        rnnoise_process_frame(state,&estimated[i],v);
    }
    rnnoise_destroy(state);
    double rtf=ms(t)*sr/1000/n;
    double best=-1e20;int lag=0;
    for(int offset=440;offset<=480;offset++){
        double dot=0;
        for(int i=0;i<n;i++) dot+=speech[i]*estimated[i+offset];
        if(dot>best){best=dot;lag=offset;}
    }
    double err=0,bg=0,sv=0,sy=0,by=0;
    for(int i=0;i<n;i++){
        double result=mix[i]-(1-gain)*estimated[i+lag]/32768;
        err+=pow(result-(gain*speech[i]+bed[i]),2);
        sv+=speech[i]*speech[i]; bg+=bed[i]*bed[i];
        sy+=speech[i]*result; by+=bed[i]*result;
    }
    printf("RNNoise lag=%d RTF=%.4f speechProjection=%.2fdB bedProjection=%.2fdB rmsErrorOverBed=%.3f\n",
            lag,rtf,20*log10(sy/sv),20*log10(by/bg),sqrt(err/bg));
}
static const OrtApi *api;
void check(OrtStatus *s){if(s){fprintf(stderr,"%s\n",api->GetErrorMessage(s));exit(4);}}
static OrtSession *session;
static OrtMemoryInfo *mem;
double predict(const Samples& x){
    const int frames=301;
    vector<float> mfcc(40*frames);
    auto fft=vDSP_DFT_zop_CreateSetup(nullptr,512,vDSP_DFT_FORWARD);
    auto hz=[](double mel){return mel<15 ? mel*(200./3) : 1000*exp((mel-15)*log(6.4)/27);};
    double edge[82];
    for(int i=0;i<82;i++)edge[i]=hz((15+log(8)*27/log(6.4))*i/81);
    double dec[frames][80], maxdb=-1e9;
    for(int f=0;f<frames;f++){
        float in[512]={},zi[512]={},re[512],im[512];
        for(int k=0;k<512;k++){
            int j=f*160+k-256;
            if(j>=0 && j<min(48000,int(x.size())))in[k]=x[j]*0.5*(1-cos(2*M_PI*k/512));
        }
        vDSP_DFT_Execute(fft,in,zi,re,im);
        for(int b=0;b<80;b++){
            double a=edge[b],m=edge[b+1],z=edge[b+2],energy=0;
            for(int k=ceil(a/31.25);k<=256 && k*31.25<z;k++){
                double h=k*31.25;
                energy+=(re[k]*re[k]+im[k]*im[k])*min((h-a)/(m-a),(z-h)/(z-m))*2/(z-a);
            }
            dec[f][b]=10*log10(max(energy,1e-10));
            maxdb=max(maxdb,dec[f][b]);
        }
    }
    vDSP_DFT_DestroySetup(fft);
    for(int c=0;c<40;c++){
        float *v=&mfcc[c*frames];double mean=0,var=0;
        for(int b=0;b<80;b++){
            double w=cos(M_PI*c*(b+.5)/80);
            for(int f=0;f<frames;f++)v[f]+=max(maxdb-80,dec[f][b])*w;
        }
        for(int f=0;f<frames;f++)mean+=v[f]/frames;
        for(int f=0;f<frames;f++)var+=pow(v[f]-mean,2)/frames;
        for(int f=0;f<frames;f++)v[f]=(v[f]-mean)/(sqrt(var)+1e-8);
    }
    int64_t shape[]={1,40,frames}; OrtValue *in,*out=nullptr;
    check(api->CreateTensorWithDataAsOrtValue(mem,mfcc.data(),mfcc.size()*sizeof(float),shape,3,ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT,&in));
    const char *key="mfcc",*output="logits";
    check(api->Run(session,nullptr,&key,&in,1,&output,1,&out));
    float *v;check(api->GetTensorMutableData(out,(void**)&v));
    double p=1./(1.+exp(-v[0]));
    api->ReleaseValue(in);api->ReleaseValue(out);
    return p;
}
int main(){
    mixing();
    api=OrtGetApiBase()->GetApi(ORT_API_VERSION);
    OrtEnv *env;OrtSessionOptions *opts;
    check(api->CreateEnv(ORT_LOGGING_LEVEL_ERROR,"probe",&env));
    check(api->CreateSessionOptions(&opts));check(api->SetIntraOpNumThreads(opts,1));
    check(api->CreateSession(env,"pitch-gender_classifier_200k.onnx",opts,&session));
    check(api->CreateCpuMemoryInfo(OrtArenaAllocator,OrtMemTypeDefault,&mem));
    vector<double> elapsed;
    int confident=0,correct=0;
    auto trial=[&](string label,Samples x,int preset){
        auto t=now();double p=predict(x);elapsed.push_back(ms(t));
        bool ok=x.size()>=40000 && (p<.05 || p>.95);
        if(preset>=0 && ok) {confident++;correct+=(p>.5)==preset;}
        printf("%s %.2fs score=%.4f accepted=%d expectedPreset=%d\n",label.c_str(),x.size()/16000.,p,ok,preset);
    };
    for(int i=1;i<=12;i++){string s="turn"+to_string(i); trial(s,readAudio(s),i==1||i==3||i==7||i==10 ? 0:1);}
    trial("Milena",readAudio("ru"),1);trial("Olga",readAudio("voice-nano4-olga"),1);trial("Sergei",readAudio("voice-nano4-sergei"),0);
    auto a=readAudio("turn1"),b=readAudio("turn2");a.resize(min(a.size(),b.size()));
    auto noisy=a;mt19937 rng(511);normal_distribution<float> noise(0,.04);
    for(size_t i=0;i<a.size();i++){a[i]=0.5*(a[i]+b[i]);noisy[i]+=noise(rng);}
    trial("overlap",a,-1);trial("noisy",noisy,-1);
    sort(elapsed.begin(),elapsed.end());
    rusage u;getrusage(RUSAGE_SELF,&u);
    printf("clean n=15 confident=%d correct=%d allTrialsP95=%.2fms nominalRTF=%.5f processPeakRSS=%.1fMiB\n",
           confident,correct,elapsed.back(),elapsed.back()/3000,u.ru_maxrss/1048576.);
    api->ReleaseMemoryInfo(mem);api->ReleaseSession(session);api->ReleaseSessionOptions(opts);api->ReleaseEnv(env);
}
