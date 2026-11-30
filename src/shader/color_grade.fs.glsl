// HSV hue/saturation + brightness/contrast grade TOP. Shared GLSL 330 / ES 1.00 body.
uniform sampler2D texture0;
uniform vec4 colDiffuse;
uniform vec4 gradeParams; // x=hue_shift (-0.5..0.5 turns), y=saturation (0..2), z=brightness (0..2), w=contrast (0.5..2)

vec3 rgb2hsv(vec3 c)
{
    vec4 K = vec4(0.0, -1.0 / 3.0, 2.0 / 3.0, -1.0);
    vec4 p = mix(vec4(c.bg, K.wz), vec4(c.gb, K.xy), step(c.b, c.g));
    vec4 q = mix(vec4(p.xyw, c.r), vec4(c.r, p.yzx), step(p.x, c.r));
    float d = q.x - min(q.w, q.y);
    float e = 1.0e-5;
    return vec3(abs(q.z + (q.w - q.y) / (6.0 * d + e)), d / (q.x + e), q.x);
}

vec3 hsv2rgb(vec3 c)
{
    vec3 p = abs(fract(c.xxx + vec3(1.0, 2.0 / 3.0, 1.0 / 3.0)) * 6.0 - 3.0);
    return c.z * mix(vec3(1.0), clamp(p - 1.0, 0.0, 1.0), c.y);
}

void main()
{
    vec4 src = texture(texture0, fragTexCoord);
    vec3 hsv = rgb2hsv(src.rgb / max(src.a, 0.00001));
    hsv.x = fract(hsv.x + gradeParams.x);
    hsv.y = clamp(hsv.y * gradeParams.y, 0.0, 1.0);
    hsv.z = clamp(hsv.z * gradeParams.z, 0.0, 1.0);
    vec3 rgb = hsv2rgb(hsv);
    rgb = clamp((rgb - 0.5) * gradeParams.w + 0.5, 0.0, 1.0);
    rgb *= src.a;
    finalColor = vec4(rgb, src.a) * colDiffuse;
}
