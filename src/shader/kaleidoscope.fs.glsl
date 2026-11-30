// Polar mirror / kaleidoscope TOP. Shared GLSL 330 / ES 1.00 body.
uniform sampler2D texture0;
uniform vec4 colDiffuse;
uniform vec4 kaleidoParams; // x=segments (1..16), y=angle (rad), z=zoom (0.5..2.0), w=aspect

void main()
{
    float aspect = max(kaleidoParams.w, 0.1);
    vec2 p = (fragTexCoord - 0.5) * vec2(aspect, 1.0);
    float r = length(p) / max(kaleidoParams.z, 0.25);
    float segs = max(1.0, floor(kaleidoParams.x + 0.5));
    float sector = 6.2831853 / segs;
    float a = atan(p.y, p.x) + kaleidoParams.y;
    a = mod(a, sector);
    if (a > sector * 0.5) a = sector - a;
    vec2 uv = vec2(cos(a), sin(a)) * r / vec2(aspect, 1.0) + 0.5;
    uv = clamp(uv, 0.0, 1.0);
    finalColor = texture(texture0, uv) * colDiffuse;
}
