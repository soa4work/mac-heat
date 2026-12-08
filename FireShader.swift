// Generated from production/fire_kernel.h by make_metal_source.py.
// Native icon, type and Welcome remain in Intro.swift; this library draws only heat.
enum FireShader {
    static let source = """
#include <metal_stdlib>
using namespace metal;
#define HP_SIN sin
#define HP_COS cos
#define HP_EXP exp
#define HP_LOG log
#define HP_SQRT sqrt
#define HP_FLOOR floor
#define HP_ABS abs
#define HP_MIN min
#define HP_MAX max
/* Heat Pulse: incandescent membranes following the approved silk trajectories.
 * This scalar kernel is shared verbatim by the Metal source and CPU preview.
 * HP_* math macros are supplied by the caller. No desktop sampling or state.
 */
typedef struct { float width, height, cx, cy, time, icon, scale, gain; } HPParams;
typedef struct { float r, g, b, a; } HPColor;
typedef struct {
    HPParams p;
    float unit, birth, charge, peak, burst, shape, alpha, travel, fade;
} HPFrame;

static inline float hpClamp(float x,float a,float b) { return HP_MIN(b,HP_MAX(a,x)); }
static inline float hpRamp(float t,float a,float b) {
    float x=hpClamp((t-a)/(b-a),0.0f,1.0f); return x*x*(3.0f-2.0f*x);
}
static inline float hpGauss(float x) { return HP_EXP(-x*x); }
static inline float hpFract(float x) { return x-HP_FLOOR(x); }
static inline float hpHash(float x,float y) {
    float a=hpFract(x*0.1031f), b=hpFract(y*0.1030f), c=hpFract(x*0.0973f);
    float d=a*(b+33.33f)+b*(c+33.33f)+c*(a+33.33f);
    a+=d; b+=d; c+=d;
    return hpFract((a+b)*c);
}
static inline float hpNoise(float x,float y) {
    float ix=HP_FLOOR(x), iy=HP_FLOOR(y), fx=x-ix, fy=y-iy;
    fx=fx*fx*(3.0f-2.0f*fx); fy=fy*fy*(3.0f-2.0f*fy);
    float a=hpHash(ix,iy),b=hpHash(ix+1.0f,iy),c=hpHash(ix,iy+1.0f),d=hpHash(ix+1.0f,iy+1.0f);
    return (a+(b-a)*fx)*(1.0f-fy)+(c+(d-c)*fx)*fy;
}
static inline HPFrame hpFrame(HPParams p) {
    HPFrame f; f.p=p; f.unit=HP_MIN(p.width,p.height);
    f.birth=hpRamp(p.time,0.0f,0.65f);
    f.charge=hpRamp(p.time,2.7f,3.15f);
    f.peak=hpRamp(p.time,3.15f,3.25f)*(1.0f-hpRamp(p.time,3.3f,3.9f));
    f.burst=hpRamp(p.time,3.2f,3.35f)*(1.0f-hpRamp(p.time,3.5f,4.4f));
    f.shape=hpRamp(p.time,0.5f,1.8f)*(0.5f+0.5f*hpRamp(p.time,0.8f,2.8f))*(1.0f-0.85f*f.charge+0.7f*f.burst);
    f.alpha=hpRamp(p.time,0.5f,1.4f)*(1.0f-0.6f*hpRamp(p.time,3.7f,4.5f))*(1.0f-hpRamp(p.time,4.5f,5.3f));
    f.travel=HP_MIN(p.time,3.2f)+HP_LOG(1.0f+HP_MAX(0.0f,p.time-3.2f)*2.0f)*0.5f;
    f.fade=1.0f-hpRamp(p.time,3.65f,4.65f);
    return f;
}
static inline float hpCurve(HPFrame f,float u,int band) {
    float n=(float)band;
    float env=HP_SIN(HP_MIN(1.0f,HP_ABS(u)*1.25f)*1.57079632679f)*(1.0f-0.25f*HP_ABS(u))+0.06f;
    float ph=u*(3.0f+0.45f*n)-f.travel*(1.2f+0.2f*n)+n*1.7f;
    float amp=f.unit*(0.14f+0.022f*n)*f.shape*(1.0f+0.3f*f.peak);
    return f.p.cy+amp*env*(HP_SIN(ph)+0.22f*HP_SIN(1.9f*ph+n));
}
static inline HPColor hpShade(HPFrame f,float x,float y) {
    HPColor o; o.r=0.0f;o.g=0.0f;o.b=0.0f;o.a=0.0f;
    float t=f.p.time;
    if(t<0.35f || t>4.65f || f.p.gain<=0.0f) return o;
    float u=(x-f.p.cx)/(f.p.width*0.52f);
    float qx=(x-f.p.cx)/f.unit,qy=(y-f.p.cy)/f.unit;
    if(HP_ABS(qy)>0.55f || HP_ABS(u)>1.06f) return o;
    float edgeFade=1.0f-hpRamp(HP_ABS(u),0.74f,1.02f);
    float er=0.0f,eg=0.0f,eb=0.0f;

    /* Heat lives on the same four curves. Localized moving pockets, never a
       global horizontal fire strip. The fine SwiftUI fibers remain above it. */
    for(int band=0;band<4;band++) {
        float n=(float)band;
        float depth=band==0?1.0f:(band==1?0.68f:(band==2?0.24f:0.12f));
        float yy=hpCurve(f,u,band);
        float dy=y-yy;
        float width=f.unit*(0.014f+0.020f*hpRamp(t,1.1f,2.65f));
        width*=1.0f-0.48f*f.charge+0.22f*f.burst;
        if(HP_ABS(dy)>width*4.2f) continue;
        float v=dy/HP_MAX(width,0.5f);
        float fold=0.48f*HP_SIN(u*12.0f-f.travel*2.1f+n*1.6f)
                  +0.20f*HP_SIN(u*25.0f+f.travel*1.25f+n*2.0f);
        float center1=(-0.48f+0.10f*HP_SIN(f.travel*1.2f+n))*(1.0f-0.72f*f.charge);
        float center2=(0.43f+0.12f*HP_SIN(f.travel*0.9f+n*2.0f))*(1.0f-0.72f*f.charge);
        float patches=0.14f+0.86f*hpGauss((u-center1)/0.23f)+0.62f*hpGauss((u-center2)/0.18f);
        patches*=0.70f+0.30f*hpGauss(u/0.70f);
        float d=v-fold;
        float texture=hpNoise(u*18.0f-f.travel*3.2f+n*17.0f,v*1.3f+f.travel*0.55f);
        float detail=hpNoise(u*47.0f-f.travel*5.1f+n*8.0f,v*3.0f-f.travel*0.7f);
        d-=(texture-0.5f)*0.45f;
        /* Thin semitransparent hot surfaces. Texture affects internal density,
           while the large-scale silhouette stays smooth and intentional. */
        float membrane=hpGauss(d/0.65f)*(0.18f+1.50f*texture*texture)*(0.65f+0.35f*detail);
        float rimOffset=0.40f+0.22f*texture;
        float curl=hpGauss((d-rimOffset)/0.15f)*(0.25f+0.75f*texture);
        float opposite=hpGauss((d+0.42f-0.1f*texture)/0.12f)*0.30f;
        float halo=hpGauss(d/2.2f)*0.032f;
        float sootEdge=hpGauss((d-0.9f)/0.8f)*(0.35f+0.65f*texture)*0.14f;
        float a=f.alpha*f.fade*edgeFade*depth*patches*(0.86f-0.22f*f.charge)*(1.0f-0.45f*f.peak);
        er+=a*(membrane*1.70f+curl*1.25f+opposite*0.75f+halo+sootEdge);
        eg+=a*(membrane*0.23f+curl*0.48f+opposite*0.26f+halo*0.12f+sootEdge*0.045f);
        eb+=a*(membrane*0.008f+curl*0.055f+opposite*0.025f);

        /* A tiny, wandering incandescent edge. Its subpixel width is defined in
           logical points with native drawable scale, never a low-res blur. */
        float sharpWidth=HP_MAX(0.45f,0.78f/HP_MAX(f.p.scale,1.0f));
        float sharp=hpGauss((dy-width*(fold+rimOffset))/sharpWidth);
        float tip=hpGauss((u-center1+0.04f)/0.13f)*(0.6f+0.4f*detail);
        er+=a*sharp*tip*0.72f; eg+=a*sharp*tip*0.47f; eb+=a*sharp*tip*0.18f;
    }

    /* Two asymmetric, tapered heat veils peel away from the hero curves.
       Their lower edge is the moving silk curve itself, never a screen-space
       floor. Tiny edge breaks suggest combustion without a noisy flame wall. */
    float veilLife=hpRamp(t,1.0f,1.85f)*(1.0f-hpRamp(t,3.12f,3.40f));
    if(veilLife>0.001f) {
        for(int veil=0;veil<2;veil++) {
            float n=(float)veil;
            float direction=veil==0?-1.0f:1.0f;
            float middle=(veil==0?-0.43f:0.39f)+0.025f*HP_SIN(t*1.1f+n*2.0f);
            middle*=1.0f-0.72f*f.charge;
            float halfWidth=(0.095f-0.015f*n)*(1.0f-0.35f*f.charge);
            float local=(u-middle)/halfWidth;
            if(local<=-1.0f || local>=1.0f) continue;
            float z=(local+1.0f)*0.5f;
            float tip=HP_SIN(z*3.14159265359f);
            float arch=tip*tip*(1.0f+0.16f*HP_SIN(z*7.0f-t*1.7f+n));
            float base=hpCurve(f,u,veil);
            float height=f.unit*(0.044f-0.007f*n)*veilLife*(1.0f-0.82f*f.charge);
            float top=base+direction*height*arch;
            float normal=(y-base)*direction;
            float span=HP_MAX(height*arch,0.5f);
            float across=normal/span;
            float density=hpNoise(z*7.0f-t*0.55f,n*7.0f+across*2.0f);
            float edgeBreak=hpNoise(z*18.0f-t*1.6f,4.7f+n*7.1f);
            float envelope=hpRamp(z,0.0f,0.12f)*(1.0f-hpRamp(z,0.82f,1.0f));
            float body=hpRamp(across,-0.04f,0.18f)*(1.0f-hpRamp(across,0.68f,1.05f));
            body*=envelope*(0.12f+0.18f*density);
            float rim=hpGauss((y-top)/0.85f)*envelope*(0.20f+0.80f*hpRamp(edgeBreak,0.24f,0.64f));
            float curlY=top-direction*span*(0.16f+0.12f*HP_SIN(z*8.0f-t+n));
            float curl=hpGauss((y-curlY)/1.15f)*envelope*0.23f;
            float glow=hpGauss((y-top)/7.0f)*envelope*0.055f;
            float a=veilLife*(1.0f-0.55f*n)*edgeFade;
            er+=a*(body*1.00f+rim*0.92f+curl*0.60f+glow);
            eg+=a*(body*0.14f+rim*0.39f+curl*0.20f+glow*0.20f);
            eb+=a*(body*0.004f+rim*0.042f+curl*0.012f);
        }
    }

    /* Twelve finite ember trails at the one main impact. Their trajectories
       expand in a flattened perspective plane, with no continuous star field. */
    if(t>3.2f && t<4.55f) {
        for(int i=0;i<12;i++) {
            float n=(float)i;
            float age=t-(3.2f+0.012f*(float)(i%3));
            float life=0.58f+0.045f*(float)(i%5);
            if(age<=0.0f || age>=life) continue;
            float theta=n*2.39996322973f+0.32f;
            float sx=HP_COS(theta), sy=HP_SIN(theta)*0.64f;
            float speed=f.unit*(0.42f+0.035f*(float)(i%4));
            float r=f.p.icon*0.40f+speed*(age-0.30f*age*age);
            float px=f.p.cx+sx*r, py=f.p.cy+sy*r-age*age*f.unit*0.03f;
            float length=f.unit*(0.008f+0.005f*(float)(i%3))*(1.0f-age/life);
            float ax=px-sx*length, ay=py-sy*length;
            float vx=px-ax,vy=py-ay;
            float z=hpClamp(((x-ax)*vx+(y-ay)*vy)/HP_MAX(vx*vx+vy*vy,0.0001f),0.0f,1.0f);
            float dx=x-(ax+vx*z),dy=y-(ay+vy*z);
            if(HP_ABS(dx)>6.0f || HP_ABS(dy)>6.0f) continue;
            float dist2=dx*dx+dy*dy;
            float spark=(HP_EXP(-dist2/0.62f)+0.15f*HP_EXP(-dist2/6.5f));
            spark*=(0.25f+0.75f*z)*hpRamp(age,0.0f,0.025f)*hpGauss(age/(life*0.60f));
            er+=spark*1.25f;eg+=spark*0.64f;eb+=spark*0.16f;
        }
    }
    float gain=f.p.gain;
    o.r=1.0f-HP_EXP(-er*gain);
    o.g=1.0f-HP_EXP(-eg*gain);
    o.b=1.0f-HP_EXP(-eb*gain);
    o.a=HP_MAX(o.r,HP_MAX(o.g,o.b));
    return o; /* premultiplied display RGB, alpha=max(R,G,B) */
}

struct FireParams { float2 size; float2 center; float time, icon, scale, gain; };
struct FireVertexOut { float4 position [[position]]; float2 uv; };
vertex FireVertexOut fireVertex(uint id [[vertex_id]]) {
    float2 q = float2((id << 1) & 2, id & 2);
    FireVertexOut out;
    out.position = float4(q * 2.0f - 1.0f, 0.0f, 1.0f);
    out.uv = float2(q.x, 1.0f - q.y);
    return out;
}
fragment float4 fireFragment(FireVertexOut in [[stage_in]], constant FireParams& p [[buffer(0)]]) {
    HPParams hp;
    hp.width=p.size.x; hp.height=p.size.y; hp.cx=p.center.x; hp.cy=p.center.y;
    hp.time=p.time; hp.icon=p.icon; hp.scale=p.scale; hp.gain=p.gain;
    HPColor c=hpShade(hpFrame(hp),in.uv.x*p.size.x,in.uv.y*p.size.y);
    return float4(c.r,c.g,c.b,c.a);
}
"""
}
