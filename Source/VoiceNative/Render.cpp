// One short utterance per invocation. No user text or samples in argv or files.
// A failed native model cannot take down capture or the settings window.
#include <onnxruntime_c_api.h>
#include <algorithm>
#include <cmath>
#include <cstring>
#include <fstream>
#include <iostream>
#include <vector>
#include <sys/resource.h>
using namespace std;

static const OrtApi *api;
static void check(OrtStatus *s) {
    if (s) {
        cerr << api->GetErrorMessage(s) << "\n";
        api->ReleaseStatus(s);
        exit(2);
    }
}
static void require(bool ok) { if (!ok) exit(3); }

// Pinned Kitten archives contain only stored little-endian float32 NumPy arrays.
// Read exactly one row, never unpack paths, pickle or compressed data.
static vector<float> style(const string &path, string key, size_t index) {
    ifstream file(path, ios::binary);
    key += ".npy";
    unsigned char h[30];
    for (int i=0; i<64 && file.read((char*)h,30); ++i) {
        auto u16 = [&](int at) { return h[at] + (h[at+1]<<8); };
        require(!memcmp(h,"PK\003\004",4) && u16(6)==0 && u16(8)==0);
        size_t bytes = u16(18) + (size_t(u16(20))<<16);
        require(bytes == 128+510*256*4 && u16(26)<128);
        string name(u16(26),0);
        file.read(name.data(),name.size());
        file.seekg(u16(28),ios::cur);
        if (name!=key) { file.seekg(bytes,ios::cur); continue; }
        string header(128,0);
        file.read(header.data(),128);
        require(header.find("NUMPY") == 1 && header.find("'<f4'") != string::npos &&
                header.find("(510, 256)") != string::npos && index<510);
        file.seekg(index*256*4,ios::cur);
        vector<float> out(256);
        require(bool(file.read((char*)out.data(),256*4)));
        return out;
    }
    exit(3);
}
static size_t elements(OrtValue *value, ONNXTensorElementDataType expected) {
    OrtTensorTypeAndShapeInfo *shape;
    check(api->GetTensorTypeAndShape(value,&shape));
    ONNXTensorElementDataType type;
    check(api->GetTensorElementType(shape,&type));
    require(type==expected);
    size_t n;
    check(api->GetTensorShapeElementCount(shape,&n));
    api->ReleaseTensorTypeAndShapeInfo(shape);
    return n;
}
int main(int argc, char **argv) {
    require(argc == 4);
    float speed;
    require(bool(cin >> speed) && speed>=0.75f && speed<=1.5f);
    vector<int64_t> ids{0};
    int token;
    while (cin>>token) {
        require(token>=0 && token<256 && ids.size()<=245);
        ids.push_back(token);
    }
    require(ids.size()>1);
    ids.push_back(10); ids.push_back(0);
    auto ref = style(argv[2],argv[3],ids.size()-1);
    api = OrtGetApiBase()->GetApi(ORT_API_VERSION);
    require(api);
    OrtEnv *env;
    check(api->CreateEnv(ORT_LOGGING_LEVEL_ERROR,"AutoSub",&env));
    OrtSessionOptions *opts;
    check(api->CreateSessionOptions(&opts));
    check(api->SetIntraOpNumThreads(opts,2));
    check(api->SetInterOpNumThreads(opts,1));
    check(api->SetSessionGraphOptimizationLevel(opts,ORT_ENABLE_ALL));
    OrtSession *s;
    check(api->CreateSession(env,argv[1],opts,&s));
    OrtMemoryInfo *mem;
    check(api->CreateCpuMemoryInfo(OrtArenaAllocator,OrtMemTypeDefault,&mem));
    OrtValue *in[3]{}, *out[2]{};
    const char *keys[]={"input_ids","style","speed"};
    int64_t dims[]={1,(int64_t)ids.size(),1,256};
    check(api->CreateTensorWithDataAsOrtValue(mem,ids.data(),ids.size()*8,dims,2,ONNX_TENSOR_ELEMENT_DATA_TYPE_INT64,&in[0]));
    check(api->CreateTensorWithDataAsOrtValue(mem,ref.data(),ref.size()*4,dims+2,2,ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT,&in[1]));
    check(api->CreateTensorWithDataAsOrtValue(mem,&speed,4,dims,1,ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT,&in[2]));
    OrtAllocator *alloc;
    check(api->GetAllocatorWithDefaultOptions(&alloc));
    char *names[2]{};
    for(int i=0;i<2;i++) check(api->SessionGetOutputName(s,i,alloc,&names[i]));
    check(api->Run(s,nullptr,keys,in,3,names,2,out));
    size_t count=elements(out[0],ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT);
    size_t n=elements(out[1],ONNX_TENSOR_ELEMENT_DATA_TYPE_INT64);
    require(count>256 && count<=24000*36 && n==ids.size());
    float *wav;
    int64_t *dur;
    check(api->GetTensorMutableData(out[0],(void**)&wav));
    check(api->GetTensorMutableData(out[1],(void**)&dur));
    int64_t total=0;
    for(size_t i=0;i<n;i++) { require(dur[i]>=0 && dur[i]<10000); total+=dur[i]; }
    require(total>0);
    size_t spf=max(1L,lround(double(count)/total));
    size_t trail=max(int64_t(0),dur[n-1]-1)*spf;
    if(trail+spf<count) count-=trail;
    vector<int16_t> pcm(count);
    float peak=0;
    for(size_t i=0;i<count;i++) {
        require(isfinite(wav[i]));
        float v=clamp(wav[i],-1.0f,1.0f)*min({1.f,i/120.f,(count-1-i)/120.f});
        peak=max(peak,abs(v));
        pcm[i]=lround(v*32767.f);
    }
    require(peak>0.001f);
    for(int i=0;i<2;i++) {
        alloc->Free(alloc,names[i]);
        api->ReleaseValue(out[i]);
    }
    for(auto *v:in) api->ReleaseValue(v);
    api->ReleaseMemoryInfo(mem);
    api->ReleaseSession(s);
    api->ReleaseSessionOptions(opts);
    api->ReleaseEnv(env);
    require(fwrite(pcm.data(),2,pcm.size(),stdout)==count);
    return 0;
}
