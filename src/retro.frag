in vec2 fragTexCoord;
uniform sampler2D texture0;
uniform vec2 resolution;
uniform float time;
uniform float fChroma, fPosterize, fDither, fGameBoy;
uniform float fCGA, fPalette, fSepia, fMono, fAmber;
uniform float fEdges, fScanlines, fVHS, fGrain;
uniform float fDepthBlur, fBloom, fVignette;
uniform float fDeepShadows, fBrightHighlights;
uniform sampler2D sceneDepth;
uniform vec4 lens; // Near, far, focal distance and perspective flag.
uniform vec4 fCurve; // x/y curvature, same-axis bulge, overscan
out vec4 finalColor;

float hash21(vec2 p){ p=fract(p*vec2(123.34,456.21)); p+=dot(p,p+45.32); return fract(p.x*p.y); }
float tapeNoise(vec2 pixel, float clock){
  float tick = floor(clock);
  vec2 drift = vec2(137.0, 291.0);
  float a = hash21(pixel + mod(tick,97.0)*drift);
  float b = hash21(pixel + mod(tick+1.0,97.0)*drift);
  return mix(a,b,smoothstep(0.0,1.0,fract(clock))) - 0.5;
}

vec2 clampTexel(vec2 uv){
  vec2 halfTexel = 0.5/resolution;
  return clamp(uv, halfTexel, 1.0-halfTexel);
}
vec2 diskAspect(){
  return vec2(resolution.y/resolution.x, 1.0);
}
vec4 sourceTap(vec2 p){
  // A colour-fringe or VHS tap can cross an edge independently of the tube.
  vec2 reflected = 1.0 - abs(mod(p, 2.0) - 1.0);
  return texture(texture0, clampTexel(reflected));
}

float viewDepth(vec2 uv) {
  float depth = texture(sceneDepth, clampTexel(uv)).r;
  return lens.w == 0.0 ? mix(lens.x, lens.y, depth)
                       : lens.x * lens.y / (lens.y - depth * (lens.y-lens.x));
}

// Opposed pairs keep the disk centered even at a coarse scene resolution.
const vec2 disk[12] = vec2[12](
  vec2(0.28, 0.16), vec2(-0.28,-0.16), vec2(-0.24,0.45), vec2(0.24,-0.45),
  vec2(0.64,-0.12), vec2(-0.64,0.12), vec2(0.48,0.62), vec2(-0.48,-0.62),
  vec2(-0.26,0.88), vec2(0.26,-0.88), vec2(0.89,-0.40), vec2(-0.89,0.40));

vec3 depthBlur(vec2 uv, vec3 center) {
  float z = viewDepth(uv);
  float amount = smoothstep(0.65, 5.0, abs(z-lens.z)) * fDepthBlur;
  vec2 fromCenter = (fragTexCoord - 0.5) * resolution / min(resolution.x, resolution.y);
  amount *= mix(0.20, 1.0, smoothstep(0.08, 0.50, length(fromCenter)));
  if (amount < 0.001) return center;
  vec2 radius = diskAspect() * (0.013 * amount);
  vec3 sum = center * 2.0;
  float total = 2.0;
  for (int i=0; i<disk.length(); ++i) {
    vec2 sampleUV = uv + disk[i]*radius;
    // Keep sharply focused foreground silhouettes out of background samples.
    float weight = 1.0-smoothstep(0.45,1.75,z-viewDepth(sampleUV));
    sum += weight*sourceTap(sampleUV).rgb;
    total += weight;
  }
  return mix(center,sum/total,smoothstep(0.0,0.22,amount));
}

vec3 brightPass(vec3 c) {
  float peak = max(c.r,max(c.g,c.b));
  return c*smoothstep(0.54,0.93,peak);
}

vec3 bloomGlow(vec2 uv, vec3 center) {
  vec2 radius = diskAspect() * 0.016;
  vec3 sum = 2.0*brightPass(center);
  float weight = 2.0;
  for (int i=0; i<disk.length(); ++i) {
    float w = 1.0 - 0.75*dot(disk[i],disk[i]);
    sum += w*brightPass(sourceTap(uv+radius*disk[i]).rgb);
    weight += w;
  }
  return sum/weight;
}
// 4x4 Bayer matrix, thresholds at +0.5/16 centers.
const float bayer[16] = float[16](
     0.0,  8.0,  2.0, 10.0,
    12.0,  4.0, 14.0,  6.0,
     3.0, 11.0,  1.0,  9.0,
    15.0,  7.0, 13.0,  5.0);
// Dark to light.
const vec3 gbRamp[4] = vec3[4](
    vec3(0.055, 0.149, 0.055),
    vec3(0.188, 0.384, 0.188),
    vec3(0.545, 0.675, 0.059),
    vec3(0.741, 0.890, 0.420));
// CGA mode-4 high intensity: black / cyan / magenta / white.
const vec3 cga4[4] = vec3[4](
    vec3(0.0), vec3(0.333, 1.0, 1.0), vec3(1.0, 0.333, 1.0), vec3(1.0));
// DawnBringer 16 palette.
const vec3 db16[16] = vec3[16](
    vec3(0.078, 0.047, 0.110), vec3(0.267, 0.141, 0.204),
    vec3(0.188, 0.204, 0.427), vec3(0.306, 0.290, 0.306),
    vec3(0.522, 0.298, 0.188), vec3(0.204, 0.396, 0.141),
    vec3(0.816, 0.275, 0.282), vec3(0.459, 0.443, 0.380),
    vec3(0.349, 0.490, 0.808), vec3(0.824, 0.490, 0.173),
    vec3(0.522, 0.584, 0.631), vec3(0.427, 0.667, 0.173),
    vec3(0.824, 0.667, 0.600), vec3(0.427, 0.761, 0.792),
    vec3(0.855, 0.831, 0.369), vec3(0.871, 0.933, 0.839));
void main(){
  vec2 tube = tubeUV(fragTexCoord, fCurve);
  vec2 uv = tube;
  if (fVHS > 0.0){
    float row = floor(uv.y*resolution.y);
    float band = smoothstep(0.986, 1.0, sin(uv.y*7.0 + time*1.6)*0.5 + 0.5);
    uv.x += band*fVHS*tapeNoise(vec2(row,7.0),time*13.0)*1.8/resolution.x;
  }
  vec4 baseTex = sourceTap(uv);
  vec3 col;
  if (fChroma > 0.0){
    float off = fChroma*0.0045;
    vec2 o = vec2(off, 0.0);
    col.r = sourceTap(uv + o).r;
    col.g = baseTex.g;
    col.b = sourceTap(uv - o).b;
    col += fVHS * (luma(baseTex.rgb) - luma(col));
  } else { col = baseTex.rgb; }
  if (fDepthBlur > 0.0) col = depthBlur(uv, col);
  float tone = luma(col);
  col *= 1.0 - 0.56 * fDeepShadows * (1.0 - smoothstep(0.05, 0.42, tone));
  col += (1.0 - clamp(col, 0.0, 1.0)) * (0.52 * fBrightHighlights * smoothstep(0.38, 0.84, tone));
  if (fBloom > 0.0) col += (1.0-clamp(col,0.0,1.0))*bloomGlow(uv,baseTex.rgb)*fBloom;
  float edgeF = 0.0;
  if (fEdges > 0.0){
    vec2 t = 1.5/resolution;
    float tl = luma(sourceTap(uv + vec2(-t.x, -t.y)).rgb);
    float tc = luma(sourceTap(uv + vec2( 0.0, -t.y)).rgb);
    float tr = luma(sourceTap(uv + vec2( t.x, -t.y)).rgb);
    float ml = luma(sourceTap(uv + vec2(-t.x,  0.0)).rgb);
    float mr = luma(sourceTap(uv + vec2( t.x,  0.0)).rgb);
    float bl = luma(sourceTap(uv + vec2(-t.x,  t.y)).rgb);
    float bc = luma(sourceTap(uv + vec2( 0.0,  t.y)).rgb);
    float br = luma(sourceTap(uv + vec2( t.x,  t.y)).rgb);
    float gx = (tr + 2.0*mr + br) - (tl + 2.0*ml + bl);
    float gy = (bl + 2.0*bc + br) - (tl + 2.0*tc + tr);
    edgeF = clamp(length(vec2(gx, gy))*2.2, 0.0, 1.0)*fEdges;
  }
  if (fPosterize > 0.0){
    float levels = mix(48.0, 4.0, fPosterize);
    col = floor(col*levels + 0.5)/levels;
  }
  if (fDither > 0.0){
    int bx = int(mod(floor(uv.x*resolution.x), 4.0));
    int by = int(mod(floor(uv.y*resolution.y), 4.0));
    float th = (bayer[by*4 + bx] + 0.5)/16.0 - 0.5;
    float levels = 6.0;
    vec3 q = clamp(floor((col + th*(1.5/levels))*levels + 0.5)/levels, 0., 1.);
    col = mix(col, q, fDither);
  }
  if (fGameBoy > 0.0){
    int gstep = int(clamp(floor(luma(col)*4.0), 0.0, 3.0));
    col = mix(col, gbRamp[gstep], fGameBoy);
  }
  if (fCGA > 0.0){
    vec3 best = cga4[0];
    float bestD = dot(col - cga4[0], col - cga4[0]);
    for (int i = 1; i < cga4.length(); i++){
      vec3 d = col - cga4[i];
      float dist = dot(d, d);
      if (dist < bestD){ bestD = dist; best = cga4[i]; }
    }
    col = mix(col, best, fCGA);
  }
  if (fPalette > 0.0){
    vec3 best = db16[0];
    float bestD = dot(col - db16[0], col - db16[0]);
    for (int i = 1; i < db16.length(); i++){
      vec3 d = col - db16[i];
      float dist = dot(d, d);
      if (dist < bestD){ bestD = dist; best = db16[i]; }
    }
    col = mix(col, best, fPalette);
  }
  if (fSepia > 0.0){
    float l = luma(col);
    col = mix(col, vec3(l*1.07 + 0.04, l*0.87, l*0.55), fSepia);
  }
  if (fMono > 0.0) col = mix(col, vec3(luma(col)), fMono);
  if (fAmber > 0.0) col = mix(col, vec3(1.0, 0.62, 0.14)*pow(max(luma(col), 0.0), 0.85), fAmber);
  col *= 1.0 - edgeF*0.85;
  if (fScanlines > 0.0){
    float beam = tube.y*min(resolution.y,360.0);
    // Integrate the beam profile over one output pixel, including the stretched corners.
    float span = max(fwidth(beam)*3.14159265, 0.001);
    float wave = cos(6.28318531*beam)*sin(span)/span;
    // A brighter beam fills more of the space between neighboring raster lines.
    float power = smoothstep(0.10, 0.83, luma(baseTex.rgb));
    float valley = 0.5 - 0.5*wave;
    float gap = mix(valley, valley*valley, power);
    col *= 1.0 + fScanlines*(0.018 - mix(0.224, 0.156, power)*gap);
  }
  if (fVHS > 0.0){
    float n = tapeNoise(floor(uv*resolution*0.67),time*24.0);
    col += n*fVHS*0.07;
    col = mix(col, vec3(luma(col)), fVHS*0.25);
  }
  if (fGrain > 0.0){
    col += tapeNoise(floor(gl_FragCoord.xy), time*24.0)*fGrain*0.18;
  }
  if (fVignette > 0.0) {
    vec2 edge = 2.0*fragTexCoord-1.0;
    col *= 1.0-0.75*fVignette*smoothstep(0.28,1.82,dot(edge,edge));
  }
  finalColor = vec4(col, baseTex.a);
}
