// Ping-pong trail / feedback TOP. Shared GLSL 330 / ES 1.00 body.
uniform sampler2D texture0;
uniform sampler2D prevTex;
uniform vec4 colDiffuse;
uniform vec4 fbParams; // x=decay (0..0.98), y=zoom (0.9..1.1), z=rotate (rad), w=mix (0..1)
uniform float fbAspect;

void main()
{
    vec4 cur = texture(texture0, fragTexCoord);
    float aspect = max(fbAspect, 0.1);
    vec2 p = (fragTexCoord - 0.5) * vec2(aspect, 1.0);
    float c = cos(fbParams.z);
    float s = sin(fbParams.z);
    float invZoom = 1.0 / max(fbParams.y, 0.25);
    vec2 rot = vec2(p.x * c - p.y * s, p.x * s + p.y * c) * invZoom / vec2(aspect, 1.0) + 0.5;
    vec4 prev = vec4(0.0);
    if (rot.x >= 0.0 && rot.x <= 1.0 && rot.y >= 0.0 && rot.y <= 1.0) {
        prev = texture(prevTex, rot) * fbParams.x;
    }
    vec3 trailRgb = max(cur.rgb, prev.rgb);
    float trailA = max(cur.a, prev.a);
    vec4 blended = vec4(mix(cur.rgb, trailRgb, fbParams.w), mix(cur.a, trailA, fbParams.w));
    finalColor = blended * colDiffuse;
}
