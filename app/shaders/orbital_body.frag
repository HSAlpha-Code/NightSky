#version 460 core
#include <flutter/runtime_effect.glsl>

// Eye space, positive z towards the observer. One small quad per body.
uniform float cx;
uniform float cy;
uniform float radius;
uniform float red;
uniform float green;
uniform float blue;
uniform float lx;
uniform float ly;
uniform float lz;
uniform float kind;
uniform float time;
uniform float seed;
uniform float ringTilt;
uniform float hasRings;
uniform float fillX;
uniform float fillY;
uniform float fillZ;
uniform float fillPower;
out vec4 fragColor;

float hash(vec2 p) {
  vec3 p3 = fract(vec3(p.xyx) * .1031);
  p3 += dot(p3, p3.yzx + 33.33);
  return fract((p3.x + p3.y) * p3.z);
}

float noise(vec2 p) {
  vec2 f = fract(p);
  vec2 i = floor(p);
  f = f*f*(3.-2.*f);
  return mix(mix(hash(i),hash(i+vec2(1,0)),f.x),
             mix(hash(i+vec2(0,1)),hash(i+vec2(1,1)),f.x),f.y);
}

float fbm(vec2 p) {
  mat2 m = mat2(1.61,1.21,-1.21,1.61);
  return .54*noise(p)+.27*noise(m*p)+.13*noise(m*m*p)+.06*noise(m*m*m*p);
}

vec4 stellar(vec2 p, float r, float aa, vec3 tint) {
  vec3 fire = pow(tint,vec3(3.25));
  float h = max(r-1.,0.);
  // Broad bloom and a narrow diffraction streak decay all the way to black.
  float bloom = .53*exp(-4.8*h)+.39*exp(-1.32*h)+.08*exp(-.78*h);
  float spike = .29*exp(-abs(p.y)*49.-abs(p.x)*.64);
  vec3 color = fire*bloom + spike*mix(fire,vec3(1.),.24);
  if (r<3.8) {
    vec2 d = p/max(.001,r);
    float t = time*.014;
    float plumes = fbm(d*6.+vec2(t,-t)+seed);
    float threads = noise(d*54.+plumes*2.+h*.82);
    float corona = plumes*plumes*(.32+threads)*exp(-h*(2.05+3.*(1.-plumes)));
    // Magnetic arches along the limb. The surface and corona evolve slowly.
    vec2 eddy = p*2.6 + vec2(t,seed);
    float disturbance = fbm(eddy)*.19 + noise(eddy*9.)*.026;
    float ridge = abs(r - .923 - disturbance - .22*smoothstep(.56,.82,plumes));
    float arcs = exp(-ridge*48.)*smoothstep(.54,.73,plumes);
    float wisps = noise(eddy*23.+disturbance);
    color += fire*(corona*.83 + arcs*(.28+.68*wisps));
    color += vec3(1.,.85,.6)*exp(-h*17.)*.54;
    if (r<1.+aa) {
      float z = sqrt(max(0.,1.-r*r));
      vec2 lat = p*vec2(1.,1.2)+z*.24+vec2(t,seed);
      float mottling = fbm(lat*11.+fbm(lat*4.));
      float grain = noise(lat*72.);
      float exposure = .77 + z*.37 + (mottling-.5)*.68 + (grain-.5)*.16;
      vec3 surface = mix(fire*1.12,vec3(1.,.992,.96),smoothstep(.55,1.22,exposure));
      color = mix(surface,color,smoothstep(1.-aa,1.+aa,r));
    }
  }
  color = min(vec3(1.),color) * (1.-smoothstep(5.,7.,r));
  return vec4(color,max(color.x,max(color.y,color.z)));
}

float rings(float distance) {
  float bands = .45+.45*noise(vec2(distance*78.,seed));
  return smoothstep(1.19,1.32,distance)*(1.-smoothstep(2.02,2.15,distance))
      * (1.-.85*(1.-smoothstep(.012,.036,abs(distance-1.78))))*bands;
}

void main() {
  vec2 p = (FlutterFragCoord().xy-vec2(cx,cy))/radius;
  float r = length(p);
  float aa = min(.25,.48/radius);
  vec3 tint = vec3(red,green,blue);
  if (kind<.5) {
    fragColor = stellar(p,r,aa,tint);
    return;
  }
  vec3 sun = vec3(lx,ly,lz);
  vec3 fill = vec3(fillX,fillY,fillZ);
  float c = cos(.27), s = sin(.27);
  mat2 axis = mat2(c,s,-s,c);
  vec2 q = axis*p;
  float opening = abs(ringTilt)<.025 ? .025 : ringTilt;
  vec3 ringNormal = vec3(-s*sqrt(1.-opening*opening),-c*sqrt(1.-opening*opening),opening);
  vec4 result = vec4(0.);
  if (r<1.+aa) {
    vec3 normal = vec3(p,sqrt(max(0.,1.-r*r)));
    float light = max(0.,dot(normal,sun));
    // Intersect the ray to the star with the ring plane for its cast shadow.
    float slope = dot(sun,ringNormal);
    if (hasRings>.5 && abs(slope)>.001) {
      float along = -dot(normal,ringNormal)/slope;
      if (along>0.) light *= 1.-.88*rings(length(normal+sun*along));
    }
    float diffuse = light+fillPower*max(0.,dot(normal,fill));
    vec3 color = vec3(0.);
    if (diffuse>0.) {
      vec2 uv = vec2(atan(q.x,max(.001,normal.z))+time*.022,q.y)*vec2(1.4,2.4)+seed;
      float cloud = fbm(uv*4.);
      vec3 albedo;
      if (kind>5.5) {
        // Unclassified. Soft neutral shading without invented surface features.
        albedo = tint*(.86+.12*cloud);
      } else if (kind>4.5) {
        // Super-Earth is a size class. Keep the texture ambiguous.
        albedo = mix(tint*.65,tint*1.08,fbm(uv*2.+cloud));
      } else if (kind>3.5) {
        float y = q.y+.016*(cloud-.5);
        float haze = fbm(vec2(uv.x*.45,y*8.+cloud*.22));
        float cirrus = smoothstep(.64,.9,fbm(vec2(uv.x,y*38.+cloud)));
        albedo = mix(tint*vec3(.38,.60,.82),tint*1.13,haze);
        albedo = mix(albedo,vec3(.87,.94,1.),cirrus*.52);
      } else if (kind>1.5 && kind<2.5) {
        float y = q.y+.041*(cloud-.5);
        float bands = fbm(vec2(uv.x*.6,y*23.));
        float wisps = fbm(vec2(uv.x*2.,y*98.+cloud));
        albedo = mix(tint*.44,mix(tint,vec3(1.,.94,.87),.56),
                     smoothstep(.19,.85,bands*.74+wisps*.26));
      } else {
        float rock = fbm(uv*2.1+cloud)+.105*noise(uv*26.);
        albedo = mix(tint*.38,tint*1.15,smoothstep(.22,.85,rock));
        if (kind<1.5) {
          albedo = mix(albedo,vec3(.94,.94,.91),smoothstep(.56,.79,cloud)*.85);
        }
      }
      color = albedo*pow(diffuse,.59)*1.22;
      float rim = pow(1.-normal.z,3.)*smoothstep(0.,.32,diffuse);
      if (kind<2.5 || (kind>3.5 && kind<4.5)) color += mix(tint,vec3(1.),.52)*rim*.72;
    }
    // The unlit hemisphere is opaque black, including against the stellar halo.
    result = vec4(min(color,vec3(1.)),1.)*(1.-smoothstep(1.-aa,1.+aa,r));
  }
  if (hasRings>.5 && (r>=1. || q.y/opening>0.)) {
    vec3 pos = vec3(p,q.y*sqrt(1.-opening*opening)/opening);
    float a = rings(length(pos));
    float shadow = dot(pos,sun)<0. ? smoothstep(.96,1.05,length(cross(pos,sun))) : 1.;
    vec3 color = vec3(.87,.79,.66)*shadow*(.32+.68*abs(dot(sun,ringNormal)));
    result = result*(1.-a)+vec4(color,1.)*a;
  }
  fragColor = result;
}
